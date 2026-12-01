// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
/* webos-touchd / touchinject - freestanding i386 input daemon for the webOS
 * emulator guest.
 *
 * Creates a uinput device that hidd's touchpanel plugin reads (the overlay
 * points /dev/input/touchp0 at it), turns host pointer commands into the
 * events that plugin expects (BTN_LEFT press/release), and publishes the
 * current pointer position in VirtualBox absolute coordinates (0..65535) for
 * libwebos_touchshim.so.
 *
 * Two control channels:
 *
 *   1. A FIFO (argv[1], default /tmp/touch.fifo), legacy text commands, used
 *      by the dev shell.  Fine for scripted taps, slow for gestures.
 *
 *   2. A dedicated TCP socket on port 2324 (WTP protocol, below), forwarded
 *      by QEMU to 127.0.0.1 only.  A persistent connection carries ordered,
 *      time-stamped batches.  The daemon replays each batch against
 *      CLOCK_MONOTONIC, so sample spacing is accurate even though the host
 *      and guest clocks are unrelated.
 *
 * WTP/1 wire format (little endian, i386 guest):
 *
 *   header: 'W','T','C','1' (0x31435457), u16 kind, u16 count
 *   batch:  count * 12-byte events
 *             u32 dt_us   delay before this event, relative to the previous
 *                         event in the same batch (first: batch start)
 *             u16 type    1=down 2=move 3=up 4=syn 5=cancel
 *             s16 x, y    screen pixels
 *             u16 flags   reserved, must be 0
 *   hello:  no payload, reply announces protocol and geometry
 *   abort:  release immediately (no payload)
 *   ping:   no payload, reply echoes
 *   trace:  no payload, reply returns the recent injection trace
 *
 * Replies are 'W','T','R','1' (0x31525457), s32 status, then payload.
 *
 * Safety: the socket accepts pointer records only - there is no command
 * execution, file access, or configuration path.  It is bound inside the
 * guest and QEMU forwards it to loopback only.  Any disconnect, abort, new
 * connection, or 30 s of silence while pressed releases the touch, so a
 * stranded press cannot outlive its host client.
 *
 * Build: scripts/build-touchinject.sh
 */
typedef unsigned char u8;
typedef unsigned short u16;
typedef short s16;
typedef unsigned int u32;
typedef int s32;
typedef long ssize;

#define SYS_exit 1
#define SYS_read 3
#define SYS_write 4
#define SYS_open 5
#define SYS_close 6
#define SYS_lseek 19
#define SYS_ioctl 54
#define SYS_select 82
#define SYS_nanosleep 162
#define SYS_mknod 14
#define SYS_socketcall 102
#define SYS_clock_gettime 265
#define SYS_fcntl64 221

#define SYS_socketcall_socket 1
#define SYS_socketcall_bind 2
#define SYS_socketcall_listen 4
#define SYS_socketcall_accept 5
#define SYS_socketcall_send 9
#define SYS_socketcall_recv 10
#define SYS_socketcall_setsockopt 14

#define O_RDONLY 0
#define O_WRONLY 1
#define O_RDWR 2
#define O_NONBLOCK 04000
#define O_TRUNC 01000
#define O_CREAT 0100

#define SEEK_SET 0

#define EV_SYN 0
#define EV_KEY 1
#define EV_ABS 3
#define SYN_REPORT 0
#define ABS_X 0x00
#define ABS_Y 0x01
#define ABS_PRESSURE 0x18
#define BTN_LEFT 0x110
#define BTN_TOUCH 0x14a

#define UI_SET_EVBIT 0x40045564
#define UI_SET_KEYBIT 0x40045565
#define UI_SET_ABSBIT 0x40045567
#define UI_DEV_CREATE 0x5501

#define AF_INET 2
#define SOCK_STREAM 1
#define SOL_SOCKET 1
#define SO_REUSEADDR 2
#define IPPROTO_TCP 6
#define TCP_NODELAY 1
#define MSG_DONTWAIT 0x40
#define MSG_NOSIGNAL 0x4000
#define MSG_PEEK 2

#define CLOCK_MONOTONIC 1
#define WTP_PORT 2324

#define F_SETFL 4
#define F_GETFL 3

/* Screen geometry, overridden from /tmp/webos-touch.geom ("W H") so the same
 * daemon works for the 480x800 phone and the 1024x768 TouchPad profiles. */
