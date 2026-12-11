/* bkprobe -- Basketball on the FujiNet Go 2600 desktop's Stella core, run
 * frame by frame and deterministically: the console only runs between
 * breakpoint stops, and every input is applied while it is stopped at the
 * start of a frame, so a run is a function of the ROM and the seed alone.
 *
 * usage: bkprobe OUTDIR ROM FRAMES [LIBFUJINET RUNTIME]
 *
 * Env:
 *   FRAMEPC=hex   the frame clock: an exec breakpoint hit once a frame, before
 *                 any input is read (default F24E, stock's logic entry)
 *   PROBES=hex,.. more exec breakpoints, once a frame each; at each the line,
 *                 the cycle in the line, the timer (ticks left, or how far
 *                 past) and the cycles since the frame clock are logged
 *   SEED=n        the bot's seed (default 1)
 *   START=n       the frame RESET is pressed at, for 2 frames (default 30)
 *   TICKALIGN=1   the bot changes its inputs only on frames where RAM $80 AND 3
 *                 is 0 at the frame clock: a netplay tick boundary
 *   ZERO=1        zero $80-$FC at the first frame (as the netplay hand-over does)
 *   RAMOUT=path   128 bytes of RAM per frame, taken at the frame clock
 *   CSV=1         one line per frame on stdout
 *   SNAP=n,..     frames to save as OUTDIR/fNNNNN.ppm
 *   POKE=frame:addr:val  write one RAM byte at that frame (a desync, on purpose)
 *   MODE=stockin  FRAMEPC is the set-up (F09B): the bot's tick inputs go
 *                 straight into W0/W1/$D2, the stock game with its inputs in
 *                 RAM (./build.sh stockin)
 *   MODE=solo     FRAMEPC is bank 1's set-up (109B, BANK=1): the bot's tick
 *                 becomes the next merged record N0/N1 whenever N is empty
 *                 (./build.sh solo); STALLP=permille withholds it at random
 *   In both, RAMOUT gets the RAM after each LOGIC frame only.
 *   BANK=n        frame-clock hits count only while FN_B_BANK ($1F0E) is n
 *   PBANK=n       the same for PROBES
 *
 * Built by emu/stella/build.sh against the desktop's build-gnome core.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <stdint.h>

#include "a2600debug.h"
#include "a2600session.h"

static uint32_t fb[A2600SESSION_FB_WIDTH * A2600SESSION_FB_MAX_HEIGHT];
/* With the in-process FujiNet on, it takes over stdout and keeps only its
 * tail: everything this prints goes to OUTDIR/probe.log as well. */
static FILE *lg;
#define printf(...) (fprintf(lg ? lg : stdout, __VA_ARGS__), fflush(lg ? lg : stdout))

static void sleep_us(int us)
{
    struct timespec ts = { us / 1000000, (long)(us % 1000000) * 1000L };
    nanosleep(&ts, NULL);
}

static uint32_t rng, srng = 777;
static uint32_t rnd(void)
{
    rng = rng * 1103515245u + 12345u;
    return rng >> 8;
}
/* the stall injector's own: drawing from the bot's would change the inputs */
static uint32_t srnd(void)
{
    srng = srng * 1103515245u + 12345u;
    return srng >> 8;
}

/* the bot: per port a direction mask (bits UP DOWN LEFT RIGHT), fire, and
 * how many steps each lasts. MODE=stockin|solo step it once a TICK and turn
 * it into wire bytes (src/bkdefs.inc); the plain mode steps it every frame. */
static int dir[2], fire[2], dleft[2], fleft[2];
static void bot_step(int changeok)
{
    for (int p = 0; p < 2; p++) {
        if (dleft[p] > 0) dleft[p]--;
        if (fleft[p] > 0) fleft[p]--;
        if (!changeok) continue;
        if (dleft[p] == 0) {
            static const int pick[9] = { 0, 1, 2, 4, 8, 5, 9, 6, 10 };
            dir[p] = pick[rnd() % 9];
            dleft[p] = 4 + rnd() % 40;
        }
        if (fleft[p] == 0) {
            fire[p] = !fire[p] && (rnd() % 3 == 0);
            fleft[p] = fire[p] ? 4 + rnd() % 70 : 8 + rnd() % 60;
        }
    }
}

