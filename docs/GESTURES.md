# Gesture and input architecture

This document records how host input reaches genuine Luna, why the original
shell+FIFO path could not deliver flicks, and the exact fixes that made card
dismissal and carousel navigation reliable.

## Pipeline

```
macOS mouse/trackpad
  └─ native app / ./webos flick
       └─ WTP/1 over a private Unix socket (QEMU hostfwd to guest tcp/2324)
            └─ webos-touchd (guest, guest/touchinject.c)
                 ├─ /tmp/webos-touch.pos   fixed-width VirtualBox coords
                 └─ uinput device: ABS_X/Y + BTN_LEFT + SYN
                      └─ /dev/touchpanel  (moved out of /dev/input)
                           └─ libhidtouchpanel.so (vendor, 3 patches)
                                └─ /dev/vboxadd ioctl 0xC0005603
                                     └─ libwebos_touchshim.so (LD_PRELOAD)
                                          └─ Palm touch events → hidd
                                               └─ LunaSysMgr QWSHiddTpHandler
                                                    └─ QTouchEvent / gestures
```

The old path (`./webos tap` → developer shell → FIFO → daemon) remains as a
fallback for `touch down/move/up`, but every complete gesture uses the socket.

## WTP/1

Little-endian, 8-byte header (`"WTC1"`, u16 kind, u16 count), then `count`
12-byte events:

| Field | Meaning |
|---|---|
| `u32 dt_us` | delay before this event, relative to the previous event |
| `u16 type` | 1 down, 2 move, 3 up, 4 syn, 5 cancel, 6 bench |
| `s16 x, y` | screen pixels |
| `u16 flags` | reserved |

Replies are `"WTR1"`, s32 status, plus payload for hello/trace. The daemon
replays each batch against `CLOCK_MONOTONIC`, so host scheduling jitter does not
accumulate. It releases the touch on `cancel`, disconnect, a new connection,
or 30 s of silence while pressed. The listener is polled even when a client
descriptor exists, so a new connection can replace stale state restored from a
QEMU snapshot (K-24).

## Why moves were invisible

Linux's input core (`drivers/input/input.c`, 2.6.26):

```c
case SYN_REPORT:
    if (!dev->sync) { dev->sync = 1; disposition = INPUT_PASS_TO_HANDLERS; }
...
if (type != EV_SYN) dev->sync = 0;
```

A move that writes only the position file and emits `SYN_REPORT` has no
preceding event, so `dev->sync` is already 1 and the SYN is **suppressed**.
hidd therefore saw the press and the release but none of the moves; Luna
classified the whole gesture as a tap. Emitting `ABS_X`/`ABS_Y` (which the
vendor plugin ignores, but which clears `dev->sync`) before each SYN fixes it.
The shim's ioctl trace confirms the move samples now reach the plugin.

## Duplicate input path

`HidInputDev` enumerates every `/dev/input/event*` node. It was also opening the
virtual touchscreen and generating a second pointer stream, which corrupted
`CardWindowManager`'s axis lock (`m_movement`) and made vertical flicks look
horizontal. The overlay now:

* keeps `HidInputDev` for the real PS/2 keyboard (`keypad0` → `event1`);
* creates the touch uinput device and **renames its node to `/dev/touchpanel`**,
  outside `/dev/input`, before hidd starts;
* patches the vendor plugin's path string to `/dev/touchpanel`.

## hidd / Luna socket lifetime

The old overlay started the touch job on `started LunaSysMgr` and then ran
`killall hidd`. Luna does not reconnect to the respawned hidd's event sockets;
the result was `HiddEventIpc: _SendEvent: Connection refused` and a dead
keyboard. The device setup now runs inside `/etc/event.d/hidd` **before**
`exec /usr/bin/hidd`, so hidd never restarts after Luna connects.

## Luna's recognizer (what the binary actually does)

LunaSysMgr 2.2.4 contains `QWSHiddTpHandlerPrivate::parseHiddData` /
`updateTouchEvents`. The vendor plugin computes the flick velocity itself
(`Velocity()` in `libhidtouchpanel.so` divides pixel deltas by seconds from
`HidCalcTimeDiff`) and emits Palm gesture records; `updateTouchEvents` copies
them into `FlickGesture` fields (`+0x8` x velocity, `+0xc` y velocity) and sends
a `QGestureEvent`.

`CardWindowManager::handleFlickGestureMinimized` uses:

| Constant | Value | Meaning |
|---|---|---|
| `kFlickToCloseWindowDistanceThreshold` | −50 px | must move up at least 50 px |
| `kFlickToCloseWindowMinimumVelocity` | −500 px/s | upward velocity |
| `kFlickToCloseWindowVelocityThreshold` | −1100 | combined 55000/distance test |
| axis lock | `abs(dx) > 0.866 * abs(dy)` | horizontal vs vertical |

The plugin's `CheckFlickGesture` only runs when the last two coordinate samples
are **< 0.05 s apart** (`0x48f0` double = 0.05), then requires
`vx² + vy²` above its configured threshold. A 4-sample, 60–100 ms flick at
60–100 Hz satisfies both gates; a slow drag does not, which is why the drag path
(`handleMouseReleaseMinimized`) and the flick path are distinct.

The 3.0 source `FlickGestureRecognizer` (not the 2.2.4 path) keeps 3 samples,
uses processing time, and requires >500 px/s; that code explains the same
semantics.

No Luna gesture threshold was modified. The only vendor instruction patches
remain the three already documented in `KNOWN_ISSUES.md` K-13
(`BTN_LEFT` routing and the 30 px move threshold); they are byte-verified in
`scripts/make-devshell-image.sh` and rebuilt from the pristine base each time.

## Verified gestures

| Gesture | 2.2.4 | 3.0.5 |
|---|---|---|
| Tap (1:1) | PASS | PASS |
| Continuous drag | PASS | PASS |
| Horizontal carousel flick | PASS | PASS (card fallback) |
| Upward card dismissal (short flick) | PASS | PASS |
| Launcher page flick | PASS | PASS |
| Long press / reorder | PARTIAL (no visible mode) | untested |
| Momentum scroll | PARTIAL (carousel animation) | untested |

See private test records for artifacts.


## Independent long-press assessment (2026-11-29)

The earlier Qt traces show a hold timer and missing delivery to Luna card handlers, while a disposable fallback probe reportedly entered Launcher reorder but did not fix card stacking. That is evidence of a routing problem in one path, not proof that QTBUG-14224 is the sole cause of every unsupported gesture. The Qt issue page was unavailable during this review. [Upstream Qt 4.8 gesture-manager source](https://github.com/qt/qt/blob/4.8/src/gui/kernel/qgesturemanager.cpp) confirms that gesture routing depends on target widgets, acceptance and hot spots; source comparison alone cannot establish equivalence to the vendor Qt build.

The historical original VirtualBox SDK behavior has not been independently reproduced on this ARM host. No compatible reference environment was installed or substituted. There is no evidence to call stacking inherently unsupported by the original SDK, nor to call it fixed here. Card stacking, long-press card rearrangement and universal Launcher reorder remain beta limitations. Keep the original Luna thresholds and vendor behavior; do not promote the experimental Qt patch without repeatable reference-versus-emulator evidence. This investigation is time-boxed in favor of data safety, native input and standalone setup.