static int SCREEN_W = 480;
static int SCREEN_H = 800;
#define POS_FILE "/tmp/webos-touch.pos"
#define IOCTL_TRACE_ON "/tmp/webos-touch.ioctl-on"

struct input_event {
    u32 sec;
    u32 usec;
    u16 type;
    u16 code;
    s32 value;
};

struct input_id { u16 bustype, vendor, product, version; };

struct uinput_user_dev {
    char name[80];
    struct input_id id;
    u32 ff_effects_max;
    s32 absmax[64];
    s32 absmin[64];
    s32 absfuzz[64];
    s32 absflat[64];
};

struct timespec { s32 tv_sec; s32 tv_nsec; };
struct timeval { s32 tv_sec; s32 tv_usec; };
struct sockaddr_in {
    u16 sin_family;
    u16 sin_port;
    u32 sin_addr;
    u8 sin_zero[8];
};

static int fd_uinput = -1;
static int fd_pos = -1;
static int fd_fifo = -1;
static int fd_listen = -1;
static int fd_client = -1;
static int pressed;
static u32 event_seq;
static u32 pending_dropped;
static u32 last_activity;
static int batch_should_stop(void);
static void client_drop(void);

/* ------------------------------------------------------------------ */
/* raw syscalls                                                        */
/* ------------------------------------------------------------------ */
static long sc5(long n, long a, long b, long c, long d, long e)
{
#ifdef WEBOS_TOUCHD_TEST
    extern long test_syscall(long, long, long, long, long, long);
    return test_syscall(n, a, b, c, d, e);
#else
    long r;
    __asm__ volatile("int $0x80" : "=a"(r)
                     : "a"(n), "b"(a), "c"(b), "d"(c), "S"(d), "D"(e)
                     : "memory");
    return r;
#endif
}

#define sys0(n) sc5(n, 0, 0, 0, 0, 0)
#define sys1(n, a) sc5(n, (long)(a), 0, 0, 0, 0)
#define sys2(n, a, b) sc5(n, (long)(a), (long)(b), 0, 0, 0)
#define sys3(n, a, b, c) sc5(n, (long)(a), (long)(b), (long)(c), 0, 0)
#define sys4(n, a, b, c, d) sc5(n, (long)(a), (long)(b), (long)(c), (long)(d), 0)
#define sys5(n, a, b, c, d, e) sc5(n, (long)(a), (long)(b), (long)(c), (long)(d), (long)(e))

static long socketcall(int call, unsigned long *args)
{
    return sc5(SYS_socketcall, call, (long)args, 0, 0, 0);
}

static void zero(void *p, u32 n)
{
    u8 *b = (u8 *)p;
    u32 i;
    for (i = 0; i < n; i++) b[i] = 0;
}

static u32 slen(const char *s)
{
    u32 n = 0;
    while (s[n]) n++;
    return n;
}

static void put(const char *s) { sys3(SYS_write, 1, s, slen(s)); }

static void put_num(u32 v)
{
    char b[12];
    int n = 0;
    do { b[n++] = (char)('0' + v % 10); v /= 10; } while (v);
    while (n) sys3(SYS_write, 1, &b[--n], 1);
}

static void delay(long ms)
{
    struct timespec ts;
    ts.tv_sec = ms / 1000;
    ts.tv_nsec = (ms % 1000) * 1000000L;
    sys2(SYS_nanosleep, &ts, 0);
}

/* ------------------------------------------------------------------ */
/* monotonic clock                                                     */
/* ------------------------------------------------------------------ */
static int have_clock;
static u32 clock_epoch_s;
static u32 clock_epoch_us;

static u32 now_us(void)
{
    struct timespec ts;
    long r = sys2(SYS_clock_gettime, CLOCK_MONOTONIC, &ts);
    if (r < 0) {
        if (!have_clock) {
            struct timeval tv;
            /* i386 gettimeofday(78) returns microseconds */
            if (sc5(78, (long)&tv, 0, 0, 0, 0) == 0)
                return (u32)(tv.tv_sec * 1000000u + tv.tv_usec);
        }
        return 0;
    }
    return (u32)(ts.tv_sec * 1000000u + ts.tv_nsec / 1000);
}

