// SPDX-FileCopyrightText: 2026 HEARTU2
// SPDX-License-Identifier: GPL-3.0-only
/* Runs the production parser/scheduler with deterministic syscall adapters.
 * No QEMU, Linux input device, network connection or vendor code is required. */
#include <assert.h>
#include <stdio.h>
#include <string.h>
#define WEBOS_TOUCHD_TEST
#include "../guest/touchinject.c"

static u32 fake_us, disconnect_at;
static unsigned char sent[100000];
static unsigned sent_count, input_count;
static int stalled;

long test_syscall(long n, long a, long b, long c, long d, long e)
{
    (void)d; (void)e;
    if (n == SYS_clock_gettime) {
        struct timespec *ts = (void *)b;
        ts->tv_sec = fake_us / 1000000;
        ts->tv_nsec = (fake_us % 1000000) * 1000;
        return 0;
    }
    if (n == SYS_nanosleep) {
        struct timespec *ts = (void *)a;
        fake_us += ts->tv_sec * 1000000 + ts->tv_nsec / 1000;
        return 0;
    }
    if (n == SYS_write) {
        if (a == fd_uinput) input_count++;
        return c;
    }
    if (n == SYS_socketcall) {
        unsigned long *args = (void *)b;
        if (a == SYS_socketcall_recv)
            return disconnect_at && fake_us >= disconnect_at ? 0 : -11;
        if (a == SYS_socketcall_send) {
            if (stalled) return -11;
            assert(sent_count + args[2] <= sizeof(sent));
            memcpy(sent + sent_count, (void *)args[1], args[2]);
            sent_count += args[2];
            return args[2];
        }
    }
    return 0;
}

static void reset(void)
{
    fd_client = 7; fd_uinput = 8; fd_pos = 9;
    rlen = active_batch_bytes = sent_count = input_count = 0;
    trace_count = trace_head = event_seq = 0;
    fake_us = 1000000; disconnect_at = 0; pressed = stalled = 0;
}

static void message(u16 kind, u16 count)
{
    struct wtp_hdr h = {WTP_MAGIC, kind, count};
    memcpy(rbuf, &h, sizeof(h)); rlen = sizeof(h);
}

int main(void)
{
    struct wtp_ev ev = {0, WTP_EV_DOWN, 20, 30, 0};
    reset(); message(WTP_HELLO, 1);
    assert(client_parse() == -1 && input_count == 0);
    reset(); message(WTP_BATCH, 683);
    assert(client_parse() == -1 && input_count == 0);
    reset(); message(WTP_BATCH, 0);
    assert(client_parse() == 0 && sent_count == 8);

    assert(valid_batch(&ev, 1));
    ev.flags = 1; assert(!valid_batch(&ev, 1)); ev.flags = 0;
    ev.x = SCREEN_W; assert(!valid_batch(&ev, 1)); ev.x = -1;
    assert(!valid_batch(&ev, 1)); ev.x = 20;
    ev.type = 99; assert(!valid_batch(&ev, 1)); ev.type = WTP_EV_DOWN;
    ev.dt_us = MAX_BATCH_US + 1; assert(!valid_batch(&ev, 1));
    struct wtp_ev overflow[2] = {{MAX_BATCH_US, 6, 0, 0, 0}, {1, 6, 0, 0, 0}};
    assert(!valid_batch(overflow, 2));

    reset(); trace_count = TRACE_N; trace_head = 17;
    reply_trace();
    assert(sent_count == 20 + TRACE_N * sizeof(struct trace_rec));
    assert(((u32 *)sent)[2] == TRACE_N);

    reset(); disconnect_at = fake_us + 50000;
    struct wtp_ev gesture[2] = {{0, WTP_EV_DOWN, 20, 30, 0},
                               {2000000, WTP_EV_UP, 20, 30, 0}};
    assert(run_batch(gesture, 2, fake_us) == -2);
    assert(!pressed && fd_client == -1 && fake_us < 1100000);

    reset(); message(WTP_BATCH, 1);
    ev.dt_us = 0; memcpy(rbuf + rlen, &ev, sizeof(ev)); rlen += sizeof(ev);
    struct wtp_hdr abort_header = {WTP_MAGIC, WTP_ABORT, 0};
    memcpy(rbuf + rlen, &abort_header, sizeof(abort_header)); rlen += sizeof(abort_header);
    assert(client_parse() == 0 && !pressed && input_count == 0 && sent_count == 16);

    reset(); stalled = 1; pressed = 1; reply_hello();
    assert(fd_client == -1 && !pressed);
    puts("PASS production WTP parser: malformed frames, bounds, trace wrap, cancellation, stalled peer");
    return 0;
}
