/* Atari 2600 Basketball netplay relay -- C implementation.
 *
 * A transliteration of ../../bk_relay_server.py, which stays the canonical
 * reference: its docstring is the protocol, and tools/server_diff.py holds the
 * two to the same records on the wire. Function names follow the Python's
 * methods.
 *
 * THE RELAY IS THE METRONOME. Every tick it sends both consoles the same two
 * bytes, [player 0's wire][player 1's wire], built from each player's next
 * queued input change or their latest, held. It keeps D records in flight as
 * a jitter buffer: one more on a reported stall, one fewer after a quiet
 * window that doubles whenever lowering cost a stall.
 */
#include <arpa/inet.h>
#include <errno.h>
#include <math.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/epoll.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#include "lobby.h"

enum { T_HELLO = 0x01, T_START = 0x05, T_INPUT = 0x06, T_SNAP = 0x07 };
enum { WC_LEFT = 0x01, WC_SYNCH = 0x02, WC_SYNCG = 0x03, WC_GO = 0x04 };
#define PROTO           1
#define TV_NTSC         0
#define SNAP_LEN        81
#define IDLE            0xFF
#define RST             0x01
#define TICK            (4.0 * 262 * 228 / 3579545.0)
#define MAX_TX_BACKLOG  (64 * 1024)
#define MAX_CLIENTS     64
#define MAX_CONN_PER_IP 8
#define HELLO_TIMEOUT   60.0
#define SNAP_TIMEOUT    5.0
#define GRACE           2.0
#define STATS_INTERVAL  60.0
#define QMAX            8
#define CRCMAX          16

/* ---- options ------------------------------------------------------------ */
static struct {
    const char *host;
    int port, d0, dmin, dmax, no_repair, lobby_appkey;
    double lower_after, lower_max, start_delay;
    const char *lobby_url, *lobby_serverurl, *lobby_client_url, *game_name,
               *server_name, *region;
} A = {
    "0.0.0.0", 9606, 2, 1, 8, 0, 29, 30.0, 240.0, 2.0, "",
    "TCP://fujinet.online:9606/",
    "tnfs://apps.irata.online/ATARI-2600/FUJINET/Basketball.bin",
    "Basketball", "Basketball Netplay", "us",
};

/* ---- the log: the Python's "%H:%M:%S " and a line ------------------------- */
void relay_log(const char *level, const char *fmt, ...)
{
    char ts[16];
    time_t t = time(NULL);
    va_list ap;
    (void)level;
    strftime(ts, sizeof ts, "%H:%M:%S", localtime(&t));
    printf("%s ", ts);
    va_start(ap, fmt);
    vprintf(fmt, ap);
    va_end(ap);
    putchar('\n');
    fflush(stdout);
}
#define LOG(...) relay_log("INFO", __VA_ARGS__)

static double now_s(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + ts.tv_nsec / 1e9;
}

/* ---- clients, sides, matches --------------------------------------------- */
struct match;

typedef struct client {
    int fd;
    char addr[64];
    int port;
    uint8_t rx[1024];
    size_t rxn;
    uint8_t *tx;
    size_t txn, txcap;
    char name[9];
    int named;
    struct match *match;
    int side;
    double born;
    int dead;
} client;

typedef struct {
    client *c;
    uint8_t q[QMAX];
    int qh, qn;
    uint8_t held, last_sent;
    int ckey[CRCMAX], cval[CRCMAX], cn;   /* insertion order, oldest first */
    int lap, last_stamp;
    int stalls, backlog;
} side_t;

typedef struct match {
    side_t s[2];
    int d;
    unsigned m;
    double next_emit, quiet_since, window, lowered_at, grace_until, repair_deadline;
    int lowered_valid, started, repair;
    unsigned records, stalls, raised, lowered, crc_ok, crc_bad, repairs;
    int live;
} match;

static client *clients[MAX_CLIENTS];
static client *waiting[MAX_CLIENTS];
static int nwaiting;
static match *matches[MAX_CLIENTS];
static int nmatches;
static int epfd, lfd;
static unsigned st_matches, st_crc_ok, st_crc_bad;
static lobby_t *lobby;
static volatile sig_atomic_t stopping;

