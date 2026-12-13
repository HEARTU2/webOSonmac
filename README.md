# webOS on macOS

<img src="app/Resources/AppIcon.png" alt="webOS on macOS icon" width="160">

Run the original Palm/HP webOS interface on an Apple Silicon Mac. The guest is a
vendor SDK emulator image running under QEMU x86 emulation, shown in a native
macOS window with touch, keyboard, snapshots and package installation.

> **Experimental project: use at your own risk.** This is not a finished or
> supported product. It was tested by one person on one Mac. Expect defects,
> crashes and possible data loss, and do not keep anything you care about only
> inside a guest. webOS is long out of support: do not enter personal accounts or
> passwords in it. The software is provided as is, without warranty of any kind
> (see the [licence](LICENSE)).

This is an unofficial preservation project. It is not affiliated with or endorsed
by HP, Palm, LG or Apple, and those names belong to their owners. **No webOS
software is included.** You supply the SDK images, and you are responsible for
being entitled to use them.

## Screenshots

These show the original webOS interface running in this project. The artwork and
icons in them belong to their owners.

<img src="docs/screenshots/app-window.png" alt="The macOS app running webOS 2.2.4" width="760">

<p>
<img src="docs/screenshots/webos-224-home.png" alt="webOS 2.2.4 home screen" width="180">
<img src="docs/screenshots/webos-224-launcher.png" alt="webOS 2.2.4 launcher" width="180">
<img src="docs/screenshots/webos-224-cards.png" alt="webOS 2.2.4 card view" width="180">
<img src="docs/screenshots/webos-224-package.png" alt="An installed sample app" width="180">
</p>

webOS 2.2.4: home screen, launcher, card view and an installed sample package.

<p>
<img src="docs/screenshots/webos-305-cards.png" alt="webOS 3.0.5 card view on the TouchPad screen" width="520">
<img src="docs/screenshots/webos-145-cards.png" alt="webOS 1.4.5 card view" width="180">
</p>

webOS 3.0.5 (TouchPad) and webOS 1.4.5.

## What works

| webOS | Screen |
|---|---|
| 1.4.5 | 320×480 |
| 2.2.4 | 480×800 |
| 3.0.5 | 1024×768 |

Tested on 2026-11-30 (version 0.1.0) for all three: cold boot, tap, installing a
package with the guest network blocked, data surviving stop and reset, restart,
quick save and resume, and a named snapshot. These runs drove the app's device
code directly.
Correction: on 1.4.5 the test that the guest network is blocked did not work, so
blocking was not verified from inside a 1.4.5 guest.
In the app window, mouse, typing, restart, the console and quitting with a device
running were checked on 2.2.4. All on one Apple M2 with macOS 15.8.3, QEMU 11.1.3
and e2fsprogs 1.47, with automated input.

For 0.2.0, with the tools carried inside the app and none from the system, the live
run passed all 35 checks on each of 1.4.5, 2.2.4 and 3.0.5 on that Mac (made before
the last small review fixes; the automated suites passed on the final code). The
downloaded disk image was then tested in a clean macOS 15.6.1 virtual machine: macOS
blocked the app at first as described below, Open Anyway opened it, the welcome guide
created a 2.2.4 device from an imported archive, the device reached its launcher in
about 63 seconds, the tour ran to its end, and quitting saved the guest and closed
it. macOS raised no separate warning about the carried QEMU or Python. In that
machine the in-app image download could not be completed because its internet
access did not work; the real download hosts were tried separately (KNOWN_ISSUES K-33).

**Not yet tested:** a second Mac, macOS 13 or 14, sound, dragging a package onto
the window, the device library buttons, sleep and wake, VoiceOver, and long
sessions. The app is built for Apple Silicon only.

## Download

