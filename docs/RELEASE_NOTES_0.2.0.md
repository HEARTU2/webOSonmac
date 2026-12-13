# webOS on macOS 0.2.0 — experimental release notes

**Status: experimental.** This is a preservation frontend, not a finished or
supported product. It was tested by one person on one Apple Silicon Mac. **Use it
at your own risk:** expect defects, crashes and possible data loss, and do not keep
anything you care about only inside a guest. webOS is long out of support, so do
not enter personal accounts or passwords in it. The software is provided as is,
without warranty of any kind (see `LICENSE`).

Released 2026-12-12. Changes since 0.1.0 are also in the
[changelog](https://github.com/HEARTU2/webOSonmac/blob/main/CHANGELOG.md).

## What is new

* **A self-contained app.** QEMU, `qemu-img`, `debugfs`, `e2fsck`, Python and the
  libraries they use are inside the app. Nothing has to be installed: no Homebrew
  and no Terminal commands.
* **A welcome screen and a tour.** At the first launch with no devices (and any
  time under **Help → Welcome**) choose **Guide me** to pick a version, get its
  image, create and start the device and be shown around the real window, or
  **I know my way around** to see every control labelled at once.
* **A calmer window.** Everyday controls stay in front. The developer shell, port
  forwards, named snapshots and the developer console are in a closed **Advanced**
  section. Dropping a package while the developer shell is off now offers to turn it
  on instead of failing. The port forward option now forwards only SSH
  (127.0.0.1:5522); the Luna bus, debugger, inspector and HTTP ports are a separate
  **Developer ports** option, off by default. On the command line `--host-forwards`
  is SSH only and `--debug-forwards` adds the others.
* **An update check.** When it opens, including the first time, the app asks GitHub for the list of releases
  and shows a notice if a newer one exists. It never downloads or installs anything.
  It can be switched off on the welcome screen or in Preferences, and **Check for
  Updates…** in the app menu asks on demand. Like any web request, it reveals your
  network address to GitHub; it sends nothing about you or your Mac.
  Details: `SECURITY.md`.
* **Downloading the webOS images.** **Download Images…** can fetch all three images
  (2.2.4 and 3.0.5 from `github.com`, 1.4.5 from `app.box.com`) after you have seen
  each file's host and size and agreed. Progress, Cancel, resume, retries, HTTPS
  only, SHA-256 checked before use. The images are proprietary Palm/HP software on
  third-party hosts; downloading gives you no rights to them. Importing a file you
  already have still works, and **Delete Downloaded Files…** removes what the app
  downloaded. No webOS software is included in the app or the disk image.
* Error messages say what happened and what to do, with **Copy Details**.

## Updating from 0.1.0

* **Your devices keep working.** They and their data stay where they are.
* **Shut your devices down before updating** rather than relying on a saved state.
  A Quick Save state made by 0.1.0 was saved by a different QEMU and cannot be
  restored. The app says so; press **Start** to boot the device normally, then
  save a new state.
* **0.1.0 cannot announce this update**: it does not check for new releases. You
  are reading this because you found it yourself; the first time you open 0.2.0 it
  will begin to tell you about later ones.

## Installation

1. Open `webosonmac-v0.2.0-arm64.dmg`. Compare it with `SHA256SUMS.txt` first.
2. Copy **Classic webOS** to Applications.
3. The app is ad-hoc signed and **not notarized**, so macOS blocks it the first
   time. If you trust the source, follow
   [Opening the app the first time](https://github.com/HEARTU2/webOSonmac/blob/main/docs/OPENING.md)
   (`docs/OPENING.md`), also in `Read Me First.txt` on the disk image: open it once,
   click **Done**, then **System Settings > Privacy & Security > Open Anyway**.
   Never turn Gatekeeper off.
4. The welcome screen takes it from there.

The disk image holds the complete corresponding source in `Source/`, the tools'
licences and notices, and a `Source.txt` pointer.

## Licences and sources

The app carries other projects' tools (QEMU, e2fsprogs, Python and the libraries
they use) under their own licences, which are listed in `Third-party notices.txt`
on the disk image and in `THIRD_PARTY_NOTICES.md`; their texts are inside the app
(`Contents/Resources/Licences`). This release attaches
`webosonmac-v0.2.0-tool-sources.tar`: the exact source archive of every one of
them (Python is a pinned prebuilt binary; its source archive is attached), with
the scripts that build the others. `SHA256SUMS.txt` lists every file of the
release.

## Requirements

* An Apple Silicon Mac. The app is built for macOS 13 or later and tested on
  macOS 15 only. There is no Intel build.
* Building from source needs more (Xcode Command Line Tools and the tools named in
  the README); using the app does not.

## Known limitations

* Long press, card reorder and manual card stacks are partial because of a Qt 4.6
  gesture-target issue. They are not approximated.
* Sound has not been verified (K-10, K-34).
* One host and one tester only. A second Mac, macOS 13 or 14, package
  drag-and-drop, the device-library buttons, sleep and wake, VoiceOver and long
  sessions were not tested for this release.
* The first-time image download depends on third-party links that can disappear
  (K-32). A real download of each image from the hosts passed with matching checksums; the in-app button was not completed on a working network (K-33).
* The app is ad-hoc signed. There is no Developer ID signature and no
  notarization.
* On 1.4.5 the check that the guest network is blocked did not work, so blocking
  was not verified from inside a 1.4.5 guest (K-31).
* The guest is an obsolete, unpatched operating system. Do not enter personal
  credentials or expose its services beyond loopback.

All known issues: `KNOWN_ISSUES.md`.

## Licensing

Project source code, build scripts, tests, configuration and documentation are
GPL-3.0-only. The icon is supplied by the project owner and included with
permission; it is not offered under the GPL. Vendor webOS material is not licensed
or redistributed by this project. See `LICENSE` and `THIRD_PARTY_NOTICES.md`.

## Verification

Checked for this release, on one Apple M2 Mac with macOS 15.8.3 unless stated:

* The automated suites (ten, run one at a time) passed on the final code in a clean
  clone with freshly built tools.
* The live run passed all 35 checks on each of 1.4.5, 2.2.4 and 3.0.5, with the
  tools carried in the app and none from the system, on the code before the last
  small review fixes.
* The disk image was downloaded in Safari inside a clean macOS 15.6.1 virtual
  machine and opened there: macOS blocked the app once, **Open Anyway** opened it,
  and the wording of Installation step 3 matched (see `docs/OPENING.md`). Whether
  the downloaded copy carried the quarantine mark was not read directly; macOS
  acted as it does for a quarantined app. Whether the copied app's carried tools
  had the mark was not inspected; the carried QEMU and Python ran with no further
  macOS warning.
* The welcome guide created a 2.2.4 device from an imported archive; it reached the
  launcher in about 63 seconds; the tour ran to its end; quitting saved the guest.
* A real download of each of the three images from its host passed with matching
  SHA-256 (K-33). The in-app download button was not completed on a working
  network, because the virtual machine had no working internet.

Not covered: macOS 13 or 14, a second Mac, sound, VoiceOver, and the Control-click
route on macOS 13 or 14.
