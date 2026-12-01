# Changelog

webOS on macOS is an experimental project. Releases may contain defects and are
provided without warranty.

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
