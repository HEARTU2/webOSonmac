# Architecture

## One-line summary

QEMU **x86 TCG** boots the **original Palm/HP SDK emulator system image** with a
**patched SeaVGABIOS option ROM** that restores the 480x800 VBE mode the image
expects, a **low-latency WTP/1 touch transport**, and a **native macOS AppKit
frontend** that renders the guest through a built-in RFB client. The Python
`./webos` CLI remains the scriptable backend.

The programs in the diagram (`qemu-system-i386`, `qemu-img`, `debugfs`, `e2fsck` and
the Python that runs `./webos`) are carried inside a release of the app, in
`Contents/Resources/Tools`, built by `scripts/tools/build.sh` from pinned source
archives. The app uses them before any copy installed on the Mac. Run from a
checkout, `./webos` uses the tools installed on the Mac instead.

```
┌──────────────────────────── macOS 15 / Apple Silicon (arm64) ────────────────────────────┐
│                                                                                          │
│  ./webos  (python3, stdlib only)                                                         │
│    ├── configs/versions.json     image URLs, checksums, machine profile                   │
│    ├── QMP over unix socket      screendump, key/tap injection, power control            │
│    ├── qemu-img                  convert VMDK→qcow2, snapshots                           │
│    └── debugfs (e2fsprogs)       offline guest image inspection/surgery (no mount, no     │
│                                  root, no macOS kext)                                     │
│                                                                                          │
│  qemu-system-i386  -M pc  -cpu qemu32  -m 512  -smp 1                                     │
│    ├── IDE: qcow2 system disk (MBR + ext3, from the SDK VMDK)                             │
│    ├── IDE: original GRUB 1 boot ISO (kernel /boot/bzImage, root=/dev/hda1 vga=864)       │
│    ├── VGA: stdvga + patched SeaVGABIOS ROM  ─────────────► VBE 0x160 = 480x800x32        │
│    ├── NIC: e1000 + QEMU user networking (10.0.2.0/24, gw 10.0.2.2)                       │
│    ├── Audio: AC97 (guest has snd-intel8x0)                                               │
│    └── Input: PS/2 keyboard (works) + usb-tablet (guest sees it; Luna ignores it)          │
│                                                                                          │
└──────────────────────────────────────────────────────────────────────────────────────────┘
                                   │ TCG (no hardware virtualisation for x86 on arm64)
                                   ▼
┌────────────────────────────── guest: genuine webOS 2.2.4 ────────────────────────────────┐
│ Linux 2.6.26 (OpenEmbedded, qemux86)                                                     │
│   ├── ext3 root (800 MiB), /media/internal (FAT)                                          │
│   ├── upstart jobs in /etc/event.d                                                        │
│   ├── Luna service bus 2.x (ls-hubd private/public)                                       │
│   ├── LunaSysMgr (the Luna UI: cards, gestures, launcher, system UI)                      │
│   ├── WebKit (libWebKitLuna.so) + Mojo / Enyo 0.10 frameworks                             │
│   ├── novacomd --connect-ip 10.0.2.2   (authentic channel; does not attach yet, K-03)     │
│   ├── dropbear (ssh 22 → host 5522; banner stalls, K-02)                                  │
│   ├── hidd (input daemon) ── needs /dev/vboxadd for touch (K-01)                          │
│   └── dev overlay: tcpsvd root shell on tcp/2323 → private host socket                    │
└──────────────────────────────────────────────────────────────────────────────────────────┘
```

## Why x86 TCG and not hardware virtualisation

webOS system images for the SDK are **32-bit x86**. Apple Silicon cannot
virtualise x86 (no VMX/EPT for x86 guests; Rosetta translates user-space
processes, it does not emulate a PC). Therefore the only way to run the
*genuine* image is a full-system x86 emulator. QEMU's TCG is the mature,
scriptable, macOS-native choice; UTM wraps the same engine.

The alternative — ARM phone firmware — means emulating a Palm Pre's OMAP3430 or
a TouchPad's APQ8060 with no public QEMU machine model, plus modem and
touchscreen dependencies. It is strictly harder and cannot beat an official,
already-running OS image. It remains a *secondary* investigation.

## The 480x800 VBE problem (the key discovery so far)

The image boots its kernel with `vga=864` = `0x360` = **VBE mode 0x160**. That
mode exists only because VirtualBox's VGA BIOS exposes
`CustomVideoMode1=480x800x32` as its first custom mode.

QEMU's `stdvga` uses **SeaVGABIOS**, whose Bochs-VBE mode table has no 480x800
entry. Consequences without a fix:

1. the kernel cannot set the requested mode, so no `vesafb` (`/dev/fb0` absent);
2. `LunaSysMgr`'s platform detection
   (`/sys/class/graphics/fb0/virtual_size == "480,800"`) cannot match the Pre
   ("mantaray") profile;
3. the UI cannot draw at the authentic geometry.

