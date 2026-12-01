# Native macOS frontend

`app/` contains a lightweight AppKit application that turns the emulator into an
everyday macOS app. It is a **frontend for genuine webOS**, not a recreation:
the guest is the same QEMU system image, Luna and applications.

## Build and run

```sh
./scripts/build-app.sh
open "app/build/WebOS Emulator.app"
```

Install for the current user (optional):

```sh
./scripts/install-app.sh              # ~/Applications/Classic webOS.app
./scripts/install-app.sh --uninstall
./scripts/make-dmg.sh                 # local DMG, unsigned
```

The app is built with the command-line Swift toolchain (`swiftc`), so Xcode is
not required. It is ad-hoc signed for local use. Self-tests are a separate
program built from the same device code:

```sh
./scripts/build-app.sh && ./scripts/build-selftest.sh
app/build/selftest/webos-selftest --self-test 2.2.4 --screenshot /tmp/webos.png
app/build/selftest/webos-selftest --self-test 2.2.4 --resume quickresume --screenshot /tmp/resume.png
```

`--self-test` starts QEMU, records the display, waits for Luna, taps the
launcher icon, captures a screenshot, and exits with a status code. It does not
open a window. `--resume NAME` starts from a QEMU internal snapshot and reports
"resumed from snapshot", never "cold boot".

## Source layout

| Folder | Holds | May depend on |
|---|---|---|
| `app/Sources/Core` | machine session and snapshots, device store, sockets, private IPC, control and display protocols, key names | system frameworks only |
| `app/Sources/WebOS` | webOS profiles, image setup and device layout, launch command, touch, developer shell | Core |
| `app/Sources/App` | windows, menus, setup assistant | Core, WebOS |
| `tests/SelfTest` | live and device-library self-tests | Core, WebOS |

`scripts/build-app.sh` compiles the app folders as one module and produces the
bundle. `swift build` compiles the same folders as separate modules, so a
dependency in the wrong direction fails to build.

`tests/behaviour/run.sh` compares everything the app does against a stand-in
machine with a recording; run it before and after restructuring.

## What it does

| Feature | Implementation |
|---|---|
| Device selection | `configs/versions.json` profiles (1.4.5 / 2.2.4 / 3.0.5) |
| Start / stop / restart / reset | direct QEMU child process; QMP `system_powerdown`, `quit`, `system_reset` |
| Integrated display | built-in RFB 3.8 client over a private Unix socket; raw + CopyRect + DesktopSize encodings |
| Mouse and trackpad | WTP/1 touch socket; absolute coordinates, drags, taps |
| Retina / resize / fullscreen | native AppKit view, aspect-fit or integer physical-pixel scaling, autosaved window geometry, `toggleFullScreen` |
| Keyboard | QMP `send-key` with a qcode map (letters, digits, punctuation, arrows, function keys) |
| Screenshot | current framebuffer → PNG (ImageIO) |
| IPK drag-and-drop | one-file server on a private socket + guest `wget`/`ipkg` + Luna rescan; works with the guest network blocked |
| Snapshots | QMP/HMP `savevm` / `loadvm`, plus `info snapshots` |
| Quick resume | **Quick Save** stores `quickresume`; **Quick Resume** relaunches with `-loadvm` (0.4–3.5 s vs ~50 s cold) |
| Device frame | optional generic bezel; bezel-free is the default |
| Install / DMG | `scripts/install-app.sh` (per-user, idempotent) and `scripts/make-dmg.sh` (unsigned local) |
| Developer console | commands over the guest developer shell |
| Configurable network access | Host forwards and offline-mode `restrict=on`; forwarded TCP ports are loopback-only; apply after restart |
| Developer access | Root shell disabled by default; explicitly opt-in; console/IPK install unavailable without it |
| Preferences | Native Preferences sheet for developer access, legacy forwards and display scaling |
| Touch overlay | built from the base image when missing; an existing one is never replaced |
| Gesture area (phone) | tap = Home/cards, swipe right = back (Esc) |

The app supervises **only its own QEMU child process**. It never enumerates or
kills other QEMU processes; it refuses to start if the profile's pid is alive,
and stop has the guest save its data (see K-09 in `KNOWN_ISSUES.md`) before
telling QEMU to quit.

## Architecture

```
MainWindowController (AppKit)
  ├─ DisplayView            framebuffer + input mapping + drag-and-drop
  ├─ GestureAreaView        phone-style gesture bar
  ├─ Emulator               process, QMP, lifecycle, snapshots, IPK
  │    ├─ QMPClient         unix socket, JSON
  │    ├─ RFBClient         unix socket, RFB 3.8, CGImage frames
  │    └─ TouchClient       unix socket → guest 2324, WTP/1 batches
  └─ GuestShell             unix socket → guest 2323, one-shot commands
```

### Display

QEMU is launched with `-display none` and a VNC Unix socket. The VNC server starts
before the guest, so the app shows "booting…" until touch is connected and
the display stays mostly painted. Frames are copied into a
BGRA buffer and rendered as a `CGImage`; input coordinates are mapped through
the same aspect-fit rectangle. There is no separate generic QEMU window.

### Why not embed the Cocoa display?

Embedding QEMU's Cocoa window would tie the guest to a second process's window
and reintroduce the Cocoa/fork problems seen in the Windows Phone project. The
headless + RFB path keeps QEMU a plain child process and gives the app full
control of rendering, scaling and input. It also makes the same backend usable
from `webos-selftest --self-test`.

### Launch arguments

The app builds QEMU arguments from `configs/versions.json`: machine, CPU,
memory, VBE ROM, boot ISO, disk, AC'97, e1000, user networking, QMP, pidfile.
When the touch overlay is enabled it boots `webos<tag>-devshell.qcow2` and
forwards guest port 2324 (WTP) to a private Unix socket. The root shell, guest
port 2323, is forwarded to another only when developer access is explicitly
enabled.

## Current limitations

* Host audio: the app requests CoreAudio, but QEMU 11.1.3 fails to initialize
  AC'97 voices with “no host audio driver” outside the app as well (K-10).
* QEMU, Python and e2fsprogs are external tools that you install; the app does
  not bundle them.
* Long press/reorder is not exposed by the 2.2.4 build (K-17).
* The gesture area's back sends `Esc`; the SDK guest has no real gesture-area
  device, so per-app back semantics vary (K-19).
* Snapshot restore may print "no host audio driver" when the host audio backend
  was unavailable at save/restore; the VM state itself restores correctly.
* Quick resume is tied to the exact qcow2 that holds the snapshot. Rebuilding
  the dev overlay discards it; use Quick Save again.
* The app is not notarized (see [opening the app](OPENING.md)), and its
  first-run download and setup have not been tested on a fresh user account.