static int sleep_until(u32 target_us)
{
    for (;;) {
        if (batch_should_stop()) return -1;
        u32 now = now_us();
        u32 delta;
        struct timespec ts;
        if (now == 0) {           /* no clock: best effort */
            delay(1);
            return 0;
        }
        if ((s32)(target_us - now) <= 0)
            return 0;
        delta = target_us - now;
        if (delta > 10000) delta = 10000; /* poll disconnect/abort within 10 ms */
        ts.tv_sec = delta / 1000000u;
        ts.tv_nsec = (delta % 1000000u) * 1000u;
        sys2(SYS_nanosleep, &ts, 0);
    }
}

/* ------------------------------------------------------------------ */
/* uinput device                                                       */
/* ------------------------------------------------------------------ */
static void emit(u16 type, u16 code, s32 value)
{
    struct input_event ev;
    ev.sec = 0; ev.usec = 0; ev.type = type; ev.code = code; ev.value = value;
    sys3(SYS_write, fd_uinput, &ev, sizeof(ev));
}

static void syn(void) { emit(EV_SYN, SYN_REPORT, 0); }

/* ---- shared position: VirtualBox absolute coords, fixed-width ASCII ---- */
/* The shim preads this file on every ioctl.  Fixed width ("%05d %05d\n")
 * means the daemon never truncates and can update in place with lseek+write,
 * avoiding per-sample open/close overhead. */
static void write_pos_vx(int vx, int vy)
{
    char buf[16];
    int n = 0, i;
    char tmp[6];
    int t;

    if (vx < 0) vx = 0;
    if (vx > 65535) vx = 65535;
    if (vy < 0) vy = 0;
    if (vy > 65535) vy = 65535;

    t = 0;
    do { tmp[t++] = (char)('0' + vx % 10); vx /= 10; } while (vx);
    while (t < 5) tmp[t++] = '0';
    while (t) buf[n++] = tmp[--t];
    buf[n++] = ' ';
    t = 0;
    do { tmp[t++] = (char)('0' + vy % 10); vy /= 10; } while (vy);
    while (t < 5) tmp[t++] = '0';
    while (t) buf[n++] = tmp[--t];
    buf[n++] = '\n';

    if (fd_pos < 0) {
        fd_pos = (int)sys3(SYS_open, POS_FILE, O_WRONLY | O_CREAT, 0644);
        if (fd_pos < 0)
            return;
    }
    sys3(SYS_lseek, fd_pos, 0, SEEK_SET);
    sys3(SYS_write, fd_pos, buf, n);
}

static void read_geometry(void)
{
    char buf[32];
    int fd = (int)sys3(SYS_open, "/tmp/webos-touch.geom", O_RDONLY, 0);
    long n;
    int w = 0, h = 0, i = 0;
    if (fd < 0)
        return;
    n = sys3(SYS_read, fd, buf, sizeof(buf) - 1);
    sys3(SYS_close, fd, 0, 0);
    if (n <= 0)
        return;
    buf[n] = 0;
    while (i < n && buf[i] >= '0' && buf[i] <= '9') w = w * 10 + (buf[i++] - '0');
    while (i < n && (buf[i] < '0' || buf[i] > '9')) i++;
    while (i < n && buf[i] >= '0' && buf[i] <= '9') h = h * 10 + (buf[i++] - '0');
    if (w > 0 && h > 0) {
        SCREEN_W = w;
        SCREEN_H = h;
    }
}

static void write_pos_px(int x, int y)
{
    write_pos_vx(x * 65535 / SCREEN_W, y * 65535 / SCREEN_H);
}

