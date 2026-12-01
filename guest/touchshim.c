// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
// SPDX-FileComment: Additional permission under GPL-3.0 section 7: this shim may
// be loaded, linked and run with the proprietary webOS hidd process for the
// purpose of using the emulator, and distributed for that purpose, without the
// shim's GPL licence extending to that proprietary program. See
// THIRD_PARTY_NOTICES.md. This permission grants no rights to vendor software.
/* libwebos_touchshim.so - LD_PRELOAD compatibility shim for hidd on QEMU.
 *
 * The webOS 2.2.4 SDK image's touchpanel plugin (libhidtouchpanel.so, built
 * from Src/Arch/Qemux86/HidTouchpanel.c) does not read a Linux touchscreen.
 * It reads a merged input device ("/dev/input/touchp0" after the overlay
 * patch) for EV_KEY/EV_SYN events and, when the left button goes down, asks
 * VirtualBox for the absolute pointer position through the VBoxGuest driver:
 *
 *     fd = open("/dev/vboxadd", O_RDWR);
 *     ioctl(fd, 0xC0005603, &req);
 *     // req.status >= 0 on success; req.x / req.y are 0..65535
 *
 * The plugin scales x/65535*screen_width and emits the Palm touch event stream
 * (BTN_TOUCH / ABS_X / ABS_Y) that LunaSysMgr consumes.
 *
 * QEMU has no VirtualBox PCI device, so vboxadd.ko refuses to load and the
 * plugin never gets a position.  The overlay image therefore:
 *   - creates /dev/vboxadd as a plain file so the plugin's open() succeeds;
 *   - preloads this shim into hidd only, which answers that one ioctl with the
 *     pointer position published by webos-touchd in /tmp/webos-touch.pos.
 *
 * Nothing else is interposed: open/close/read keep their normal behaviour,
 * which matters because hidd also initialises the Luna service bus.
 *
 * The position file is fixed width ("%05d %05d\n", VirtualBox 0..65535).  The
 * shim keeps one descriptor open and re-reads the 12 bytes with lseek+read on
 * every ioctl, so the hot path makes no open/close calls.
 *
 * Optional instrumentation: when /tmp/webos-touch.ioctl-on exists, each call
 * is appended to /tmp/webos-touch.ioctl.log as "MONOTONIC_US X Y\n" (capped).
 * This records the guest-side "injected -> hidd/Luna sampled" timing without
 * touching any vendor binary.
 *
 * Build: scripts/build-touchinject.sh (freestanding i386 shared object).
 */

typedef unsigned char u8;
typedef unsigned int u32;
typedef int s32;

#define SYS_read 3
#define SYS_write 4
#define SYS_open 5
#define SYS_close 6
#define SYS_lseek 19
#define SYS_ioctl 54
#define SYS_clock_gettime 265

#define O_RDONLY 0
#define O_WRONLY 1
#define O_CREAT 0100
#define O_APPEND 02000
#define SEEK_SET 0
#define O_TRUNC 01000

#define CLOCK_MONOTONIC 1
#define VBOX_IOCTL_GET_MOUSE 0xC0005603u
#define POS_FILE "/tmp/webos-touch.pos"
#define TRACE_ON "/tmp/webos-touch.ioctl-on"
#define TRACE_LOG "/tmp/webos-touch.ioctl.log"
#define TRACE_MAX 6000

struct timespec { s32 tv_sec; s32 tv_nsec; };

static long sc5(long n, long a, long b, long c, long d, long e)
{
    long r;
    __asm__ volatile("int $0x80" : "=a"(r)
                     : "a"(n), "b"(a), "c"(b), "d"(c), "S"(d), "D"(e)
                     : "memory");
    return r;
}