static void csend(client *c, const uint8_t *data, size_t n)
{
    if (c->dead) return;
    if (c->txn + n > c->txcap) {
        size_t cap = c->txcap ? c->txcap : 256;
        while (cap < c->txn + n) cap *= 2;
        uint8_t *p = realloc(c->tx, cap);
        if (!p) return;
        c->tx = p;
        c->txcap = cap;
    }
    memcpy(c->tx + c->txn, data, n);
    c->txn += n;
}

static void cframe(client *c, int type, const uint8_t *payload, size_t n)
{
    uint8_t buf[260];
    buf[0] = (uint8_t)(n + 1);
    buf[1] = (uint8_t)type;
    memcpy(buf + 2, payload, n);
    csend(c, buf, n + 2);
}

static const char *cname(const client *c)
{
    return c->named ? c->name : c->addr;
}

/* clean_name: upper case, A-Z0-9 only, 2-8 characters, or PLAYER. */
static void clean_name(const uint8_t *raw, size_t n, char *out)
{
    size_t k = 0;
    for (size_t i = 0; i < n && k < 8; i++) {
        int ch = raw[i];
        if (ch >= 'a' && ch <= 'z') ch -= 32;
        if ((ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9')) out[k++] = (char)ch;
    }
    out[k] = 0;
    if (k < 2) strcpy(out, "PLAYER");
}

static void lobby_upd(void)
{
    int n = 0;
    if (!lobby) return;
    for (int i = 0; i < MAX_CLIENTS; i++)
        if (clients[i] && !clients[i]->dead && clients[i]->named) n++;
    lobby_update(lobby, n);
}

/* ---- Match ----------------------------------------------------------------- */
static void m_emit(match *m, int force_reset)
{
    uint8_t w[2];
    for (int i = 0; i < 2; i++) {
        side_t *s = &m->s[i];
        if (s->qn) {
            s->held = s->q[s->qh];
            s->qh = (s->qh + 1) % QMAX;
            s->qn--;
        }
        w[i] = s->held;
    }
    int rst = force_reset ? 0 : (w[0] & w[1] & RST);
    for (int i = 0; i < 2; i++) w[i] = (uint8_t)((w[i] & ~RST & 0xFF) | rst);
    for (int i = 0; i < 2; i++) csend(m->s[i].c, w, 2);
    m->m++;
    m->records++;
}

static void m_control(match *m, int c0, int c1, int arg)
{
    uint8_t r0[2] = { (uint8_t)c0, (uint8_t)arg }, r1[2] = { (uint8_t)c1, (uint8_t)arg };
    csend(m->s[0].c, r0, 2);
    csend(m->s[1].c, r1, 2);
}

static void m_note_d(match *m, const char *why)
{
    LOG("D %d (%ld ms): %s", m->d, lround(m->d * TICK * 1000), why);
}

static match *m_new(client *host, client *guest, double now)
{
    match *m = calloc(1, sizeof *m);
    if (!m) return NULL;
    m->s[0].c = host;
    m->s[1].c = guest;
    for (int i = 0; i < 2; i++) {
        m->s[i].held = m->s[i].last_sent = IDLE;
        m->s[i].last_stamp = -1;
        m->s[i].backlog = -1;
    }
    host->match = guest->match = m;
    host->side = 0;
    guest->side = 1;
    m->d = A.d0;
    m->window = A.lower_after;
    m->quiet_since = now;
    m->live = 1;
    client *pair[2] = { host, guest };
    for (int i = 0; i < 2; i++) {
        uint8_t p[11] = { 0 };
        p[0] = (uint8_t)i;
        memcpy(p + 1, pair[1 - i]->name, strlen(pair[1 - i]->name));
        p[9] = (uint8_t)m->d;
        p[10] = 0;
        cframe(pair[i], T_START, p, 11);
    }
    LOG("match: %s (left) vs %s (right), D %d", host->name, guest->name, m->d);
    m->started = 0;
    m->next_emit = now + A.start_delay;
    m->grace_until = m->next_emit + GRACE;
    return m;
}

static void m_begin(match *m, double now)
{
    m->started = 1;
    m_emit(m, 1);
    for (int i = 0; i < m->d - 1; i++) m_emit(m, 0);
    m->next_emit = now + TICK;
    m->grace_until = now + GRACE;
}

static void end_match(match *m, const char *why);

static void m_pace(match *m, double now)
{
    if (m->d > A.dmin && now - m->quiet_since >= m->window) {
        char why[64];
        m->d--;
        m->next_emit += TICK;
        m->quiet_since = now;
        m->lowered_at = now;
        m->lowered_valid = 1;
        m->lowered++;
        snprintf(why, sizeof why, "quiet %.0f s", m->window);
        m_note_d(m, why);
    }
}

static void m_tick(match *m, double now)
{
    if (m->repair) {
        if (now > m->repair_deadline) {
            LOG("repair: no snapshot from %s in %.0f s, ending the match",
                m->s[0].c->name, SNAP_TIMEOUT);
            end_match(m, "repair timed out");
        }
        return;
    }
    if (!m->started) {
        if (now >= m->next_emit) m_begin(m, now);
        return;
    }
    while (now >= m->next_emit) {
        m_emit(m, 0);
        m->next_emit += TICK;
    }
    m_pace(m, now);
}

static void m_on_stall(match *m, int side, double now)
{
    if (now < m->grace_until) return;
    m->s[side].stalls++;
    m->stalls++;
    if (m->lowered_valid && now - m->lowered_at < m->window) {
        m->window *= 2;
        if (m->window > A.lower_max) m->window = A.lower_max;
    }
    m->lowered_valid = 0;
    m->quiet_since = now;
    if (m->d < A.dmax && !m->repair) {
        char why[64];
        m->d++;
        m_emit(m, 0);
        m->raised++;
        snprintf(why, sizeof why, "stall on %s", m->s[side].c->name);
        m_note_d(m, why);
    }
}

static int stamp_abs(side_t *s, int s6)
{
    if (s->last_stamp >= 0) {
        int d = (s6 - s->last_stamp) & 0x3F;
        if (d < 32 && s6 < s->last_stamp) s->lap++;
    }
    s->last_stamp = s6;
    return s->lap * 64 + s6;
}

static void m_start_repair(match *m, double now)
{
    if (m->repair || A.no_repair) return;
    m->repair = 1;
    m->repair_deadline = now + SNAP_TIMEOUT;
    m->repairs++;
    m_control(m, WC_SYNCH, WC_SYNCG, 0);
    m->s[0].cn = m->s[1].cn = 0;
    LOG("repair: SYNC; waiting for %s's snapshot", m->s[0].c->name);
}

static void m_check_crc(match *m, int side, int absn, int crc, double now)
{
    side_t *me = &m->s[side], *other = &m->s[1 - side];
    for (int k = 0; k < other->cn; k++)
        if (other->ckey[k] == absn) {
            int theirs = other->cval[k];
            memmove(other->ckey + k, other->ckey + k + 1, (size_t)(other->cn - k - 1) * sizeof(int));
            memmove(other->cval + k, other->cval + k + 1, (size_t)(other->cn - k - 1) * sizeof(int));
            other->cn--;
            if (theirs == crc) {
                m->crc_ok++;
                st_crc_ok++;
            } else {
                m->crc_bad++;
                st_crc_bad++;
                LOG("CRC MISMATCH tick %d: %s=$%02X %s=$%02X", absn, me->c->name, crc,
                    other->c->name, theirs);
                m_start_repair(m, now);
            }
            return;
        }
    /* the Python's dict: a key seen again keeps its place, value replaced */
    for (int k = 0; k < me->cn; k++)
        if (me->ckey[k] == absn) { me->cval[k] = crc; return; }
    if (me->cn == CRCMAX) {
        memmove(me->ckey, me->ckey + 1, (CRCMAX - 1) * sizeof(int));
        memmove(me->cval, me->cval + 1, (CRCMAX - 1) * sizeof(int));
        me->cn--;
    }
    me->ckey[me->cn] = absn;
    me->cval[me->cn] = crc;
    me->cn++;
}

static void m_on_input(match *m, int side, const uint8_t *p, size_t n, double now)
{
    if (n < 4) return;
    int stamp = p[0] & 0x3F, wire = p[1], crc = p[2], status = p[3];
    side_t *s = &m->s[side];
    s->backlog = status & 0x0F;
    if (!(wire & 0x40)) wire |= 0x40;
    if (wire != s->last_sent) {
        if (s->qn == QMAX) {            /* keep the newest */
            s->qh = (s->qh + 1) % QMAX;
            s->qn--;
        }
        s->q[(s->qh + s->qn) % QMAX] = (uint8_t)wire;
        s->qn++;
        s->last_sent = (uint8_t)wire;
    }
    if (status & 0x20) m_on_stall(m, side, now);
    int absn = stamp_abs(s, stamp);
    if (!(status & 0x10)) m_check_crc(m, side, absn, crc, now);
}

static void m_on_snap(match *m, int side, const uint8_t *p, size_t n, double now)
{
    if (!m->repair || side != 0 || n != SNAP_LEN) {
        LOG("%s: SNAP out of place (%zu bytes), ignored", m->s[side].c->name, n);
        return;
    }
    csend(m->s[1].c, p, n);
    m_control(m, WC_GO, WC_GO, 0);
    m->repair = 0;
    for (int i = 0; i < m->d; i++) m_emit(m, 0);
    m->next_emit = now + TICK;
    m->quiet_since = now;
    m->grace_until = now + GRACE;
    LOG("repair: snapshot forwarded, GO");
}

/* ---- Server ---------------------------------------------------------------- */
static void end_match(match *m, const char *why)
{
    if (!m->live) return;
    m->live = 0;
    for (int i = 0; i < nmatches; i++)
        if (matches[i] == m) { matches[i] = matches[--nmatches]; break; }
    char extra[256];
    int k = 0;
    extra[0] = 0;
    /* the Python prints the Counter minus "records", in insertion order:
     * stalls/raised/lowered/crc_ok/crc_bad/repairs as they first happened.
     * server_diff compares this line by its numbers, not its order. */
    k += snprintf(extra + k, sizeof extra - (size_t)k, "{");
    const char *names[] = { "stalls", "raised", "lowered", "crc_ok", "crc_bad", "repairs" };
    unsigned vals[] = { m->stalls, m->raised, m->lowered, m->crc_ok, m->crc_bad, m->repairs };
    int first = 1;
    for (int i = 0; i < 6; i++)
        if (vals[i]) {
            k += snprintf(extra + k, sizeof extra - (size_t)k, "%s'%s': %u", first ? "" : ", ", names[i], vals[i]);
            first = 0;
        }
    snprintf(extra + k, sizeof extra - (size_t)k, "}");
    LOG("match over (%s): %s vs %s; %u records, stalls %d/%d, D now %d, %s", why,
        m->s[0].c->name, m->s[1].c->name, m->records, m->s[0].stalls, m->s[1].stalls, m->d, extra);
    m->s[0].c->match = m->s[1].c->match = NULL;
    free(m);
}

static void cdrop(client *c)
{
    if (c->dead) return;
    c->dead = 1;
    for (int i = 0; i < nwaiting; i++)
        if (waiting[i] == c) {
            memmove(waiting + i, waiting + i + 1, (size_t)(nwaiting - i - 1) * sizeof *waiting);
            nwaiting--;
            break;
        }
    match *m = c->match;
    if (m) {
        client *other = m->s[1 - c->side].c;
        uint8_t r[2] = { WC_LEFT, 0 };
        char why[64];
        csend(other, r, 2);
        snprintf(why, sizeof why, "%s left", c->named ? c->name : "?");
        end_match(m, why);
    }
    epoll_ctl(epfd, EPOLL_CTL_DEL, c->fd, NULL);
    close(c->fd);
    LOG("%s disconnected", cname(c));
    lobby_upd();
}

static void try_pair(double now)
{
    while (nwaiting >= 2) {
        client *host = waiting[0], *guest = waiting[1];
        memmove(waiting, waiting + 2, (size_t)(nwaiting - 2) * sizeof *waiting);
        nwaiting -= 2;
        match *m = m_new(host, guest, now);
        if (m) matches[nmatches++] = m;
        st_matches++;
    }
}

static void handle(client *c, int type, const uint8_t *p, size_t n, double now)
{
    if (type == T_HELLO) {
        if (c->named) return;
        if (n < 2 || p[0] != PROTO || p[1] != TV_NTSC) {
            char hex[64] = "";
            for (size_t i = 0; i < n && i < 24; i++) sprintf(hex + 2 * i, "%02x", p[i]);
            LOG("%s: HELLO %s refused (version %d, NTSC only)", c->addr, hex, PROTO);
            cdrop(c);
            return;
        }
        clean_name(p + 2, n - 2, c->name);
        c->named = 1;
        LOG("%s is %s", c->addr, c->name);
        waiting[nwaiting++] = c;
        try_pair(now);
        lobby_upd();
    } else if (type == T_INPUT && c->match) {
        m_on_input(c->match, c->side, p, n, now);
    } else if (type == T_SNAP && c->match) {
        m_on_snap(c->match, c->side, p, n, now);
    }
}

static void service(client *c, double now)
{
    while (c->rxn >= 1 && !c->dead) {
        size_t n = c->rx[0];
        if (n < 1 || n > 200) {
            LOG("%s: bad frame length %zu, dropping", cname(c), n);
            cdrop(c);
            return;
        }
        if (c->rxn < n + 1) return;
        uint8_t body[256];
        memcpy(body, c->rx + 1, n);
        memmove(c->rx, c->rx + n + 1, c->rxn - n - 1);
        c->rxn -= n + 1;
        handle(c, body[0], body + 1, n - 1, now);
    }
}

static void accept_one(void)
{
    struct sockaddr_in sa;
    socklen_t sl = sizeof sa;
    int fd = accept(lfd, (struct sockaddr *)&sa, &sl), slot = -1, same = 0;
    char addr[64];
    if (fd < 0) return;
    inet_ntop(AF_INET, &sa.sin_addr, addr, sizeof addr);
    for (int i = 0; i < MAX_CLIENTS; i++) {
        if (!clients[i]) { if (slot < 0) slot = i; continue; }
        if (!strcmp(clients[i]->addr, addr)) same++;
    }
    if (slot < 0 || same >= MAX_CONN_PER_IP) { close(fd); return; }
    fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
    int one = 1;
    /* Nagle off: a record held back 40 ms waiting for company is exactly the
     * stall the jitter buffer is there to prevent. */
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
    client *c = calloc(1, sizeof *c);
    if (!c) { close(fd); return; }
    c->fd = fd;
    strcpy(c->addr, addr);
    c->port = ntohs(sa.sin_port);
    c->born = now_s();
    clients[slot] = c;
    struct epoll_event ev = { .events = EPOLLIN, .data.ptr = c };
    epoll_ctl(epfd, EPOLL_CTL_ADD, fd, &ev);
    LOG("%s:%d connected", addr, c->port);
}

static void cflush(client *c)
{
    if (c->dead || !c->txn) return;
    ssize_t k = send(c->fd, c->tx, c->txn, MSG_NOSIGNAL);
    if (k > 0) {
        memmove(c->tx, c->tx + k, c->txn - (size_t)k);
        c->txn -= (size_t)k;
    } else if (k < 0 && errno != EAGAIN && errno != EWOULDBLOCK) {
        cdrop(c);
        return;
    }
    if (c->txn > MAX_TX_BACKLOG) {
        LOG("%s: %zu bytes backed up, dropping", c->named ? c->name : "?", c->txn);
        cdrop(c);
        return;
    }
    struct epoll_event ev = { .events = EPOLLIN | (c->txn ? EPOLLOUT : 0), .data.ptr = c };
    epoll_ctl(epfd, EPOLL_CTL_MOD, c->fd, &ev);
}

static void reap(void)
{
    for (int i = 0; i < MAX_CLIENTS; i++)
        if (clients[i] && clients[i]->dead) {
            free(clients[i]->tx);
            free(clients[i]);
            clients[i] = NULL;
        }
}

static void on_term(int sig)
{
    (void)sig;
    stopping = 1;
}

static void usage(void)
{
    fprintf(stderr, "usage: bk-relay [--host H] [--port 9606] [--d0 2] [--dmin 1] [--dmax 8]\n"
                    "       [--lower-after 30] [--lower-max 240] [--start-delay 2] [--no-repair]\n"
                    "       [--lobby-url http://...] [--lobby-appkey 29] [--lobby-serverurl U]\n"
                    "       [--lobby-client-url U] [--game-name N] [--server-name N] [--region R]\n");
    exit(2);
}

int main(int argc, char **argv)
{
    for (int i = 1; i < argc; i++) {
        const char *o = argv[i], *v = i + 1 < argc ? argv[i + 1] : NULL;
        if (!strcmp(o, "--no-repair")) { A.no_repair = 1; continue; }
        if (!v) usage();
        if (!strcmp(o, "--host")) A.host = v;
        else if (!strcmp(o, "--port")) A.port = atoi(v);
        else if (!strcmp(o, "--d0")) A.d0 = atoi(v);
        else if (!strcmp(o, "--dmin")) A.dmin = atoi(v);
        else if (!strcmp(o, "--dmax")) A.dmax = atoi(v);
        else if (!strcmp(o, "--lower-after")) A.lower_after = atof(v);
        else if (!strcmp(o, "--lower-max")) A.lower_max = atof(v);
        else if (!strcmp(o, "--start-delay")) A.start_delay = atof(v);
        else if (!strcmp(o, "--lobby-url")) A.lobby_url = v;
        else if (!strcmp(o, "--lobby-appkey")) A.lobby_appkey = atoi(v);
        else if (!strcmp(o, "--lobby-serverurl")) A.lobby_serverurl = v;
        else if (!strcmp(o, "--lobby-client-url")) A.lobby_client_url = v;
        else if (!strcmp(o, "--game-name")) A.game_name = v;
        else if (!strcmp(o, "--server-name")) A.server_name = v;
        else if (!strcmp(o, "--region")) A.region = v;
        else usage();
        i++;
    }
    if (!(1 <= A.dmin && A.dmin <= A.d0 && A.d0 <= A.dmax && A.dmax <= 15)) {
        fprintf(stderr, "bk_relay: need 1 <= dmin <= d0 <= dmax <= 15\n");
        return 1;
    }
    signal(SIGPIPE, SIG_IGN);
    struct sigaction sa = { 0 };
    sa.sa_handler = on_term;
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);

    lfd = socket(AF_INET, SOCK_STREAM, 0);
    int one = 1;
    setsockopt(lfd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    struct sockaddr_in sin = { .sin_family = AF_INET, .sin_port = htons((uint16_t)A.port) };
    inet_pton(AF_INET, A.host, &sin.sin_addr);
    if (bind(lfd, (struct sockaddr *)&sin, sizeof sin) < 0 || listen(lfd, 8) < 0) {
        perror("bk-relay: listen");
        return 1;
    }
    fcntl(lfd, F_SETFL, fcntl(lfd, F_GETFL) | O_NONBLOCK);
    epfd = epoll_create1(0);
    struct epoll_event lev = { .events = EPOLLIN, .data.ptr = NULL };
    epoll_ctl(epfd, EPOLL_CTL_ADD, lfd, &lev);
    LOG("listening on %s:%d, D %d (%d-%d), lower after %.0f s", A.host, A.port, A.d0, A.dmin,
        A.dmax, A.lower_after);
    if (*A.lobby_url) {
        lobby = lobby_start(A.lobby_url, A.lobby_serverurl, A.lobby_client_url, A.lobby_appkey,
                            A.region, A.game_name, A.server_name, 2, 300.0);
        lobby_upd();
    }

    double last_sweep = now_s(), last_stats = now_s();
    while (!stopping) {
        double now = now_s(), due = now + 1.0;
        for (int i = 0; i < nmatches; i++)
            if (!matches[i]->repair && matches[i]->next_emit < due) due = matches[i]->next_emit;
        double tmo = due - now;
        if (tmo < 0) tmo = 0;
        if (tmo > 1.0) tmo = 1.0;
        struct epoll_event ev[32];
        int n = epoll_wait(epfd, ev, 32, (int)(tmo * 1000 + 0.999));
        for (int i = 0; i < n; i++) {
            client *c = ev[i].data.ptr;
            if (!c) { accept_one(); continue; }
            if (c->dead) continue;
            if (ev[i].events & (EPOLLIN | EPOLLHUP | EPOLLERR)) {
                ssize_t k = recv(c->fd, c->rx + c->rxn, sizeof c->rx - c->rxn, 0);
                if (k <= 0) {
                    if (k < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) continue;
                    cdrop(c);
                    continue;
                }
                c->rxn += (size_t)k;
                service(c, now_s());
            }
        }
        now = now_s();
        for (int i = nmatches - 1; i >= 0; i--)
            if (i < nmatches) m_tick(matches[i], now);
        for (int i = 0; i < MAX_CLIENTS; i++)
            if (clients[i]) cflush(clients[i]);
        reap();
        if (now - last_sweep > 5.0) {
            for (int i = 0; i < MAX_CLIENTS; i++)
                if (clients[i] && !clients[i]->named && now - clients[i]->born > HELLO_TIMEOUT)
                    cdrop(clients[i]);
            reap();
            last_sweep = now;
        }
        if (now - last_stats > STATS_INTERVAL) {
            LOG("stats {'matches': %u, 'crc_ok': %u, 'crc_bad': %u}", st_matches, st_crc_ok, st_crc_bad);
            last_stats = now;
        }
    }
    LOG("shutting down");
    if (lobby) lobby_shutdown(lobby);
    return 0;
}