/* Inputs go in through Stella's own debugger commands: a2600session_press
 * feeds the event handler, which a console run from breakpoint to breakpoint
 * never polls. A pin is active low: `joy0Up 0` holds the stick up. They are
 * set at the frame clock, before the logic reads them, and nothing in the
 * frame overwrites them first. */
static void apply(a2600debug *d, int reset)
{
    static const char *pin[5] = { "Up", "Down", "Left", "Right", "Fire" };
    char cmd[64], out[256];
    for (int p = 0; p < 2; p++)
        for (int k = 0; k < 5; k++) {
            int on = k < 4 ? (dir[p] >> k) & 1 : fire[p];
            snprintf(cmd, sizeof cmd, "joy%d%s %d", p, pin[k], on ? 0 : 1);
            a2600debug_command(d, cmd, out, sizeof out);
        }
    a2600debug_riot_set(d, A2600_RIOT_RESET, reset);
}

/* the bot's state as a wire byte: fire bit 7 (1 = up), bit 6 set, the stick
 * in bits 5-2 as R L D U active low, SELECT bit 1 up, RESET bit 0 */
static int wire(int p, int reset)
{
    int stk = 0;
    if (!(dir[p] & 8)) stk |= 0x20;     /* right up */
    if (!(dir[p] & 4)) stk |= 0x10;     /* left */
    if (!(dir[p] & 2)) stk |= 0x08;     /* down */
    if (!(dir[p] & 1)) stk |= 0x04;     /* up */
    return (fire[p] ? 0 : 0x80) | 0x40 | stk | 0x02 | (reset ? 0 : 1);
}

static int parse_hex_list(const char *e, uint16_t *out, int max)
{
    int n = 0;
    char *q;
    while (e && *e && n < max) {
        out[n++] = (uint16_t)strtol(e, &q, 16);
        if (*q != ',') break;
        e = q + 1;
    }
    return n;
}

static void save_ppm(a2600debug *d, const char *dir_, int frame)
{
    char path[1024];
    int h = a2600debug_frame_snapshot(d, fb, 0);
    FILE *f;
    snprintf(path, sizeof path, "%s/f%05d.ppm", dir_, frame);
    f = fopen(path, "wb");
    if (!f) return;
    fprintf(f, "P6\n%d %d\n255\n", A2600SESSION_FB_WIDTH, h);
    for (int i = 0; i < A2600SESSION_FB_WIDTH * h; i++) {
        uint8_t px[3] = { (uint8_t)(fb[i] >> 16), (uint8_t)(fb[i] >> 8), (uint8_t)fb[i] };
        fwrite(px, 1, 3, f);
    }
    fclose(f);
}

/* wait for the console to stop at a breakpoint; returns its pc, or -1 */
static int wait_stop(a2600debug *d)
{
    for (int k = 0; k < 400000; k++) {
        if (a2600debug_is_stopped(d)) {
            a2600debug_cpu cpu;
            a2600debug_cpu_get(d, &cpu);
            return cpu.pc;
        }
        sleep_us(50);
    }
    return -1;
}

