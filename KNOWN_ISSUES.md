# Known issues

## K-01 (resolved) Touch input

**Was:** no pointer/touch reached Luna. `hidd`'s qemux86 touchpanel plugin
reads `/dev/vboxadd`; `vboxadd.ko` cannot load without a VirtualBox PCI device.

**Fix:** `guest/touchshim.c` answers the one vboxadd ioctl from a position file;
`guest/touchinject.c` creates the uinput device; the overlay points the plugin
at it. See `docs/GESTURES.md` for the full session-4 pipeline.

## K-02 SSH (dropbear) accepts TCP but sends no banner

Unchanged. Use the dev shell instead (`./webos shell 2.2.4`).

## K-03 novacom over TCP does not attach

Unchanged; host daemon listens, guest does not appear in `novacom -l`. The dev
shell plus the host HTTP channel cover practical needs; IPK installation no
longer depends on novacom.

## K-04 No serial console with the stock kernel

`CONFIG_SERIAL_8250_CONSOLE` is not set; do not add `console=` to rebuilt ISOs
(K-05).

## K-05 Diagnostic ISOs must not set `console=`

Linux uses only the consoles named on the command line; `console=ttyS0` removes
`tty0`, so the framebuffer stays black while the guest runs.

## K-06 Option ROMs are checksum-validated

SeaBIOS silently discards a PCI option ROM whose bytes do not sum to 0 mod 256.
`scripts/patch-vgabios.py` recomputes it.

## K-07 SDK emulator limitations inherited from the vendor

No accelerometer, Bluetooth, camera, real gesture area, multi-touch, video, or
Wi-Fi UI. HTTPS is unavailable in the guest. Audio is not blocked (K-10).

## K-08 ARM PDK applications cannot run

x86 guest; Mojo/Enyo JavaScript apps are the compatible target.

## K-09 ACPI power-off is ignored by the guest

Quitting QEMU is therefore a power cut for webOS. Measured on 2.2.4 on
2026-11-30: a file written just before the old stop (power button, two seconds,
quit) was gone after the next boot.

Stop, Restart, Reset, quitting the app and `./webos stop` now first send the
guest kernel Alt+SysRq+S (write everything out) and Alt+SysRq+U (disk read-only),
which takes a few seconds. No guest software changes. Limits: the guest sends no
acknowledgement, so completion is judged from its disk writes; apps are not told
to close, so unsaved work inside an app is still lost; closing the lid, a crash
or `kill` still cuts the power. The next boot may report orphaned inodes for
files that were open, which is normal.

## K-10 Host CoreAudio output is blocked by the installed QEMU build

`snd-intel8x0` binds to QEMU's AC'97, `aplay` exits 0, and QEMU's `wav` backend
captures real PCM. macOS reports working built-in speakers, and the native app
requests `-audiodev coreaudio`. However QEMU 11.1.3 fails voice initialization
with `Can not open 'ac97.pi' (no host audio driver)` in a two-second QEMU-only
smoke test, outside the app. Mixing-engine, fixed-settings, buffer-count and
buffer-length variants fail identically. Physical host output is therefore
**BLOCKED at the host backend**, not verified.

## K-11 (resolved) webOS 3.0.5 input overlay

The overlay builder is version-aware and now produces a working 3.0.5 TouchPad
image at 1024x768. Verified: taps, cards, and authentic upward-flick dismissal.

## K-12 The stock Calculator may register some taps twice

The historical double-fire was likely caused by the duplicate `HidInputDev`
pointer stream, which was removed in session 4. **Not re-tested** on the
Calculator since the fix; Mojo apps are exactly 1:1. Treat as "likely improved,
retest before closing".

## K-13 (resolved) Touch movement and card dismissal

**Root causes fixed in session 4:**

1. Linux's input core suppresses `SYN_REPORT` when `dev->sync` is already 1, so
   the daemon's move-only SYNs never reached hidd. Moves now emit `ABS_X`/`ABS_Y`
   before the SYN.
2. `HidInputDev` was also reading the virtual touchscreen, producing a second
   pointer stream and corrupting the card manager's axis lock.
3. The overlay killed and respawned hidd after Luna connected, leaving the
   keypad/touch event sockets refused. Setup now runs before hidd execs.

**Result:** 1:1 taps, continuous drags, both-direction carousel flicks,
launcher page flicks, and the authentic short upward flick dismissal on 2.2.4
and 3.0.5. The three vendor-plugin patches below remain (byte-verified,
reversible, rebuilt from the pristine base):

| Offset | Original | Patched | Effect |
|---|---|---|---|
| `0x1144` | `cmpw $0x1d,%ax` | `cmpw $0x110,%ax` | BTN_LEFT enters the touch path |
| `0x1168` | `movl 0x82a4(%ebx),%eax` | `movl 0x82a0(%ebx),%eax` | SYN samples read the touch state |
| `0x0ec1` | `cmpl $0x383,%eax` | `cmpl $0,%eax` | remove the 30 px move threshold |

No Luna threshold was changed. See `docs/GESTURES.md`.

## K-14 (resolved) Enyo (0.10) sample app rendered a blank window

Two independent causes were found on 2026-11-29:

1. `index.html` loaded Enyo and its dependency manifest but never instantiated
   or rendered the `App` kind.
2. webOS keeps a launched app process alive across IPK reinstall. The replacement
   files are not loaded until the running process is closed by its real
   `processId` and relaunched.

The corrected sample renders with core Enyo controls and increments a tap counter
using the Enyo 0.10 `onclick` event.

