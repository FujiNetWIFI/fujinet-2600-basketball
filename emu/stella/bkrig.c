/* bkrig -- one console of a live match: Basketball on the Go 2600 desktop's
 * Stella core with its in-process FujiNet, free-running in real time, a bot
 * on the left stick, and every frame accounted for.
 *
 * usage: bkrig OUTDIR ROM LIBFUJINET RUNTIME SECS
 *
 * It reports, from the moment the match starts (bank 1 or 2 live):
 *   - the tick rate: logic frames (RAM $80 moved) over frames seen in play;
 *   - every stall, by length in frames, and the longest run;
 *   - every frame's line count (262, or what it was instead);
 *   - a line a second: logic frames in that second (a rhythm shows as a dip).
 * Env:
 *   SNAPAT=s,s,..  save a frame pair (OUTDIR/sNN_a.ppm, _b) at those seconds
 *   SEED=n         the bot's seed
 *   NOBOT=1        no presses at all
 *   FIREAT=s       press FIRE once at that second (the end screen's "again")
 *   SETAT=s:addr:val[,addr:val..]  set RAM bytes (hex) at that second
 *   RESETAT=s      press the console's RESET switch at that second (400 ms)
 *   POKEAT=s:addr:n  add n to one RAM byte at that second: a desync, on
 *                  purpose, for the repair to find and mend
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <stdint.h>

#include "a2600debug.h"
#include "a2600session.h"

static uint32_t fb[A2600SESSION_FB_WIDTH * A2600SESSION_FB_MAX_HEIGHT];
static const char *outdir;
/* OUTDIR/rig.log: the in-process FujiNet takes over stdout and keeps only its
 * tail, so this program's lines go to a file of their own. */
static FILE *lg;
#define printf(...) (fprintf(lg, __VA_ARGS__), fflush(lg))

static void sleep_us(int us)
{
    struct timespec ts = { us / 1000000, (long)(us % 1000000) * 1000L };
    nanosleep(&ts, NULL);
}
static double now_s(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + ts.tv_nsec / 1e9;
}
static uint32_t rng = 1;
static uint32_t rnd(void) { rng = rng * 1103515245u + 12345u; return rng >> 8; }

static void save_ppm(a2600debug *d, const char *name)
{
    char path[1024];
    int h = a2600debug_frame_snapshot(d, fb, 0);
    FILE *f;
    snprintf(path, sizeof path, "%s/%s.ppm", outdir, name);
    f = fopen(path, "wb");
    if (!f) return;
    fprintf(f, "P6\n%d %d\n255\n", A2600SESSION_FB_WIDTH, h);
    for (int i = 0; i < A2600SESSION_FB_WIDTH * h; i++) {
        uint8_t px[3] = { (uint8_t)(fb[i] >> 16), (uint8_t)(fb[i] >> 8), (uint8_t)fb[i] };
        fwrite(px, 1, 3, f);
    }
    fclose(f);
}

#define JOY(a) A2600_TARGET_PORT(0, A2600_ACT_JOY_##a)