static int create_device(void)
{
    static struct uinput_user_dev dev;
    const char *name = "webOS Virtual Touchscreen";
    int i;

    zero(&dev, sizeof(dev));
    for (i = 0; name[i] && i < 79; i++) dev.name[i] = name[i];
    dev.id.bustype = 0x18;
    dev.id.vendor = 0x5041;
    dev.id.product = 0x0001;
    dev.absmin[ABS_X] = 0; dev.absmax[ABS_X] = SCREEN_W;
    dev.absmin[ABS_Y] = 0; dev.absmax[ABS_Y] = SCREEN_H;
    dev.absmin[ABS_PRESSURE] = 0; dev.absmax[ABS_PRESSURE] = 255;

    fd_uinput = (int)sys3(SYS_open, "/dev/uinput", O_WRONLY, 0);
    if (fd_uinput < 0)
        fd_uinput = (int)sys3(SYS_open, "/dev/input/uinput", O_WRONLY, 0);
    if (fd_uinput < 0) {
        put("webos-touchd: cannot open /dev/uinput\n");
        return -1;
    }
    sys3(SYS_ioctl, fd_uinput, UI_SET_EVBIT, EV_KEY);
    sys3(SYS_ioctl, fd_uinput, UI_SET_EVBIT, EV_ABS);
    sys3(SYS_ioctl, fd_uinput, UI_SET_KEYBIT, BTN_LEFT);
    sys3(SYS_ioctl, fd_uinput, UI_SET_KEYBIT, BTN_TOUCH);
    /* Advertise every key code: real keyboard events are forwarded through
     * this device, and uinput silently drops codes that were not enabled. */
    for (i = 1; i < 256; i++)
        sys3(SYS_ioctl, fd_uinput, UI_SET_KEYBIT, i);
    sys3(SYS_ioctl, fd_uinput, UI_SET_ABSBIT, ABS_X);
    sys3(SYS_ioctl, fd_uinput, UI_SET_ABSBIT, ABS_Y);
    sys3(SYS_ioctl, fd_uinput, UI_SET_ABSBIT, ABS_PRESSURE);

    if (sys3(SYS_write, fd_uinput, &dev, sizeof(dev)) != (long)sizeof(dev))
        return -1;
    if (sys3(SYS_ioctl, fd_uinput, UI_DEV_CREATE, 0) < 0)
        return -1;
    return 0;
}

/* ------------------------------------------------------------------ */
/* touch primitives                                                    */
/* ------------------------------------------------------------------ */
static void press(int x, int y)
{
    write_pos_px(x, y);
    emit(EV_ABS, ABS_X, x);
    emit(EV_ABS, ABS_Y, y);
    emit(EV_KEY, BTN_LEFT, 1);
    syn();
    pressed = 1;
}

static void release_touch(void)
{
    emit(EV_KEY, BTN_LEFT, 0);
    syn();
    pressed = 0;
    /* A trailing SYN lets the vendor plugin close its touch state even when
     * the release edge was coalesced into the same read batch.  The kernel
     * suppresses SYN_REPORT when nothing preceded it, so update pressure
     * first to make the sample deliverable. */
    delay(12);
    emit(EV_ABS, ABS_PRESSURE, 0);
    syn();
}

static void move_to(int x, int y)
{
    write_pos_px(x, y);
    if (pressed) {
        /* Absolute coordinates are also the "something happened" event that
         * makes the kernel forward the following SYN_REPORT.  Without this,
         * a move-only SYN is suppressed by the input core and hidd never
         * re-samples the position. */
        emit(EV_ABS, ABS_X, x);
        emit(EV_ABS, ABS_Y, y);
        syn();
    }
}

/* ------------------------------------------------------------------ */
/* injection trace ring (host-readable instrumentation)                */
/* ------------------------------------------------------------------ */
#define TRACE_N 4096
struct trace_rec {
    u32 seq;
    u32 target_us;
    u32 actual_us;
    u16 type;
    s16 x;
    s16 y;
    u16 pad;
};
static struct trace_rec trace[TRACE_N];
static u32 trace_head, trace_count;

static void trace_add(u16 type, int x, int y, u32 target_us, u32 actual_us)
{
    struct trace_rec *r = &trace[trace_head];
    r->seq = ++event_seq;
    r->target_us = target_us;
    r->actual_us = actual_us;
    r->type = type;
    r->x = (s16)x;
    r->y = (s16)y;
    r->pad = 0;
    trace_head = (trace_head + 1) % TRACE_N;
    if (trace_count < TRACE_N)
        trace_count++;
}

/* ------------------------------------------------------------------ */
/* WTP protocol                                                        */
/* ------------------------------------------------------------------ */
#define WTP_MAGIC 0x31435457u   /* "WTC1" */
#define WTR_MAGIC 0x31525457u   /* "WTR1" */
#define WTP_VERSION 1

#define WTP_BATCH 1
#define WTP_HELLO 2
#define WTP_ABORT 3
#define WTP_PING 4
#define WTP_TRACE 5

struct wtp_hdr {
    u32 magic;
    u16 kind;
    u16 count;
};

struct wtp_ev {
    u32 dt_us;
    u16 type;
    s16 x;
    s16 y;
    u16 flags;
};