Fix (`scripts/patch-vgabios.py`): edit one unused entry in the ROM's
`svga_modes[]` table (`0x18c`, 2560x1600x32) into
`{0x160, MM_DIRECT, 480, 800, 32}`, then **repair the option-ROM checksum**.
SeaBIOS silently refuses to run a PCI option ROM whose bytes do not sum to 0
mod 256 — the first patched ROM appeared to work but was being discarded, which
produced a confusing "guest says 480x800, host shows 640x480" split. With the
checksum fixed:

```
vesafb: framebuffer at 0xe0000000, mapped to 0xe0880000, using 3000k, total 16384k
vesafb: mode is 480x800x32, linelength=1920, pages=9
fb0: VESA VGA frame buffer device
```

The guest operating system is **not modified** by this. It is a host-side
firmware compatibility shim reproducing what VirtualBox provided.

## Image pipeline

```
OVA (tar)                       images/original/  (git-ignored, proprietary)
 ├── *.ovf                      machine description: reference only
 ├── *-disk001.vmdk  ──qemu-img convert──►  images/work/webos224-base.qcow2
 └── *-disk002.iso               boot ISO, used as-is at every launch
                                        │
                                        └── cp ──► images/work/webos224.qcow2
                                                    (mutable working disk)
```

`base` is never booted; it is the known-good conversion. `webos224.qcow2` is
the mutable disk and the target of snapshots. Disposable diagnostic images
(`make-diag-image.sh`, `make-probe-image.sh`) are copies of base with a probe
installed, used only for evidence gathering.

## Input model (what actually happens)

| Input | Path | Works? |
|---|---|---|
| PS/2 keyboard | i8042 → `event1` → `HidKeypad`/`HidInputDev` → LunaSysMgr | **Yes** (Home = card view, End = launcher, Left/Right = cards, Esc = back-ish, typing) |
| Host click/tap | native app / `./webos` → WTP (guest tcp/2324) → `webos-touchd` → uinput → `/dev/touchpanel` → vendor plugin → shim → Luna | **Yes**, 1:1 |
| Drag | same, with `ABS_X/Y` before each move SYN | **Yes** — cards follow the finger |
| Flick | WTP batch at 60-100 Hz; Luna's plugin velocity recognizer | **Yes** — carousel and card dismissal |
| usb-tablet / PS/2 mouse | `event2`/`event3` | Delivered to the guest but not used by Luna; kept for diagnostics |
| Touch via `/dev/vboxadd` | N/A | The device does not exist; the shim answers its one ioctl |

### Why `ABS_X/Y` before `SYN`

Linux suppresses a `SYN_REPORT` when `dev->sync` is already 1. A move that only
updates the position file and emits SYN is therefore dropped by uinput. The
daemon emits `ABS_X`/`ABS_Y` first, which the vendor plugin ignores but which
forces the SYN through. This was the root cause of the missing move stream.

### Device isolation

`HidInputDev` enumerates `/dev/input/event*`. The touch uinput node is renamed
to `/dev/touchpanel` before hidd starts, so `HidInputDev` keeps the real
keyboard and never opens the touchscreen. See `docs/GESTURES.md`.

### Native frontend

`app/` launches QEMU as an owned child with `-display none` and a VNC server on a
private Unix socket, renders frames through a minimal RFB 3.8 client, and sends WTP
touch. It never opens a second QEMU window and never kills unrelated processes.
See `docs/NATIVE_APP.md`.

## Guest access model

| Channel | Direction | Status |
|---|---|---|
| QMP (host→QEMU) | host | **Working**: screendump, send-key, power, snapshots (`savevm`/`loadvm`), quit |
| VNC/RFB | host→guest display | **Working**: private Unix socket; Raw/CopyRect/DesktopSize |
| WTP touch | host→guest, private socket → guest 2324 | **Working**: ordered, timed down/move/up batches |
| Dev shell | host→guest, private socket → guest 2323 | **Working** (dev overlay): root shell, app launch, IPK install |
| novacom (TCP) | guest dials `10.0.2.2:6969` → host novacomd | transport works at TCP level; handshake under investigation |
| SSH (dropbear) | host→guest `127.0.0.1:5522` | port accepts, banner stalls under TCG; investigation ongoing |
| Offline ext3 surgery | host→image file | **Working**: `scripts/guest_image.py` + e2fsprogs `debugfs` |
| Boot probe | guest→disk | **Working**: `scripts/make-probe-image.sh` |

The offline channel is the reliable one and is what makes debugging possible
without a working login: modify the image, boot, let the probe write evidence
and sync, then read the partition with `debugfs`.

## Design rules

1. **Never modify the guest to work around host deficiencies** unless there is
   no alternative; prefer host-side shims (the VGA ROM is the model example).
2. **Probes go into disposable copies** of base, never into the base.
3. **Every claim needs recorded evidence** (PNG, dmesg extract, strace tail).
4. **No proprietary images in git.** Acquisition is scripted and checksum-verified.
5. **Config lives in `configs/versions.json`**, not scattered through scripts, so
   adding 1.4.5 / 3.0.5 is data, not code.
6. **The native app owns only its own QEMU child.** It refuses to start if the
   profile pid is alive, stops via QMP, and never enumerates or kills other
   QEMU processes.