int main(int argc, char **argv)
{
    char cfg[1024], data[1024];
    a2600session_paths p;
    a2600session_start_opts o;
    a2600session *s;
    a2600debug *d;
    double secs, t0, snap[16];
    int nsnap = 0, si = 0, nobot = getenv("NOBOT") != NULL, ndump = 0, dumpi = 0;
    double dumpat[16];
    double fireat = getenv("FIREAT") && *getenv("FIREAT") ? atof(getenv("FIREAT")) : -1;
    double pokeat = -1, setat = -1, rstat = getenv("RESETAT") && *getenv("RESETAT") ? atof(getenv("RESETAT")) : -1;
    int seta[8], setv[8], nset = 0;
    if (getenv("SETAT") && *getenv("SETAT")) {
        char *e = getenv("SETAT"), *q;
        setat = strtod(e, &q);
        while (*q == ':' || *q == ',') {
            if (nset == 8) break;
            seta[nset] = (int)strtol(q + 1, &q, 16);
            if (*q != ':') break;
            setv[nset++] = (int)strtol(q + 1, &q, 16);
        }
    }
    int pokea = 0, pokev = 0;
    if (getenv("POKEAT") && *getenv("POKEAT")) sscanf(getenv("POKEAT"), "%lf:%x:%d", &pokeat, &pokea, &pokev);

    if (argc < 6) {
        fprintf(stderr, "usage: bkrig OUTDIR ROM LIBFUJINET RUNTIME SECS\n");
        return 2;
    }
    outdir = argv[1];
    {
        char lp[1024];
        snprintf(lp, sizeof lp, "%s/rig.log", outdir);
        lg = fopen(lp, "w");
        if (!lg) lg = stderr;
    }
    secs = atof(argv[5]);
    if (getenv("SEED")) rng = (uint32_t)atoi(getenv("SEED"));
    if (getenv("SNAPAT")) {
        char *e = getenv("SNAPAT"), *q;
        while (*e && nsnap < 16) { snap[nsnap++] = strtod(e, &q); if (*q != ',') break; e = q + 1; }
    }
    if (getenv("DUMPAT")) {
        char *e = getenv("DUMPAT"), *q;
        while (*e && ndump < 16) { dumpat[ndump++] = strtod(e, &q); if (*q != ',') break; e = q + 1; }
    }
    snprintf(cfg, sizeof cfg, "%s/cfg", outdir);
    snprintf(data, sizeof data, "%s/data", outdir);
    memset(&p, 0, sizeof p);
    p.config_dir = cfg;
    p.data_dir = data;
    p.fujinet_lib = argv[3];
    p.fujinet_runtime_src = argv[4];
    s = a2600session_new(&p);
    a2600session_default_opts(s, &o);
    o.cart_path = argv[2];
    o.tv_format = A2600_TV_NTSC;
    o.enable_audio = 0;
    o.enable_gamepad = 0;
    o.enable_fujinet = 1;
    o.external_fujinet = 0;
    if (a2600session_start(s, &o) != 0) {
        printf("start: %s\n", a2600session_last_error(s));
        return 1;
    }
    d = a2600session_debugger(s);
    {
        int waited = 0;
        while (waited < 15000 && a2600session_cart_link_up(s) != 1) { sleep_us(50000); waited += 50; }
        printf("link up after %d ms\n", waited);
    }

    int lastfc = -1, last80 = -1, inplay = 0, logic = 0, stalls = 0, frames = 0, maxrun = 0, looks = 0;
    int hist[400] = { 0 }, runs[64] = { 0 }, sec_logic = 0, sec_frames = 0, cursec = -1;
    int dleft = 0, fleft = 0, dir = 0, fire = 0, ended = 0;
    double tplay = -1;
    t0 = now_s();
    while (now_s() - t0 < secs) {
        a2600debug_tia tia;
        double t = now_s() - t0;
        a2600debug_tia_get(d, &tia);
        if (si < nsnap && t >= snap[si]) {
            char n[32];
            snprintf(n, sizeof n, "s%02d_a", si);
            save_ppm(d, n);
            while (1) { a2600debug_tia tt; a2600debug_tia_get(d, &tt); if (tt.frame_count != tia.frame_count) break; sleep_us(1000); }
            snprintf(n, sizeof n, "s%02d_b", si);
            save_ppm(d, n);
            si++;
        }
        if (ndump < 16 && dumpi < ndump && t >= dumpat[dumpi]) {
            uint8_t ram[128], st[32];
            a2600debug_ram_get(d, ram);
            a2600debug_read(d, 0x1F00, st, 32);
            printf("RAM at %.1f s (frame %d):\n", t, tia.frame_count);
            for (int k = 0; k < 128; k++) printf("%02X%s", ram[k], (k & 15) == 15 ? "\n" : " ");
            printf("STATUS $1F00:");
            for (int k = 0; k < 32; k++) printf(" %02X", st[k]);
            printf("\n");
            dumpi++;
        }
        if (pokeat >= 0 && t >= pokeat) {
            uint8_t v;
            a2600debug_read(d, (uint16_t)pokea, &v, 1);
            a2600debug_write(d, (uint16_t)pokea, (uint8_t)(v + pokev));
            printf("POKE $%02X: $%02X -> $%02X at %.2f s\n", pokea, v, (uint8_t)(v + pokev), t);
            pokeat = -1;
        }
        if (setat >= 0 && t >= setat) {
            for (int k = 0; k < nset; k++) {
                a2600debug_write(d, (uint16_t)seta[k], (uint8_t)setv[k]);
                printf("SET $%02X = $%02X at %.2f s\n", seta[k], setv[k], t);
            }
            setat = -1;
        }
        if (rstat >= 0 && t >= rstat) {
            uint8_t r81;
            a2600debug_read(d, 0x81, &r81, 1);
            a2600session_press(s, A2600_TARGET_SWITCH(A2600_SW_RESET), 1);
            sleep_us(400000);
            a2600session_press(s, A2600_TARGET_SWITCH(A2600_SW_RESET), 0);
            printf("RESET pressed at %.2f s ($81 was $%02X)\n", t, r81);
            rstat = -1;
        }
        if (fireat >= 0 && t >= fireat) {
            a2600session_press(s, JOY(FIRE), 1);
            sleep_us(400000);
            a2600session_press(s, JOY(FIRE), 0);
            fireat = -1;
        }
        if (tia.frame_count != lastfc) {
            uint8_t ram[128], bank = 0;
            a2600debug_ram_get(d, ram);
            /* the live bank, every 16th look: each debugger call waits on the
             * emulation thread, and the fewer there are the more frames are
             * seen */
            if ((++looks & 15) == 0 || inplay == 0) a2600debug_read(d, 0x1F0E, &bank, 1);
            else bank = 1;
            int play = bank == 1 || bank == 2;
            if (lastfc >= 0 && tia.scanlines_last > 0 && tia.scanlines_last < 400 && tia.frame_count == lastfc + 1)
                hist[tia.scanlines_last]++;
            if (play && !inplay && !ended) { inplay = 1; tplay = t; printf("in play at %.2f s\n", t); }
            if (!play && inplay) {
                inplay = 0; ended = 1;
                printf("left play at %.2f s (SERR $%02X)\n", t, ram[0xCE - 0x80]);
            }
            if (inplay && lastfc >= 0 && last80 >= 0) {
                /* EXACT totals from the deltas: frames from the TIA's count,
                 * logic frames from $80, which moves once per logic frame */
                int df = tia.frame_count - lastfc, dl = (ram[0] - last80) & 0xFF;
                if (dl > df) dl = df;
                int st = df - dl;
                frames += df; logic += dl; stalls += st;
                if (st) { runs[st < 63 ? st : 63]++; if (st > maxrun) maxrun = st; }
                int sec = (int)(t - tplay);
                if (sec != cursec) {
                    if (cursec >= 0) printf("sec %3d: %2d/%2d logic  clock %X:%02X score %02X-%02X run %02X%s\n",
                                            cursec, sec_logic, sec_frames, ram[7] >> 4, ram[8], ram[9], ram[10], ram[1],
                                            sec_logic < sec_frames - 2 ? "  <--" : "");
                    cursec = sec; sec_logic = sec_frames = 0;
                }
                sec_frames += df; sec_logic += dl;
                /* the bot: a stick direction for a while, the button now and then */
                if (!nobot) {
                    dleft -= df; fleft -= df;
                    if (dleft <= 0) {
                        static const int pick[9] = { 0, 1, 2, 4, 8, 5, 9, 6, 10 };
                        dir = pick[rnd() % 9];
                        dleft = 6 + rnd() % 50;
                        a2600session_press(s, JOY(UP), (dir & 1) != 0);
                        a2600session_press(s, JOY(DOWN), (dir & 2) != 0);
                        a2600session_press(s, JOY(LEFT), (dir & 4) != 0);
                        a2600session_press(s, JOY(RIGHT), (dir & 8) != 0);
                    }
                    if (fleft <= 0) {
                        fire = !fire && rnd() % 3 == 0;
                        fleft = fire ? 4 + rnd() % 60 : 10 + rnd() % 60;
                        a2600session_press(s, JOY(FIRE), fire);
                    }
                }
            }
            last80 = ram[0];
            lastfc = tia.frame_count;
        }
        sleep_us(1500);
    }
    if (cursec >= 0) printf("sec %3d: %2d/%2d logic\n", cursec, sec_logic, sec_frames);
    printf("SUMMARY play %d frames: logic %d (%.2f%%), stall frames %d, most in one look %d\n",
           frames, logic, frames ? 100.0 * logic / frames : 0, stalls, maxrun);
    printf("STALLS PER LOOK");
    for (int i = 1; i < 64; i++) if (runs[i]) printf(" %d:x%d", i, runs[i]);
    printf("\nLINES (sampled)");
    for (int i = 0; i < 400; i++) if (hist[i]) printf(" %d:x%d", i, hist[i]);
    printf("\n");
    fflush(stdout);
    a2600session_stop(s);
    _Exit(0);
}