int main(int argc, char **argv)
{
    char cfg[1024], data[1024];
    a2600session_paths p;
    a2600session_start_opts o;
    a2600session *s;
    a2600debug *d;
    uint16_t framepc = 0xF24E, probes[8], snaps[64];
    int nprobe, nsnap, frames, start, tickalign, zero, csv;
    int hist[400] = { 0 };
    int pokef = -1, pokea = 0, pokev = 0, mode = 0, wantbank = -1, stallp = 0, pbank = -1;
    FILE *ramout = NULL;
    uint64_t fstart = 0;
    long long pmin[8], pmax[8];
    int pline_min[8], pline_max[8], pcyc_max[8], ptim_min[8], pover[8];

    if (argc < 4) {
        fprintf(stderr, "usage: bkprobe OUTDIR ROM FRAMES [LIBFUJINET RUNTIME]\n");
        return 2;
    }
    frames = atoi(argv[3]);
    if (argc > 5) {
        char lp[1024];
        snprintf(lp, sizeof lp, "%s/probe.log", argv[1]);
        lg = fopen(lp, "w");
    }
    if (getenv("FRAMEPC")) framepc = (uint16_t)strtol(getenv("FRAMEPC"), NULL, 16);
    nprobe = parse_hex_list(getenv("PROBES"), probes, 8);
    nsnap = 0;
    if (getenv("SNAP")) {
        char *e = getenv("SNAP"), *q;
        while (*e && nsnap < 64) { snaps[nsnap++] = (uint16_t)strtol(e, &q, 10); if (*q != ',') break; e = q + 1; }
    }
    rng = getenv("SEED") ? (uint32_t)atoi(getenv("SEED")) : 1;
    start = getenv("START") ? atoi(getenv("START")) : 30;
    tickalign = getenv("TICKALIGN") && atoi(getenv("TICKALIGN"));
    zero = getenv("ZERO") && atoi(getenv("ZERO"));
    csv = getenv("CSV") && atoi(getenv("CSV"));
    if (getenv("POKE")) sscanf(getenv("POKE"), "%d:%x:%x", &pokef, &pokea, &pokev);
    if (getenv("RAMOUT")) ramout = fopen(getenv("RAMOUT"), "wb");
    if (getenv("MODE")) mode = !strcmp(getenv("MODE"), "stockin") ? 1 : !strcmp(getenv("MODE"), "solo") ? 2 : 0;
    if (getenv("BANK")) wantbank = atoi(getenv("BANK"));
    if (getenv("STALLP")) stallp = atoi(getenv("STALLP"));
    if (getenv("PBANK")) pbank = atoi(getenv("PBANK"));
    for (int k = 0; k < 8; k++) {
        pmin[k] = 1LL << 40; pmax[k] = -1; pline_min[k] = 999; pline_max[k] = -1;
        pcyc_max[k] = -1; ptim_min[k] = 999; pover[k] = 0;
    }

    snprintf(cfg, sizeof cfg, "%s/cfg", argv[1]);
    snprintf(data, sizeof data, "%s/data", argv[1]);
    memset(&p, 0, sizeof p);
    p.config_dir = cfg;
    p.data_dir = data;
    if (argc > 5) { p.fujinet_lib = argv[4]; p.fujinet_runtime_src = argv[5]; }
    s = a2600session_new(&p);
    a2600session_default_opts(s, &o);
    o.cart_path = argv[2];
    o.tv_format = A2600_TV_NTSC;
    o.enable_audio = 0;
    o.enable_gamepad = 0;
    o.enable_fujinet = argc > 5;
    o.external_fujinet = 0;
    if (a2600session_start(s, &o) != 0) {
        printf("start: %s\n", a2600session_last_error(s));
        return 1;
    }
    d = a2600session_debugger(s);
    a2600debug_stop(d);
    if (wait_stop(d) < 0) { printf("never stopped\n"); return 1; }
    a2600debug_bp_add(d, A2600DEBUG_BP_EXEC, framepc, framepc, A2600DEBUG_ANY_BANK, "");
    for (int k = 0; k < nprobe; k++)
        a2600debug_bp_add(d, A2600DEBUG_BP_EXEC, probes[k], probes[k], A2600DEBUG_ANY_BANK, "");

    int f = -1, lastfc = -1, si = 0, last80 = -1, tick = 0, nlog = 0, nstall = 0;
    while (f < frames) {
        a2600debug_resume(d);
        int pc = wait_stop(d);
        if (pc < 0) { printf("TIMEOUT at frame %d\n", f); break; }
        a2600debug_cpu cpu;
        a2600debug_tia tia;
        uint8_t tim[2];
        a2600debug_cpu_get(d, &cpu);
        a2600debug_tia_get(d, &tia);
        a2600debug_read(d, 0x0285, tim + 1, 1);   /* the latch first */
        a2600debug_read(d, 0x0284, tim, 1);
        if (pc == framepc) {
            uint8_t ram[128], bank = 0xFF;
            if (wantbank >= 0) {
                a2600debug_read(d, 0x1F0E, &bank, 1);
                if (bank != wantbank) continue;   /* the same pc in another bank */
            }
            f++;
            if (lastfc >= 0 && tia.frame_count == lastfc + 1 && tia.scanlines_last > 0 && tia.scanlines_last < 400)
                hist[tia.scanlines_last]++;
            if (lastfc >= 0 && tia.scanlines_last != 262 && tia.frame_count == lastfc + 1)
                printf("ODD %d lines before frame %d\n", tia.scanlines_last, f);
            lastfc = tia.frame_count;
            fstart = cpu.total_cycles;
            if (f == 0 && zero)
                for (int a = 0x80; a <= 0xFC; a++) a2600debug_write(d, (uint16_t)a, 0);
            if (f == pokef) a2600debug_write(d, (uint16_t)pokea, (uint8_t)pokev);
            a2600debug_ram_get(d, ram);
            int logic = ram[0] != last80;
            last80 = ram[0];
            if (mode == 0) {
                if (ramout) fwrite(ram, 1, 128, ramout);
                if (csv) printf("F %d lines %d ram80 %02X\n", f, tia.scanlines_last, ram[0]);
                bot_step(!tickalign || (ram[0] & 3) == 0);
                apply(d, f >= start && f < start + 2);
            } else {
                /* SETUP: after this frame's logic, before its picture. A
                 * logic frame's RAM is the run's record; the next frame's
                 * logic, if it starts a tick, needs that tick's inputs. */
                if (logic && f > 0 && ramout) { fwrite(ram, 1, 128, ramout); nlog++; }
                if (!logic && f > 0) nstall++;
                if (mode == 1) {                      /* stockin */
                    if ((ram[0] & 3) == 0) {
                        if (tick > 0) bot_step(1);
                        for (int k = 0; k < 4; k++) bot_step(0);
                        int w0 = wire(0, tick == 0), w1 = wire(1, tick == 0);
                        a2600debug_write(d, 0x84, (uint8_t)w0);
                        a2600debug_write(d, 0x85, (uint8_t)w1);
                        a2600debug_write(d, 0xD2, (uint8_t)(((w0 << 2) & 0xF0) | ((w1 >> 2) & 0x0F)));
                        tick++;
                    }
                } else if (!(ram[0x86 - 0x80] & 0x08)) {  /* solo: N empty */
                    if ((int)(srnd() % 1000) >= stallp) {
                        if (tick > 0) bot_step(1);
                        for (int k = 0; k < 4; k++) bot_step(0);
                        a2600debug_write(d, 0x8B, (uint8_t)wire(0, tick == 0));
                        a2600debug_write(d, 0x8C, (uint8_t)wire(1, tick == 0));
                        a2600debug_write(d, 0x86, (uint8_t)(ram[0x86 - 0x80] | 0x08));
                        tick++;
                    }
                }
                if (csv) printf("F %d lines %d ram80 %02X %s\n", f, tia.scanlines_last, ram[0],
                                logic ? "logic" : "stall");
            }
            if (si < nsnap && f == snaps[si]) { save_ppm(d, argv[1], f); si++; }
            continue;
        }
        if (pbank >= 0) {
            uint8_t bank;
            a2600debug_read(d, 0x1F0E, &bank, 1);
            if (bank != pbank) continue;
        }
        for (int k = 0; k < nprobe; k++)
            if (pc == probes[k] && f >= 0) {
                long long c = (long long)(cpu.total_cycles - fstart);
                if (c < pmin[k]) pmin[k] = c;
                if (c > pmax[k]) pmax[k] = c;
                if (tia.scanlines < pline_min[k]) pline_min[k] = tia.scanlines;
                if (tia.scanlines > pline_max[k]) pline_max[k] = tia.scanlines;
                if (tia.cycles_this_line > pcyc_max[k]) pcyc_max[k] = tia.cycles_this_line;
                if (tim[1] & 0x80) pover[k]++;
                else if (tim[0] < ptim_min[k]) ptim_min[k] = tim[0];
                if (csv)
                    printf("P %04X f %d line %d cyc %d tim %02X%s since %lld\n", probes[k], f,
                           tia.scanlines, tia.cycles_this_line, tim[0], (tim[1] & 0x80) ? " OVER" : "", c);
            }
    }
    for (int i = 0; i < 400; i++) if (hist[i]) printf("LINES %d: %d\n", i, hist[i]);
    if (mode) printf("TICKS %d, logic frames %d, stall frames %d\n", tick, nlog, nstall);
    for (int k = 0; k < nprobe; k++)
        printf("PROBE %04X: since-frame-clock %lld..%lld cycles, line %d..%d, max cycle-in-line %d, "
               "least ticks left %d, past the timer %d times\n",
               probes[k], pmin[k], pmax[k], pline_min[k], pline_max[k], pcyc_max[k], ptim_min[k], pover[k]);
    if (ramout) fclose(ramout);
    fflush(stdout);
    a2600session_stop(s);
    _Exit(0);
}