## K-15 (resolved) Dev-shell latency

Complete gestures now use the WTP/1 socket; the old shell+FIFO path
is only a fallback for `touch down/move/up`. Mean scheduler latency ≈0.7–0.9 ms.

## K-16 Vendor tooling gaps: no 1.4.5/1.0 appliance yet

Only 2.2.4 and 3.0.5 are published as OVAs by webOS Archive.

## K-17 Long press / card reorder remains partial

The implementation exists: LunaSysMgr 2.2.4 contains card reorder, card-group
stacking, launcher reorder, and seven tap-and-hold handlers. A genuine Qt timer
fires after the 500 ms hold, but Luna's card scene receives only graphics-mouse
events, not the completed gesture. This matches Qt 4.6's documented
`QTBUG-14224` target-fallback defect.

A disposable probe applying only that fallback made Launcher hold enter its
mini-page/reorder presentation, but the held icon did not sustain a move and card
hold remained unavailable. It was not promoted to production. No Luna gesture
threshold was changed. Card stacking and rearrangement remain unverified and are
documented as partial, not approximated.

## K-18 (resolved as diagnosis) Native app CoreAudio path is blocked

The app correctly launches QEMU with `-audiodev coreaudio`. The failure is below
the app: the installed QEMU backend cannot initialize AC'97 voices (K-10).
Physical speaker, notification, music, resume and sleep/wake listening tests
remain **NOT TESTED** until the backend is fixed or replaced.

## K-19 Gesture-area Back is emulated

The SDK x86 image has no gesture-area device (K-07). The native app's gesture
bar sends `Home` (tap) and `Esc` (swipe right); per-app back behavior varies.
Delivering a true `KEY_BACK` would need a second guest input device or a
different key path.

## K-20 Snapshot restore may print an audio warning

`loadvm` can emit `audio: Can not open 'ac97.pi' (no host audio driver)` when
the host backend was unavailable. The VM state itself restores correctly
(pixel-identical in the 3.0.5 test).

## K-21 The native app is an MVP, not a notarized product

It is ad-hoc signed; `scripts/install-app.sh` and a local unsigned
`scripts/make-dmg.sh` exist, but there is no notarization or uninstaller for
device data, and the first-run setup assistant has not been tested on a fresh
user account. macOS blocks a downloaded copy the first time; see
[opening the app](docs/OPENING.md). Do not redistribute proprietary images or
patched vendor binaries.

## K-25 CLI touch commands take ownership from a running app

The guest daemon supports one pointer client and replaces the previous owner on
a new connection (K-24). Running `./webos tap/swipe/flick/touch-info` while the
native app owns touch closes the app's client. The app reconnects after its own
Restore/Reset but not after an external CLI takeover. Do not mix CLI touch
commands with a live AppKit session; use the app's display for GUI testing.

## K-26 (not reproduced) Native 1.4.5 host click did not reach the guest

An early retest saw a click in the app window ignored on 1.4.5. On 2026-11-29 the
same click opened the Launcher. Reopen if it recurs.

## K-22 Quick resume is tied to one qcow2 and still needs edge-case tests

The `quickresume` snapshot lives in the dev overlay. Rebuilding the overlay
discards it; use Quick Save again. Resume after host sleep, clock jumps, stale
input state and network reconnection have not been tested. Always label it as a
restored snapshot, never as a faster cold boot.

## K-24 (resolved) Quick resume could restore a stale WTP client

A QEMU snapshot could preserve `fd_client` while its host connection did not
survive QEMU termination. The daemon polled for new clients only when no
descriptor existed, so display resume succeeded but every new WTP handshake
timed out. The listener is now polled regardless of the restored descriptor;
a new client releases/replaces the old owner. The 30 s idle timer is refreshed
only on actual activity rather than on every loop iteration.

Verified on 2026-11-29 by saving with a client deliberately connected,
terminating QEMU, restoring, obtaining a new handshake in 0.366 s, and
launching Maps.

## K-23 The live gesture capture has one timing WARN

`tests/gestures.sh` starts the first carousel flick on the peeking card while
the card view is still settling; that capture can be a no-op. The reverse flick
and the manual captures show both directions working. Add a longer settle or
start the gesture inside the active card when recalibrating for 3.0.5.

## K-27 Reset Guest keeps the "ready" status while the guest reboots

The guest saves its data, resets and returns to the home screen about a minute
later, but the app does not show the boot as progress. Restart does.

## K-28 Touch reconnects a few times during a boot

The app's heartbeat reports a lost touch connection once or twice while webOS is
still starting, and again after Reset Guest. It reconnects by itself.

## K-29 Developer console output includes shell prompts

The guest shell is interactive, so command output carries prompt characters such
as `/ # >`.

## K-30 The Enyo sample does not run on webOS 1.4.5

1.4.5 has no Enyo framework, so `hello-enyo` installs there but only shows its
loading card. `hello-webos` (Mojo) runs on all three versions. The samples' text
mentions 2.2.4 on every version. On 3.0.5 the Enyo sample opens in the TouchPad's
phone-sized compatibility card.

## K-31 Network blocking is not verified from inside a 1.4.5 guest

The live test asks the guest to download from the host and expects failure. The
`wget` in 1.4.5 rejects one of the options used, so the command fails whether or
not the network is blocked. The 0.1.0 release first reported this check as passed
for all three versions. The network setting is the same for every version, but do
not rely on it for 1.4.5 until a working check confirms it.
