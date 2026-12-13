# Changelog

webOS on macOS is an experimental project. Releases may contain defects and are
provided without warranty.

## Unreleased

Changes made after 0.2.0 was published. They are not in the 0.2.0 files.

### Corrected

* **Preferences said more than it did.** The checkbox was still titled "Forward SSH,
  Luna bus and legacy service ports" although, since 0.2.0, it forwards only SSH
  (127.0.0.1:5522). It now says that, and the hint points to **Advanced** for the
  developer ports ([known issue K-43](KNOWN_ISSUES.md)). The wording is in the source
  of this repository; the 0.2.0 app still shows the old title.

### Documentation

* Screenshots of the disk image's window, the New Device window, the welcome window,
  the guided download step, the tour and its map of the main window, the update notice
  and Preferences, in the [README](README.md), [opening steps](docs/OPENING.md),
  [image acquisition](docs/IMAGE_ACQUISITION.md) and
  [native app](docs/NATIVE_APP.md) pages.
* [Known issues](KNOWN_ISSUES.md) K-42 (`webos doctor` does not run from the app's own
  copy) and K-43 (the Preferences wording above).

## 0.2.0 (2026-12-12)

The app now carries everything it needs, and it helps a first-time user from
download to a running device. Version 0.1.0 cannot announce this update, because
it does not check for one.

Files: `webosonmac-v0.2.0-arm64.dmg` (Apple silicon only; ad-hoc signed, not
notarized), `webosonmac-v0.2.0-source.tar.gz`, `webosonmac-v0.2.0-tool-sources.tar` (the
sources of the bundled tools) and `SHA256SUMS.txt`. The devices, the guest images and
the way the guest runs are unchanged from 0.1.0.

### Added

**Nothing to install**

* **The tools are inside the app.** QEMU 11.1.3, `qemu-img`, `debugfs`, `e2fsck`
  and Python 3.12 (a pruned build of python-build-standalone, with its OpenSSL,
  SQLite, expat, libffi, bzip2, xz, mpdecimal and libuuid) come with it, so nothing
  has to be installed (no Homebrew, no Terminal). They are used before anything
  installed on the Mac. The QEMU is a reduced build of the i386 system emulator made
  from source for this project; the firmware is the one the QEMU release ships.
* **Licences and sources.** Each bundled component's licence text, and the copyright
  notices collected from the source files that went into it, are in the app and on
  the disk image. Each release attaches the exact source archives and the scripts
  that build them (`webosonmac-v0.2.0-tool-sources.tar`); `scripts/tools/sources.json`
  pins each archive by SHA-256. A release is refused if the tools, their sources or
  their licence material are missing.
* **Relocatable.** The tools are built without the builder's paths in them, and saved
  states survive moving the app or the data folder.
* If something inside the app is damaged, the app says "Reinstall the app: <file> is
  missing from it." instead of failing later.

**Getting started**

* **A welcome screen and a tour** of the real window, at the first launch with no
  devices and under **Help → Welcome**. **Guide me** walks through choosing a
  version, getting its image and creating and starting the device, then tours the
  window; **I know my way around** labels every control at once. Both can be skipped
  at any step, work from the keyboard and carry VoiceOver labels (not yet tried with
  VoiceOver itself). Someone who upgrades with devices already is offered the tour
  once. `--welcome` on the command line forces it, for testing.
* **Downloading the webOS images.** **Download Images…** in New Device fetches any
  of the three images (1.4.5 and its 2.2.4 boot image together), after you have
  seen each file's host and size, the notice that the files are proprietary Palm/HP
  software and that downloading gives you no rights to them, and agreed. HTTPS only;
  progress; **Cancel** keeps the partial file and the next try resumes it; retries;
  the SHA-256 of every file is checked before use. A bad redirect, a full disk or a
  damaged file is reported plainly, and a file you already have is never replaced on
  a refusal. If a link has disappeared, **Import SDK Archive…** still works.
  **Image Sources…** shows where each image comes from; **Delete Downloaded Files…**
  removes the downloaded archives again; **Dependencies…** shows which tools and firmware the app is using and lets you choose
  a different tools or firmware folder.
  `./webos setup` asks first (`--yes` answers for scripts). If the app is closed
  during a download, the download stops and keeps its partial file.
* **Steps for opening the app** the first time ([docs/OPENING.md](docs/OPENING.md)),
  because it is not notarized, also in `Read Me First.txt` on the disk image.