#define WTP_EV_DOWN 1
#define WTP_EV_MOVE 2
#define WTP_EV_UP 3
#define WTP_EV_SYN 4
#define WTP_EV_CANCEL 5

static void client_send(const void *p, u32 n)
{
    unsigned long a[4];
    u32 off = 0;
    if (fd_client < 0)
        return;
    while (off < n) {
        a[0] = fd_client;
        a[1] = (unsigned long)((const u8 *)p + off);
        a[2] = n - off;
        a[3] = MSG_NOSIGNAL | MSG_DONTWAIT;
        long r = socketcall(SYS_socketcall_send, a);
        if (r <= 0) {
            client_drop(); /* never block the input owner on a stalled reader */
            return;
        }
        off += (u32)r;
    }
}

static void reply_status(s32 status)
{
    struct { u32 magic; s32 status; } r;
    r.magic = WTR_MAGIC;
    r.status = status;
    client_send(&r, sizeof(r));
}

static void reply_hello(void)
{
    struct { u32 magic; s32 status; u32 ver, w, h, flags; } r;
    r.magic = WTR_MAGIC;
    r.status = 0;
    r.ver = WTP_VERSION;
    r.w = (u32)SCREEN_W;
    r.h = (u32)SCREEN_H;
    r.flags = 1;   /* 1 = monotonic timestamps, 2 = trace (bit0=1) */
    client_send(&r, sizeof(r));
}

static void reply_ping(u32 token)
{
    struct { u32 magic; s32 status; u32 token; } r;
    r.magic = WTR_MAGIC;
    r.status = 0;
    r.token = token;
    client_send(&r, sizeof(r));
}

static void reply_trace(void)
{
    struct { u32 magic; s32 status; u32 count, dropped, head; } h;
    u32 i, n;
    h.magic = WTR_MAGIC;
    h.status = 0;
    h.count = trace_count;
    h.dropped = pending_dropped;
    h.head = trace_head;
    client_send(&h, sizeof(h));
    if (trace_count == 0)
        return;
    i = (trace_head + TRACE_N - trace_count) % TRACE_N;
    for (n = 0; n < trace_count; n++) {
        client_send(&trace[i], sizeof(trace[i]));
        i = (i + 1) % TRACE_N;
    }
}

/* Execute one batch.  Events are scheduled against a monotonic origin so
 * jitter does not accumulate.  A "cancel" event releases immediately and
 * aborts the rest of the batch. */
static int run_batch(const struct wtp_ev *evs, int n, u32 origin_us)
{
    int i;
    u32 target = origin_us;

    for (i = 0; i < n; i++) {
        const struct wtp_ev *e = &evs[i];
        u32 actual;

        if (e->dt_us)
            target += e->dt_us;
        if (sleep_until(target) < 0) return -2;
        actual = now_us();

        switch (e->type) {
        case WTP_EV_DOWN:
            press(e->x, e->y);
            trace_add(WTP_EV_DOWN, e->x, e->y, target, actual);
            break;
        case WTP_EV_MOVE:
            move_to(e->x, e->y);
            trace_add(WTP_EV_MOVE, e->x, e->y, target, actual);
            break;
        case WTP_EV_UP:
            release_touch();
            trace_add(WTP_EV_UP, e->x, e->y, target, actual);
            break;
        case WTP_EV_SYN:
            syn();
            trace_add(WTP_EV_SYN, e->x, e->y, target, actual);
            break;
        case WTP_EV_CANCEL:
            release_touch();
            trace_add(WTP_EV_CANCEL, e->x, e->y, target, actual);
            return 0;
        case 6:   /* bench: schedule only, no injection (safe timing probe) */
            trace_add(6, e->x, e->y, target, actual);
            break;
        default:
            break;
        }
    }
    return 0;
}

#define RBUF_SIZE 8192
static u8 rbuf[RBUF_SIZE];
static u32 rlen;
static u32 active_batch_bytes;

/* No commands or allocations: reject malformed input before emitting events. */
#define MAX_BATCH_US 10000000u
static int valid_batch(const struct wtp_ev *events, u32 count)
{
    u32 i, total = 0;
    for (i = 0; i < count; i++) {
        const struct wtp_ev *e = &events[i];
        if (e->dt_us > MAX_BATCH_US - total || e->flags ||
            e->type < WTP_EV_DOWN || e->type > 6 ||
            e->x < 0 || e->x >= SCREEN_W || e->y < 0 || e->y >= SCREEN_H)
            return 0;
        total += e->dt_us;
    }
    return 1;
}

