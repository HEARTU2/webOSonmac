# webOS on macOS 0.1.0 — experimental release notes

**Status: experimental, first public release.** This is a preservation frontend,
not a finished or supported product. It was tested by one person on one Apple
Silicon Mac. **Use it at your own risk:** expect defects, crashes and possible
data loss, and do not keep anything you care about only inside a guest. webOS is
long out of support, so do not enter personal accounts or passwords in it. The
software is provided as is, without warranty of any kind (see `LICENSE`).

**Updated 2026-11-30:** the disk image was reissued to add `Read Me First.txt`.
The app inside and the source archive are unchanged. `SHA256SUMS.txt` has the new
disk image checksum. See the
[changelog](https://github.com/HEARTU2/webOSonmac/blob/main/CHANGELOG.md).

## What it does

Runs the original Palm/HP webOS SDK emulator images under QEMU x86 TCG on Apple
Silicon, with a native AppKit window, a scriptable command-line backend, touch
input, keyboard input, snapshots and IPK installation.

| webOS | Screen | Image source |
|---|---|---|
| 1.4.5.465 | 320×480 | Manual import only |
| 2.2.4 | 480×800 | Community archive download or manual import |
| 3.0.5.676 | 1024×768 | Community archive download or manual import |

No webOS system images, boot media or vendor binaries are included in this
release or in the disk image.

## Highlights

* Genuine webOS boots on all three profiles, including the original Pre
  Launcher, the Pre 3-class Launcher and the TouchPad Launcher.
* Continuous WTP/1 touch transport: taps, drags, horizontal carousel flicks and
  the authentic short upward flick that dismisses a card.
* Native AppKit frontend with integrated RFB display, Retina aspect-fit and
  integer scaling, optional device frame, screenshots, named snapshots, quick
  resume and IPK drag-and-drop.
* Quick resume restores a QEMU live snapshot; it is labelled as a restored
  snapshot, not a faster cold boot.
* The guest network, developer shell and legacy host forwards are off by
  default. Touch works while the guest is offline.
* Safe archive handling: checksum verification before extraction, bounded
  extraction, staging and atomic replacement, and preservation of existing
  devices.

## Installation

1. Open `webosonmac-v0.1.0-arm64.dmg`.
2. Copy **Classic webOS** to Applications.
3. The app is ad-hoc signed and **not notarized**, so macOS blocks it the first
   time. If you trust the source, follow
   [Opening the app the first time](https://github.com/HEARTU2/webOSonmac#opening-the-app-the-first-time),
   also in `Read Me First.txt` on the disk image.
4. On first launch, choose **New Device…**. Import an SDK archive you are
   entitled to use, or use the listed community archive for 2.2.4/3.0.5.
5. The 1.4.5 profile is import-only and also needs the 2.2.4 boot image.

The disk image includes the complete corresponding source in `Source/` and a
`Source.txt` pointer. The same source is published in the project repository.

## Requirements

* Apple Silicon Mac, macOS 13 or later (tested on macOS 15.8.3, Apple M2).
* Xcode Command Line Tools to build from source.
* QEMU 11.1, Python 3.12 or later, e2fsprogs 1.47 and LLVM `lld` for the guest
  helper build.

## Known limitations

* Long press, card reorder and manual card stacks are partial because of a
  Qt 4.6 gesture-target issue. They are not approximated.
* Host audio is blocked by the installed QEMU CoreAudio backend.
* One host and one tester only. A second Mac, macOS 13/14, the first-run
  download, package drag-and-drop, the device-library buttons, sleep/wake,
  VoiceOver and long sessions were not retested for this release.
* The app is ad-hoc signed. There is no Developer ID signature and no
  notarization.
* The guest is an obsolete, unpatched operating system. Do not enter personal
  credentials or expose its services beyond loopback.

## Licensing

Project source code, build scripts, tests, configuration and documentation are
GPL-3.0-only. The icon is supplied by the project owner and included with
permission; it is not offered under the GPL. Vendor webOS material is not
licensed or redistributed by this project. See `LICENSE` and
`THIRD_PARTY_NOTICES.md`.

## Verification

Checked on 2026-11-30 on the code in this release, on one Apple M2 with macOS
15.8.3, QEMU 11.1.3 and e2fsprogs 1.47:

* Static acceptance checks (16 passed, 2 skipped because they need vendor files),
  native protocol, geometry and interface checks, 35 library and launch checks,
  the behaviour recording, and application bundle audits.
* Live runs on 1.4.5, 2.2.4 and 3.0.5 with disposable devices, 34 checks each:
  cold boot, tap, package installation with the guest network blocked, data
  surviving stop and reset, restart, quick save and resume, and a named snapshot.
  These runs drove the app's device code directly.
  Correction: on 1.4.5 the check that the guest network is blocked did not work,
  so blocking was not verified from inside a 1.4.5 guest.
* The app window (mouse, typing, restart, console and quit) was checked on 2.2.4
  with an earlier build the same day.

## Upgrade note

Close a running guest application before reinstalling its IPK: webOS can keep
the old WebView process alive and show stale files otherwise.