#define sys1(n, a) sc5(n, (long)(a), 0, 0, 0, 0)
#define sys2(n, a, b) sc5(n, (long)(a), (long)(b), 0, 0, 0)
#define sys3(n, a, b, c) sc5(n, (long)(a), (long)(b), (long)(c), 0, 0)
#define sys5(n, a, b, c, d, e) sc5(n, (long)(a), (long)(b), (long)(c), (long)(d), (long)(e))

static int pos_fd = -1;
static int trace_fd = -2;
static int trace_poll;
static int trace_count;
static char trace_buf[64];

static int read_pos(int *x, int *y)
{
    char buf[64];
    long n, i = 0;
    int vx = 0, vy = 0;

    if (pos_fd < 0) {
        pos_fd = (int)sys3(SYS_open, POS_FILE, O_RDONLY, 0);
        if (pos_fd < 0)
            return -1;
    }
    sys3(SYS_lseek, pos_fd, 0, SEEK_SET);
    n = sys3(SYS_read, pos_fd, buf, sizeof(buf) - 1);
    if (n <= 0)
        return -1;
    buf[n] = 0;

    while (i < n && (buf[i] < '0' || buf[i] > '9')) i++;
    while (i < n && buf[i] >= '0' && buf[i] <= '9') vx = vx * 10 + (buf[i++] - '0');
    while (i < n && (buf[i] < '0' || buf[i] > '9')) i++;
    while (i < n && buf[i] >= '0' && buf[i] <= '9') vy = vy * 10 + (buf[i++] - '0');

    *x = vx;
    *y = vy;
    return 0;
}

static void trace_ioctl(int x, int y)
{
    struct timespec ts;
    u32 us = 0;
    int n = 0, m;
    char tmp[12];
    u32 v;

    if (trace_fd < 0) {
        int on = (int)sys3(SYS_open, TRACE_LOG, O_WRONLY | O_CREAT | O_APPEND, 0644);
        if (on >= 0) {
            trace_fd = on;
            sys3(SYS_lseek, trace_fd, 0, SEEK_SET);
        }
    }
    if (trace_fd < 0 || trace_count >= TRACE_MAX)
        return;

    if (sys2(SYS_clock_gettime, CLOCK_MONOTONIC, (long)&ts) == 0)
        us = (u32)(ts.tv_sec * 1000000u + ts.tv_nsec / 1000u);

    v = us;
    m = 0;
    do { tmp[m++] = (char)('0' + v % 10); v /= 10; } while (v);
    while (m) trace_buf[n++] = tmp[--m];
    trace_buf[n++] = ' ';
    v = (u32)x;
    m = 0;
    do { tmp[m++] = (char)('0' + v % 10); v /= 10; } while (v);
    while (m) trace_buf[n++] = tmp[--m];
    trace_buf[n++] = ' ';
    v = (u32)y;
    m = 0;
    do { tmp[m++] = (char)('0' + v % 10); v /= 10; } while (v);
    while (m) trace_buf[n++] = tmp[--m];
    trace_buf[n++] = '\n';

    sys3(SYS_write, trace_fd, trace_buf, n);
    trace_count++;
}

/* Request layout used by libhidtouchpanel.so (see _MouseGetAbsoluteXY):
 *   +0x00 size, +0x04 version, +0x08 command,
 *   +0x0c status (>=0 ok), +0x1c x, +0x20 y
 */
struct vbox_mouse_req {
    u32 size;
    u32 version;
    u32 command;
    s32 status;
    u32 r0, r1, r2;
    s32 x;
    s32 y;
};

int ioctl(int fd, unsigned long request, void *arg)
{
    if (request == VBOX_IOCTL_GET_MOUSE && arg) {
        struct vbox_mouse_req *m = (struct vbox_mouse_req *)arg;
        int x = 0, y = 0;
        read_pos(&x, &y);
        m->status = 0;
        m->x = x;
        m->y = y;
        trace_ioctl(x, y);
        return 0;
    }
    return (int)sys3(SYS_ioctl, fd, (long)request, (long)arg);
}