static int is_abort(const void *p, u32 n)
{
    const struct wtp_hdr *h = p;
    return n >= sizeof(*h) && h->magic == WTP_MAGIC &&
        h->kind == WTP_ABORT && h->count == 0;
}

static int batch_should_stop(void)
{
    unsigned long a[4];
    struct wtp_hdr next;
    long n;
    if (fd_client < 0) return 1;
    if (rlen >= active_batch_bytes &&
        is_abort(rbuf + active_batch_bytes, rlen - active_batch_bytes)) {
        if (pressed) release_touch();
        return 1;
    }
    a[0] = fd_client; a[1] = (unsigned long)&next;
    a[2] = sizeof(next); a[3] = MSG_DONTWAIT | MSG_PEEK;
    n = socketcall(SYS_socketcall_recv, a);
    if (n == 0 || (n < 0 && n != -11 && n != -4)) {
        client_drop();
        return 1;
    }
    if (n > 0 && is_abort(&next, (u32)n)) {
        if (pressed) release_touch();
        return 1;
    }
    return 0;
}

static void client_drop(void)
{
    if (fd_client >= 0) {
        if (pressed)
            release_touch();
        sys3(SYS_close, fd_client, 0, 0);
        fd_client = -1;
        rlen = 0;
        put("webos-touchd: client disconnected");
        if (pressed) put(" (touch released)");
        put("\n");
    }
}

/* Parse as many complete messages as are buffered.  Returns -1 if the stream
 * is corrupt (caller drops the connection). */
static int client_parse(void)
{
    while (rlen >= sizeof(struct wtp_hdr)) {
        struct wtp_hdr *h = (struct wtp_hdr *)rbuf;
        u32 need;
        if (h->magic != WTP_MAGIC)
            return -1;
        if (h->kind < WTP_BATCH || h->kind > WTP_TRACE ||
            (h->kind != WTP_BATCH && h->count != 0))
            return -1;

        if (h->kind == WTP_BATCH)
            need = sizeof(struct wtp_hdr) + (u32)h->count * sizeof(struct wtp_ev);
        else
            need = sizeof(struct wtp_hdr);
        if (need > RBUF_SIZE)
            return -1;
        if (rlen < need)
            return 0;

        switch (h->kind) {
        case WTP_BATCH:
            if (!valid_batch((const struct wtp_ev *)(rbuf + sizeof(*h)), h->count))
                return -1;
            active_batch_bytes = need;
            {
                u32 origin = now_us();
                int result = run_batch((const struct wtp_ev *)(rbuf + sizeof(struct wtp_hdr)),
                                      h->count, origin);
                if (fd_client < 0) return 0;
                reply_status(result);
            }
            active_batch_bytes = 0;
            break;
        case WTP_HELLO:
            reply_hello();
            break;
        case WTP_ABORT:
            if (pressed)
                release_touch();
            reply_status(0);
            break;
        case WTP_PING:
            reply_ping(0);
            break;
        case WTP_TRACE:
            reply_trace();
            break;
        default:
            reply_status(-1);
            break;
        }

        if (fd_client < 0) return 0;
        rlen -= need;
        if (rlen) {
            u32 i;
            for (i = 0; i < rlen; i++)
                rbuf[i] = rbuf[need + i];
        }
    }
    return 0;
}

static void client_read(void)
{
    unsigned long a[4];
    long n;
    a[0] = fd_client;
    a[1] = (unsigned long)(rbuf + rlen);
    a[2] = RBUF_SIZE - rlen;
    a[3] = MSG_DONTWAIT;
    n = socketcall(SYS_socketcall_recv, a);
    if (n == 0) {                 /* orderly shutdown */
        client_drop();
        return;
    }
    if (n < 0)
        return;                   /* EAGAIN or interrupted */
    last_activity = now_us();
    rlen += (u32)n;
    if (client_parse() < 0) {
        put("webos-touchd: protocol error, dropping client\n");
        client_drop();
    }
}

