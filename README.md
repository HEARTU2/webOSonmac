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

Tested on 2026-11-30 for all three: cold boot, tap, installing a package with the
guest network blocked, data surviving stop and reset, restart, quick save and
resume, and a named snapshot. These runs drove the app's device code directly.
Correction: on 1.4.5 the test that the guest network is blocked did not work, so
blocking was not verified from inside a 1.4.5 guest.
In the app window, mouse, typing, restart, the console and quitting with a device
running were checked on 2.2.4. All on one Apple M2 with macOS 15.8.3, QEMU 11.1.3
and e2fsprogs 1.47, with automated input.

**Not yet tested:** a second or freshly set up Mac, macOS 13 or 14, the first-run
download in the app, dragging a package onto the window, the device library
buttons, sleep and wake, VoiceOver, and long sessions.

## Download

Get the disk image from the [releases page](https://github.com/HEARTU2/webOSonmac/releases),
compare it with `SHA256SUMS.txt`, and copy **Classic webOS** to Applications.
This version also needs tools installed with [Homebrew](https://brew.sh):
`brew install qemu python e2fsprogs`.

### Opening the app the first time

This app is not notarized by Apple, so macOS blocks it the first time. Continue
only if you downloaded it from this repository's releases page.

1. Drag **Classic webOS** to Applications.
2. Open it. When macOS warns that it cannot verify the app, click **Done**. Do
   not move it to the Trash.
3. Open **System Settings → Privacy & Security** and scroll to **Security**.
4. Beside the message about Classic webOS, click **Open Anyway**. The button
   stays for about an hour after step 2.
5. Enter your login password, then confirm that you want to open it.

macOS remembers this; from then on, open the app normally. On macOS 13 or 14 you
can instead Control-click the app, choose **Open**, then click **Open**.

No **Open Anyway** button? Repeat step 2. Told the app is damaged? Delete it,
download again and compare the checksum with `SHA256SUMS.txt`. Never turn
Gatekeeper off. See [Apple's guidance and warning](https://support.apple.com/en-us/102445).

## Requirements

* An Apple Silicon Mac. The app is built for macOS 13 or later.
* Xcode Command Line Tools (to build).
* QEMU 11.1, Python 3.12 or later, e2fsprogs 1.47, and LLVM's linker to build the
  two small guest helpers:

  ```sh
  brew install qemu python e2fsprogs lld
  ```

## Build and run

```sh
./scripts/build-app.sh
open "app/build/WebOS Emulator.app"
```

On first launch choose **New Device…**. For 2.2.4 and 3.0.5 the app can download
the community archive; any version can import an archive you obtained yourself.
The app checks SHA-256 and builds the device. Sources and checksums are in
[docs/IMAGE_ACQUISITION.md](docs/IMAGE_ACQUISITION.md). The 1.4.5 device is
import-only and also needs the 2.2.4 boot image.

The app is signed locally only and is not notarized. A copy you build yourself is
not quarantined, so macOS should open it normally.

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
* **The developer shell is off by default.** It is a root shell inside the guest
  with no password, needed for the console and package installation. It is
  reachable only through a private socket belonging to your user account.
* Quick Resume restores a saved machine state. It is not a faster boot.
* One device runs at a time. A cold boot takes about 40–55 seconds.
* Host audio does not work with QEMU 11.1.3.

More: [changelog](CHANGELOG.md), [opening the app](docs/OPENING.md),
[known issues](KNOWN_ISSUES.md), [security](SECURITY.md),
[the native app](docs/NATIVE_APP.md), [gestures and input](docs/GESTURES.md),
[packages](docs/IPK.md), [architecture](ARCHITECTURE.md).

## Tests

```sh
./scripts/build-app.sh
./tests/run.sh
./tests/native.sh
./tests/runtime.sh --no-build
./tests/behaviour/run.sh
```

None of these starts a webOS guest or touches your devices.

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
