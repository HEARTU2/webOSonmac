# Compatibility

## Host

A release of the app carries its own QEMU, Python and e2fsprogs tools, so nothing
has to be installed to run it. The tools rows below are what building from a
checkout, or running `./webos` from one, uses. Observed values are from the one Mac
the project was tested on.

| Item | Requirement | Observed on this machine |
|---|---|---|
| CPU | Apple Silicon (arm64) | `Mac14,7` — Apple M2, 8 cores |
| macOS | 13+ (tested 15.8.3) | macOS 15.8.3 (24H241), Darwin 24.6.0 |
| RAM | 8 GB+ | 24 GB unified |
| QEMU | 11.1 (11.1.3 tested); the app carries its own build of 11.1.3 | Homebrew `qemu-system-i386` 11.1.3 for a checkout |
| Python | 3.12+ (standard library only); the app carries 3.12 | 3.12/3.15 available |
| e2fsprogs | any recent; the app carries 1.47.4 (`debugfs`, `e2fsck`) | Homebrew 1.47.4 (`debugfs`, keg-only) for a checkout |
| xorriso | optional (diagnostic ISOs) | Homebrew |
| libusb-compat | only to build novacomd | Homebrew |

Intel Macs are not supported: the app is built for Apple Silicon only. It is built
for macOS 13 or later but has been run on macOS 15 only (K-34).

## Guest versions

| Version | Device class | Image | Screen | Status |
|---|---|---|---|---|
| webOS 2.2.4 | HP Pre 3 | community-archived SDK OVA (downloaded after consent, or imported) | 480x800 | **Runs** — launcher, apps, cards, 1:1 taps, drags, flicks, authentic dismissal, IPK install |
| webOS 3.0.5.676 | HP TouchPad | community-archived SDK OVA (downloaded after consent, or imported) | 1024x768 | **Runs** — launcher, touch, card view and authentic upward-flick dismissal |
| webOS 1.4.5.465 | Palm Pre | SDK VMDK ZIP from a public share (downloaded after consent, or imported) | 320x480 | **Runs** — original Launcher, touch, Web app, cards/dismissal, IPK, quick resume; see `docs/WEBOS_145.md` |
| webOS 1.3.5 / 1.4.0 / 1.4.1 | Palm Pre | archived shares reported | 320x480 expected | Research only; not implemented |
| webOS 2.1.0 | Palm Pre 2 class | archived share reported | expected phone class | Research only; not implemented |
| webOS 1.0 | Palm Pre | not located | 320x480 | Not started |

## Emulated hardware (2.2.4 profile)

| Component | VirtualBox original | QEMU replacement | Result |
|---|---|---|---|
| Chipset | PIIX4 | `pc` (i440FX + PIIX3) | Works |
| CPU | VirtualBox virtual CPU | `qemu32` | Works |
| RAM | 512 MB | 512 MB | Works |
| Disk | IDE PIIX4, VMDK | IDE, qcow2 | Works |
| Boot | DVD-first GRUB ISO | same ISO, `-boot order=dc` | Works |
| Video | VBoxVGA + CustomVideoMode1 480x800x32 | stdvga + patched SeaVGABIOS (VBE 0x160) | Works (`vesafb 480x800x32`) |
| Network | PCnet32 + NAT | e1000 + QEMU user net | Works (DHCP 10.0.2.15) |
| Audio | ensoniq1371 | AC97 (snd-intel8x0) | Guest playback PASS; host CoreAudio was BLOCKED with Homebrew's QEMU 11.1.3 build and is unverified with the bundled build (K-10, K-34) |
| USB | disabled in OVF | usb-tablet added for absolute pointer | Present; Luna ignores it |
| Guest time sync | `vboxadd-timesync` | absent device; guest falls back | Harmless |
| Touch input | `/dev/vboxadd` ioctls | LD_PRELOAD ioctl shim + WTP/uinput daemon | **Works** — taps, drags, flicks, dismissal (K-13) |
| Native frontend | VirtualBox GUI | AppKit + built-in RFB | **Works** (MVP) |

## Emulation architecture comparison

| Approach | Fidelity | Effort | Verdict |
|---|---|---|---|
| A. SDK x86 images under QEMU | Genuine OS, exact userland | Low once running | **Chosen** |
| B. UTM GUI wrapper | Same engine as A | Extra UI layer | Useful later; not required |
| C. Browser (v86/WASM) | Same image possible in principle | High; no native performance, no novacom | Not pursued now |
| D. ARM phone firmware | Perfect hardware fidelity | Very high; no machine model, modem/touchscreen undocumented | Deferred |

## Application compatibility

| Class | Status | Evidence / notes |
|---|---|---|
| Built-in Mojo apps | PASS | Calculator, Clock, Phone, Email, Web and others launch and accept host taps |
| IPK Mojo sample | PASS | Installs, launches, five host taps produce “Taps: 5” |
| Enyo 0.10 sample | PASS | Corrected bootstrap renders; two host taps produce “Taps: 2” (K-14 resolved) |
| Other Enyo 0.10 apps | PARTIAL | Framework works, but each app still needs its own package/bootstrap verification |
| ARM PDK/native apps | BLOCKED | x86 SDK guest cannot execute ARM binaries |
| HP online services | BLOCKED | Dead services; HTTPS is unavailable in this SDK image |

The Enyo result is application-level evidence, not a blanket compatibility claim.
When replacing an installed app, close its existing `processId` before relaunch;
otherwise the old WebView remains visible (K-14).