Get the disk image from the [releases page](https://github.com/HEARTU2/webOSonmac/releases),
compare it with `SHA256SUMS.txt`, and copy **Classic webOS** to Applications.
It needs an Apple Silicon Mac (there is no Intel build) and is built for macOS 13
or later. **Nothing else has to be installed**: the app carries the tools it needs (QEMU,
Python and the disk tools), and no Terminal commands are needed. The disk image
also holds `Read Me First.txt`, the tools' licences and the notices.

### Opening the app the first time

This app is not notarized by Apple, so macOS blocks it the first time. Continue
only if you downloaded it from this repository's releases page
(github.com/HEARTU2/webOSonmac).

1. Drag **Classic webOS** to Applications.
2. Open it. When macOS says it cannot check the app, click **Done**. Do not move
   it to the Trash.
3. Open **System Settings > Privacy & Security** and scroll to **Security**.
4. Beside the message about Classic webOS, click **Open Anyway**. The button stays
   for about an hour after step 2.
5. Enter the name and password of an administrator of this Mac (on a standard account,
   ask whoever manages it). If macOS asks once more whether to open it, confirm.

macOS remembers this; from then on, open the app normally. On macOS 13 or 14 you
can instead Control-click the app, choose **Open**, then click **Open**.

No **Open Anyway** button? Repeat step 2. Told the app is damaged? Delete it,
download again and compare the checksum with `SHA256SUMS.txt`. Never turn
Gatekeeper off. More in [docs/OPENING.md](docs/OPENING.md), and see
[Apple's guidance and warning](https://support.apple.com/en-us/102445).

These steps were checked on macOS 15.6.1 only (see docs/OPENING.md).

### Updating from 0.1.0

Your devices stay where they are and keep working. **Shut your devices down before
updating** rather than relying on a saved state. A Quick Save state made by 0.1.0
cannot be restored. The app says so; press **Start** to boot the device normally,
then save a new state.
Version 0.1.0 does not check for updates, so it cannot tell you about this one.

## The app

The disk image, the first launch and the windows the app shows. The disk image's
window and the New Device window are captures of the shipped 0.2.0 files; the rest
are drawn by the app's own code in a headless test (made-up library, stand-in
downloader, a made-up newer version in the update notice), so they show the real
layout without a device or a network.

<img src="docs/screenshots/app-dmg-window.png" alt="The disk image's window with the first-open steps" width="560">

<p>
<img src="docs/screenshots/app-welcome.png" alt="Welcome window" width="270">
<img src="docs/screenshots/app-new-device-window.png" alt="New Device window" width="270">
</p>

Welcome (**Guide me**, **I know my way around**) and **New Device…** with
**Download Images…**, **Import SDK Archive…** and **Delete Downloaded Files…**.

<p>
<img src="docs/screenshots/app-guide-get-files.png" alt="Guide me: Get the webOS files" width="270">
<img src="docs/screenshots/app-download-running.png" alt="A download is running" width="270">
</p>

<img src="docs/screenshots/app-tour-map.png" alt="Every control of the main window named" width="560">

<p>
<img src="docs/screenshots/app-update-notice.png" alt="Update notice" width="270">
<img src="docs/screenshots/app-preferences.png" alt="Preferences" width="170">
</p>

The tour's map of the main window, the notice shown when a newer release exists
(it never downloads or installs anything) and Preferences.

## Using the app

* **First launch.** With no devices, a welcome screen offers **Guide me** (choose
  a version, get its image, create and start the device, then a tour of the
  window) or **I know my way around**, which labels every control at once. Skip
  it at any step; reopen it under **Help → Welcome**.
* **Everyday controls** are in the main window: device, Start, Stop, Restart,
  Screenshot, Fullscreen, Quick Save and Resume, device information and the
  network switch. The developer shell, port forwards, named snapshots and the
  developer console are in the closed **Advanced** section. Dropping a package
  while the developer shell is off offers to turn it on.
* **Images.** Choose **New Device…**. **Download Images…** can fetch any of the
three images (2.2.4 and 3.0.5 from `github.com`, 1.4.5 from `app.box.com`; a link
may redirect to those hosts' storage servers). Nothing is downloaded until you
have seen each file's size and host and chosen **Download**; the images are
proprietary Palm/HP software and downloading gives you no rights to them. Or
import an archive you obtained yourself. The app checks SHA-256 before use and
builds the device, keeps the verified file for reuse, and **Delete Downloaded
Files…** removes it again. If a link has disappeared, importing still works.
Sources and checksums are in
[docs/IMAGE_ACQUISITION.md](docs/IMAGE_ACQUISITION.md). The 1.4.5 device also
needs the 2.2.4 boot image; both are downloaded together.

## Building from source (developers)

None of this is needed to use a release. A checkout builds the app and runs the
command line with tools installed on your Mac:

* An Apple Silicon Mac with the Xcode Command Line Tools.
* QEMU 11.1, Python 3.12 or later, e2fsprogs 1.47, and LLVM's linker for the two
  small guest helpers:

  ```sh
  brew install qemu python e2fsprogs lld
  ```

```sh
./scripts/build-app.sh
open "app/build/WebOS Emulator.app"
```

An app built this way uses the tools installed on your Mac and is signed locally
only; a copy you build yourself is not quarantined, so macOS should open it
normally. To build an app that carries its tools, as a release does, build them
first from the pinned sources (also needs `meson`, `ninja` and `pkg-config`):
`scripts/tools/fetch.py` downloads and checks the source archives,
`scripts/tools/build.sh` builds the tools, and `WEBOS_TOOLS=<prefix>
scripts/build-app.sh` bundles them with their licences.

### Command line

```sh
./webos setup 2.2.4                 # verify the archive and build disk images
./webos devshell 2.2.4              # start headless with touch and a guest shell
./webos tap 2.2.4 240 271
./webos screenshot 2.2.4 shot.png
./webos quick-save 2.2.4
./webos stop 2.2.4
./webos quick-resume 2.2.4
```

`./webos --help` lists the rest.

## Good to know

* **Stop takes a few seconds.** webOS ignores the power button, so the guest's
  kernel is first asked to write everything to disk. Apps are not told to close:
  save your work inside an app before stopping. Closing the lid, a crash or
  force-quit still cuts the power.
* **The guest has no network unless you allow it** (a checkbox in the app,
  `--online` on the command line). webOS is long out of support; do not use it for
  anything sensitive.
* **The app looks for a newer release when it opens, including the first time.** It asks GitHub for the
  list of releases (the only thing it sends is that request, under the name
  `webOSonmac`: nothing about you or your Mac, though like any web request it
  reveals your network address to GitHub), and if there is a newer one it shows
  a notice you can close, skip or follow to the release page. It never downloads or
  installs anything by itself. The first check runs as the app first opens,
  before the welcome screen with its checkbox appears. Switch it off with the checkbox on the welcome
  screen or in Preferences; **Check for Updates…** in the app menu asks on
  demand. Details: [SECURITY.md](SECURITY.md#network-requests). Version 0.1.0 does not
  check, so it cannot announce this release.
* **The developer shell is off by default.** It is a root shell inside the guest
  with no password, needed for the console and package installation. It is
  reachable only through a private socket belonging to your user account.
* Quick Resume restores a saved machine state. It is not a faster boot.
* One device runs at a time. A cold boot takes about 40–55 seconds.
* Sound: host audio was blocked with Homebrew's QEMU build and is unverified with
  the QEMU the app carries (K-10, K-34).

More: [changelog](CHANGELOG.md), [opening the app](docs/OPENING.md),
[known issues](KNOWN_ISSUES.md), [security](SECURITY.md),
[the native app](docs/NATIVE_APP.md), [gestures and input](docs/GESTURES.md),
[packages](docs/IPK.md), [architecture](ARCHITECTURE.md).

## Tests

```sh
./tests/all.sh
```

`tests/all.sh` builds the app, then runs every suite, one at a time, and fails if
any fails (`--no-build` uses the app already built); see its
header for the folder of tool sources and the other options. None of the suites
starts a webOS guest or touches your devices.

## Reporting problems

Bug reports are welcome as GitHub issues; include your macOS, QEMU and webOS
versions. Never attach webOS images or files taken from them. Report security
problems privately (see [SECURITY.md](SECURITY.md)). Pull requests are not being
accepted yet, until contribution terms are decided.

## How this was made

Much of the code, tests and documentation was written with AI coding assistants
(Anthropic Claude and OpenAI Codex) under the project owner's direction.

## Licence

Copyright © 2026 HEARTU2.

The source code, build scripts, tests, configuration and documentation written
for this project are free software under the [GNU General Public License, version
3 only](LICENSE), with no warranty. The licence covers only the project's own
material. It does not grant anything for webOS, QEMU or other third-party
software: see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). The icon is
supplied by the project owner and included with permission; its status is
described in the notices.