/* ------------------------------------------------------------------ */
/* FIFO legacy commands                                                */
/* ------------------------------------------------------------------ */
static int parse_int(const char **p)
{
    int v = 0;
    while (**p == ' ') (*p)++;
    while (**p >= '0' && **p <= '9') { v = v * 10 + (**p - '0'); (*p)++; }
    return v;
}

static int starts(const char *s, const char *pfx)
{
    while (*pfx) { if (*s++ != *pfx++) return 0; }
    return 1;
}

static void handle(char *line)
{
    const char *p = line;

    if (starts(line, "tapvx")) {
        p = line + 5;
        int vx = parse_int(&p), vy = parse_int(&p);
        write_pos_vx(vx, vy);
        emit(EV_KEY, BTN_LEFT, 1); syn();
        pressed = 1;
        delay(50);
        release_touch();
    } else if (starts(line, "tap")) {
        p = line + 3;
        int x = parse_int(&p), y = parse_int(&p);
        /* The vendor plugin generates the touch-down from the button-release
         * handler (see touchshim.c notes); a single release event plus SYN is
         * therefore exactly one tap. */
        write_pos_px(x, y);
        emit(EV_KEY, BTN_LEFT, 1);
        syn();
        pressed = 1;
        delay(110);
        release_touch();
        delay(40);
        syn();
        delay(40);
    } else if (starts(line, "down")) {
        p = line + 4;
        press(parse_int(&p), parse_int(&p));
    } else if (starts(line, "move")) {
        p = line + 4;
        move_to(parse_int(&p), parse_int(&p));
    } else if (starts(line, "up")) {
        release_touch();
    } else if (starts(line, "flick")) {
        p = line + 5;
        int x1 = parse_int(&p), y1 = parse_int(&p);
        int x2 = parse_int(&p), y2 = parse_int(&p);
        int steps = parse_int(&p);
        int pause = parse_int(&p);
        int i;
        if (steps < 2) steps = 10;
        if (pause <= 0) pause = 16;
        press(x1, y1);
        delay(40);
        for (i = 1; i <= steps; i++) {
            delay(pause);
            move_to(x1 + (x2 - x1) * i / steps,
                    y1 + (y2 - y1) * i / steps);
        }
        release_touch();
    } else if (starts(line, "drag") || starts(line, "swipe")) {
        p = line + 5;
        int x1 = parse_int(&p), y1 = parse_int(&p);
        int x2 = parse_int(&p), y2 = parse_int(&p);
        int steps = parse_int(&p);
        int i;
        if (steps < 2) steps = 12;
        press(x1, y1);
        delay(50);
        for (i = 1; i <= steps; i++) {
            delay(50);
            move_to(x1 + (x2 - x1) * i / steps,
                    y1 + (y2 - y1) * i / steps);
        }
        release_touch();
    }
}

static void fifo_read(void)
{
    char chunk[512];
    static char buf[512];
    static int len;
    long n = sys3(SYS_read, fd_fifo, chunk, sizeof(chunk));
    long k;
    if (n <= 0)
        return;
    last_activity = now_us();
    for (k = 0; k < n; k++) {
        char c = chunk[k];
        if (c == '\n') {
            buf[len] = 0;
            if (len) handle(buf);
            len = 0;
        } else if (len < (int)sizeof(buf) - 1) {
            buf[len++] = c;
        }
    }
}

/* ------------------------------------------------------------------ */
/* socket setup                                                        */
/* ------------------------------------------------------------------ */
static int setup_socket(void)
{
    struct sockaddr_in sa;
    unsigned long a[5];
    int one = 1;
    int fd;

    a[0] = AF_INET;
    a[1] = SOCK_STREAM;
    a[2] = 0;
    fd = (int)socketcall(SYS_socketcall_socket, a);
    if (fd < 0)
        return -1;

    a[0] = fd; a[1] = (unsigned long)&one; a[2] = sizeof(one);
    socketcall(SYS_socketcall_setsockopt,
               (unsigned long[]){ fd, SOL_SOCKET, SO_REUSEADDR,
                                  (unsigned long)&one, sizeof(one) });

    zero(&sa, sizeof(sa));
    (void)a;
    sa.sin_family = AF_INET;
    sa.sin_port = (u16)((WTP_PORT << 8) | (WTP_PORT >> 8)); /* htons */
    sa.sin_addr = 0;                                         /* INADDR_ANY */

    a[0] = fd; a[1] = (unsigned long)&sa; a[2] = sizeof(sa);
    if (socketcall(SYS_socketcall_bind, a) < 0) {
        sys3(SYS_close, fd, 0, 0);
        return -1;
    }
    a[0] = fd; a[1] = 4;
    if (socketcall(SYS_socketcall_listen, a) < 0) {
        sys3(SYS_close, fd, 0, 0);
        return -1;
    }
    /* Non-blocking accept: the main loop polls at ~3 ms instead of relying on
     * select() for the listener, which this 2.6.26 i386 kernel does not report
     * reliably for user-net forwarded connections. */
    sys3(SYS_fcntl64, fd, F_SETFL, (long)(sys3(SYS_fcntl64, fd, F_GETFL, 0) | O_NONBLOCK));
    return fd;
}