* **A disk image window** with the same steps drawn beside the app and the
  Applications folder, as a vector background that stays sharp on every display, with
  the licence, notices and source notes in a row below.

**Staying informed**

* **An update check.** The app asks GitHub for the list of releases when it opens,
  including the first launch, and shows a notice with **View release** and **Skip this
  version** when a newer one exists. It never downloads or installs anything and
  sends nothing about you or your Mac. It can be switched off on the welcome screen or
  in Preferences; **Check for Updates…** in the app menu asks on demand. It does not
  run when automation sets `WEBOS_DATA_ROOT`. A version suffix such as `-beta.2` is
  understood; a number with a leading zero is not a version. See
  [SECURITY.md](SECURITY.md).
* **Error messages** that say what happened and what to do, with **Copy Details**. A
  device that cannot be created is now shown in an alert, not only as status text.

### Changed

* The **port forward** option now forwards only SSH (127.0.0.1:5522). The Luna bus,
  debugger, inspector and HTTP ports are a separate **Developer ports** option, also
  off by default; the command line's `--host-forwards` is SSH only and
  `--debug-forwards` adds the others. Both are in the closed **Advanced** section.
* A calmer main window: the developer shell, port forwards, named snapshots and
  the developer console are in a closed **Advanced** section that remembers whether
  you opened it. Dropping a package while the developer shell is off now offers to
  turn it on. Messages that need your attention (restart needed, refusals) are shown
  outside the closed section.
* The disk image holds the tools' licence material; the sources are attached to
  the release.
* The release is built on top of the published history by a script that makes the
  commit exactly the export and checks the version and every tag.

### Security and robustness

These come from an independent review of the release candidate; each has a test.

* **Child programs get an allow-list environment.** QEMU, the shell and the helpers
  receive only `HOME`, `TMPDIR`, `USER`, `LOGNAME`, `LANG`, `TZ`, `LC_*`, `WEBOS_*`
  and a `PATH` and Python settings the app sets. Nothing else from the environment
  they were started in leaks through, and shell startup variables (`BASH_ENV`, `ENV`,
  exported functions) are not honoured. The app refuses plainly to run tools from a
  folder whose name contains a `:`. Proxy variables are deliberately not passed
  (known issue K-40).
* **A stale pid file cannot make the app signal another program.** A pid counts only
  if that process was started with this device's own `-pidfile`, checked through the
  kernel's process arguments.
* **The app installs its runtime from `configs/versions.json` only**, and replaces an
  existing display ROM rather than trusting it.
* The downloader closes the connection a redirect came over, and streamed tool output
  keeps a character that arrives in two pieces whole.
* The first-open steps now tell you that macOS asks for an administrator's name and
  password, and the wording about the bundled Python's origin and the system
  certificate file was corrected (see [KNOWN_ISSUES.md](KNOWN_ISSUES.md)).

### Testing

* One gate runs every suite: `tests/all.sh`; with `--release` it needs the built tools
  and their sources and fails if any test was skipped. The release candidate passed
  every suite with nothing skipped, including a disposable macOS virtual machine
  test of the first-open steps and real downloads of the three images.
* The disk image is checked for its background, the saved icon positions and the
  documents it carries; the windows are drawn headlessly to image files and checked
  for clipping, larger text, both appearances and layout warnings.
* After publishing, the downloaded files were checked: all three checksums matched,
  the app's signature, version (0.2.0) and architecture (arm64) were as expected, the
  bundled QEMU reported 11.1.3, the bundled Python listed the three versions, and the
  app launched from the disk image with a temporary data folder and drew its welcome,
  main and New Device windows. Not covered: starting a device from that copy, the
  consent dialog of **Download Images…** clicked in that copy, and a copy carrying
  the download quarantine mark.

### Upgrading from 0.1.0

* Your devices and their data stay where they are and keep working.
* Shut devices down before updating rather than relying on a saved state. A Quick
  Save state made by 0.1.0 cannot be restored. The app says so; press **Start** to
  boot the device normally, then save a new state.

### Known issues

New known issues K-32 and later (K-43 is the newest) are in [KNOWN_ISSUES.md](KNOWN_ISSUES.md).
Not yet tried: macOS 13 and 14, a second Mac, VoiceOver, and an actual device start from
the published disk image.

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
