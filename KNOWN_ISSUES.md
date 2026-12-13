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
Wi-Fi UI. HTTPS is unavailable in the guest. Guest audio is not a vendor limitation (see K-10).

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

## K-10 Host CoreAudio output was blocked with Homebrew's QEMU build

`snd-intel8x0` binds to QEMU's AC'97, `aplay` exits 0, and QEMU's `wav` backend
captures real PCM. macOS reports working built-in speakers, and the native app
requests `-audiodev coreaudio`. However Homebrew's QEMU 11.1.3 build fails voice initialization
with `Can not open 'ac97.pi' (no host audio driver)` in a two-second QEMU-only
smoke test, outside the app. Mixing-engine, fixed-settings, buffer-count and
buffer-length variants fail identically. Physical host output is therefore
**BLOCKED at the host backend**, not verified.

The QEMU that the app carries is also 11.1.3, built with Core Audio. In a run on
the bundled tools it logged only `Can not open 'ac97.pi'/'ac97.mc' (no host audio
driver)`: that driver has no recording, so those two voices cannot open. No error
was seen for playback, but sound was never listened to, so it stays unverified
(see K-34).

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

## K-18 (resolved as diagnosis) Native app CoreAudio path was blocked with Homebrew's QEMU

The app correctly launches QEMU with `-audiodev coreaudio`. The failure is below
the app: Homebrew's QEMU build could not initialize AC'97 voices (K-10). With the
QEMU the app carries, host audio is unverified (K-10, K-34).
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

## K-32 A third-party download link can disappear

The three webOS images are fetched from third-party hosts (`github.com` for 2.2.4
and 3.0.5, `app.box.com` for 1.4.5), not from a service this project controls. A
host can remove a file, change its link, ask for a sign-in or slow the transfer
down at any time. When that happens the download says what went wrong and nothing
is installed. What had been received is kept, so **Retry** carries on from there
once the link works. **Import SDK Archive…** always works with a file you already
have, and a file you imported or downloaded earlier is reused without a new
download. The expected size and SHA-256 of each file are in
`configs/versions.json`.

A server that sends data very slowly but steadily can hold a download open for a
long time: each read has a time limit, the download as a whole has none. **Cancel**
stops it at any time, and what was received is kept for **Retry**.

## K-33 Downloads from the real hosts

The downloader (resume, retries, size and HTTPS rules, SHA-256) was tested against
a server on this Mac for the automated suites. On 2026-12-11 the project owner
approved one real download of each image, made with the downloader program itself
on the development Mac (macOS 15.8.3) and a normal home network:

* `github.com` answered the 2.2.4 and 3.0.5 links with a redirect (302) to
  `release-assets.githubusercontent.com`; `app.box.com` answered the 1.4.5 link
  with a redirect (302) to `public.boxcloud.com`.
* All three used HTTPS with certificates the system accepted, and answered a
  request for a byte range with 206 (partial content), so resuming should work.
* Each file arrived at its expected size (164,460,248, 228,619,776 and 230,302,720
  bytes) and every SHA-256 matched the one in `configs/versions.json`.

What this does not cover: the **Download Images…** button in the app window was not
completed on a working network. In the clean macOS 15 virtual machine used for the
first-open test, that machine's own internet access did not work (name lookups
failed), so the button ended with its message "The download did not finish" and
the choices Retry, Import SDK Archive… and Close, which is the intended behaviour.
The same archive, put in that machine through Safari, was imported with **Import
SDK Archive…** and a 2.2.4 device was created and started. The hosts can change
or remove these files at any time (K-32).

## K-34 Only Apple Silicon and macOS 15 have been tried; sound is unverified

The app and its tools are built for Apple Silicon (arm64) only: there is no Intel
build. They are built for macOS 13 or later, but no run has been made on macOS 13
or 14, and the tested system is macOS 15 on one Mac. Sound has not been listened
to (see K-10), whatever the build's audio driver reports.

## K-35 The developer shell stays on if the restart after a package drop fails

Dropping a package while the developer shell is off asks **Turn On and Restart**.
On confirming, the app switches the developer shell on, saves that choice and
restarts the device to install the package. If the device then fails to start, the
package is not installed, but the shell setting stays on and is remembered, and the
Advanced section that shows it may be closed. The shell is a root shell inside the
guest with no password, reachable by programs running as your user (see
`SECURITY.md`). Open **Advanced** and clear **Developer root shell** to turn it off
again.

A second package dropped while the device is restarting to turn the developer
shell on gets **Start the emulator first.** and is not installed: the device is
not running at that moment. Drop it again once the device is running.

## K-36 A device started from the command line in a Cocoa window can boot very slowly

`./webos launch` without `--headless` opens QEMU's own Cocoa window. In tests, a
device whose window was not on the screen sometimes booted very slowly. The cause
is not known (App Nap was suspected, not proven). The app starts QEMU without a
window and was not seen to be affected; use `./webos launch --headless` or the app
for unattended runs.

## K-37 A device breaks if its data folder moves

Each device's disks refer to their templates by absolute path, and the device folder
holds links to them. If the account's folder is renamed or the data is moved to
another user name or volume, those paths no longer lead anywhere and the devices do
not start. The data is still in `~/Library/Application Support`; there is no
documented recovery yet, and no check at start that says what went wrong in plain
words. Do not rename or move that folder.

## K-38 Delete Downloaded Files… leaves some large files

It removes the archives and `.partial` files the app downloaded or imported. It
leaves an archive that failed its checksum and was set aside as `….rejected-<id>`,
and the extracted copies under `images/work/`. They can be several hundred megabytes
each; delete them in Finder if you need the space. A test pins that the command
touches nothing else in the folder.

## K-39 Removed and reset devices are kept, and their size is not shown

Removing or resetting a device moves its folder aside instead of deleting it, so a
mistake can be undone. Those folders are not listed anywhere in the app and are
never emptied, so they add up (a booted device is a few gigabytes). They are in the
`Removed Devices` folder of the app's data folder; delete them in Finder when you are sure.

## K-40 Downloads trust the system certificate file, not the Keychain, and ignore proxy settings

The bundled Python checks HTTPS certificates against `/private/etc/ssl/cert.pem`. A
root certificate added only to the Keychain (for example by a company that inspects
TLS traffic) is not trusted, and a root you distrusted in the Keychain still is.
Programs the app starts also do not receive `http_proxy`, `https_proxy` or similar
settings. On such a network the download fails with a message; use **Import SDK
Archive…** with the file downloaded another way.

## K-41 SHA256SUMS.txt does not protect against a replaced release

`SHA256SUMS.txt` is on the same release page as the files it lists, so it catches a
damaged or mistyped download, not a release page that someone else controls.
Release files are not signed, and the app is not notarized.

## K-42 `webos doctor` does not run from the app's own copy

The `webos` program inside the app (in `Contents/Resources/Runtime`) is the one the
app starts devices with. Its `doctor` command calls `tests/doctor.sh`, which is a
development check and is not part of the app, so it stops with a Python traceback
(`FileNotFoundError`). Nothing in the app uses `doctor`. Run it from a checkout of
the source instead.

## K-43 Preferences says the port forward includes the Luna bus (0.2.0)

In 0.2.0 the **Preferences** checkbox is titled "Forward SSH, Luna bus and legacy
service ports", but it forwards only SSH (127.0.0.1:5522). The Luna bus, debugger,
inspector and HTTP ports are forwarded only by **Developer ports (Luna, debugger,
HTTP)** in the **Advanced** section, which is off by default. The wording is
corrected in the source after 0.2.0; the published app keeps the old title.