static void accept_client(void)
{
    unsigned long a[3];
    int fd;
    int one = 1;
    a[0] = fd_listen; a[1] = 0; a[2] = 0;
    fd = (int)socketcall(SYS_socketcall_accept, a);
    if (fd < 0)
        return;
    if (fd_client >= 0)
        client_drop();            /* one owner at a time, release first */
    fd_client = fd;
    rlen = 0;
    last_activity = now_us();
    socketcall(SYS_socketcall_setsockopt,
               (unsigned long[]){ fd, IPPROTO_TCP, TCP_NODELAY,
                                  (unsigned long)&one, sizeof(one) });
    put("webos-touchd: client connected\n");
}

/* ------------------------------------------------------------------ */
/* entry                                                               */
/* ------------------------------------------------------------------ */
#ifndef WEBOS_TOUCHD_TEST
void _start(void)
{
    long *sp;
    __asm__ volatile("mov %%esp, %0" : "=r"(sp));
    char **argv = (char **)(sp + 1);
    int argc = (int)sp[0];
    const char *fifo = "/tmp/touch.fifo";
    u32 last_tick;

    if (argc > 1 && argc < 8 && argv[1] && argv[1][0] == '/')
        fifo = argv[1];

    read_geometry();
    if (create_device() < 0)
        sys1(SYS_exit, 1);
    put("webos-touchd: virtual input device created (");
    put_num(SCREEN_W); put("x"); put_num(SCREEN_H); put(")\n");

    /* position file: create now so the shim finds it on the first ioctl */
    fd_pos = (int)sys3(SYS_open, POS_FILE, O_WRONLY | O_CREAT, 0644);
    if (fd_pos >= 0) {
        sys3(SYS_lseek, fd_pos, 0, SEEK_SET);
        sys3(SYS_write, fd_pos, "32767 32767\n", 12);
    }
    write_pos_px(SCREEN_W / 2, SCREEN_H / 2);

    /* legacy FIFO */
    sys3(SYS_mknod, (long)fifo, 0010666, 0);
    fd_fifo = (int)sys3(SYS_open, fifo, O_RDWR | O_NONBLOCK, 0);
    if (fd_fifo < 0) {
        put("webos-touchd: cannot open fifo\n");
        /* keep running: the socket is the primary channel now */
    }

    fd_listen = setup_socket();
    if (fd_listen < 0) {
        put("webos-touchd: cannot listen on tcp/");
        put_num(WTP_PORT);
        put("\n");
    } else {
        put("webos-touchd: WTP/1 listening on tcp/");
        put_num(WTP_PORT);
        put("\n");
    }

    last_activity = now_us();
    last_tick = last_activity;

    for (;;) {
        u32 now;

        /* Poll rather than select: cheap at 3 ms and reliable on this kernel.
         * Batches are replayed against their own monotonic origin, so the poll
         * interval does not affect inter-sample spacing. */
        if (fd_fifo >= 0)
            fifo_read();
        /* accept_client is nonblocking and replaces any previous owner.  Poll
         * even when a descriptor was restored from a QEMU snapshot: its host
         * connection no longer exists, so waiting for it to close would make
         * touch permanently unavailable after quick resume. */
        if (fd_listen >= 0)
            accept_client();
        if (fd_client >= 0)
            client_read();

        now = now_us();
        if (now) {
            /* Never leave a touch pressed after a host disappears without a
             * clean FIN (crash, suspend, killed network). */
            if (pressed && (s32)(now - last_activity) > 30000000)
                release_touch();
        }

        delay(3);
    }
}
#endif
