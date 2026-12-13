# Changelog

webOS on macOS is an experimental project. Releases may contain defects and are
provided without warranty.

## 0.2.0 (2026-12-12)

The app now carries everything it needs, and it helps a first-time user from
download to a running device. Version 0.1.0 cannot announce this update, because
it does not check for one.

### Added

* **The tools are inside the app.** QEMU, `qemu-img`, `debugfs`, `e2fsck` and
  Python come with it, so nothing has to be installed (no Homebrew, no Terminal).
  Their licence texts are in the app, and each release attaches their sources and
  the scripts that build them (`webosonmac-v0.2.0-tool-sources.tar`).
* **A welcome screen and a tour** of the real window, at the first launch with no
  devices and under **Help → Welcome**. **Guide me** walks through choosing a
  version, getting its image and creating and starting the device; **I know my way
  around** labels every control at once.
* **Downloading the webOS images.** **Download Images…** in New Device fetches any
  of the three images, 1.4.5 included, after you have seen each file's host and
  size and agreed. Progress, Cancel, resume and retries; HTTPS only; SHA-256
  checked before use. **Delete Downloaded Files…** removes them again.
  `./webos setup` asks first (`--yes` answers for scripts).
* **An update check.** The app asks GitHub for the list of releases when it opens,
  including the first launch,
  and shows a notice when a newer one exists. It never downloads or installs
  anything. It can be switched off on the welcome screen or in Preferences;
  **Check for Updates…** asks on demand. See [SECURITY.md](SECURITY.md).
* Error messages that say what happened and what to do, with **Copy Details**.
* [Steps for opening the app](docs/OPENING.md) the first time, also on the disk
  image in `Read Me First.txt`.

### Changed

* The **port forward** option now forwards only SSH (127.0.0.1:5522). The Luna bus,
  debugger, inspector and HTTP ports are a separate **Developer ports** option, also
  off by default; the command line's `--host-forwards` is SSH only and
  `--debug-forwards` adds the others.
* A calmer main window: the developer shell, port forwards, named snapshots and
  the developer console are in a closed **Advanced** section. Dropping a package
  while the developer shell is off now offers to turn it on.
* The disk image holds the tools' licence material; the sources are attached to
  the release.

### Upgrading from 0.1.0

* Your devices and their data stay where they are and keep working.
* Shut devices down before updating rather than relying on a saved state. A Quick
  Save state made by 0.1.0 cannot be restored. The app says so; press **Start** to
  boot the device normally, then save a new state.

### Known issues

New known issues K-32 and later (K-42 is the newest) are in [KNOWN_ISSUES.md](KNOWN_ISSUES.md).

## 0.1.0 documentation and disk image update (2026-11-30)

The app and its source archive are unchanged from 0.1.0.

### Added

* Steps for [opening the app](docs/OPENING.md) the first time on a Mac, since it
  is not notarized.
* `Read Me First.txt` on the disk image with those steps, the experimental
  project notice and the tools this version needs.
* A fuller experimental project disclaimer in the README and release notes.
* This changelog.

### Changed

* The disk image was reissued with the new text file. Its checksum in
  `SHA256SUMS.txt` changed.

### Corrected

* Blocking of the guest network was reported as verified on all three versions.
  On 1.4.5 the check did not work, so it was not verified there
  ([known issue K-31](KNOWN_ISSUES.md)).

## 0.1.0 (2026-11-30)

First public, experimental release.

* Runs webOS 1.4.5, 2.2.4 and 3.0.5 SDK emulator images on Apple Silicon in a
  native macOS app or from the command line.
* Touch and keyboard input, screenshots, named snapshots, Quick Save and Resume,
  and package installation.
* Guest network and developer shell off by default.
* No webOS software included.

Details and limits: [release notes](docs/RELEASE_NOTES_0.1.0.md).
