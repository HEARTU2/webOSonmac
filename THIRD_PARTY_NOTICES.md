# Third-party notices and distribution boundaries

Updated 2026-12-01. This is an independent preservation project. The application is a frontend for separately acquired SDK images; it does not emulate complete physical Palm/HP hardware. Palm, HP, LG, webOS and device names belong to their respective rights holders; no endorsement is claimed.

## Distributed project material

This repository holds original project Swift, Python, shell and C source, and two small sample applications. It contains no vendor SDK images, boot media, display ROMs, patched vendor plugins or built binaries. The build compiles the freestanding guest input helpers from the included source and places them, with that source, in the application bundle. The project's own source code and documentation are licensed under GPL-3.0-only (see `LICENSE`), copyright 2026 HEARTU2. The released application also carries other projects' tools, listed below.

The preload shim (`guest/touchshim.c`) is loaded into a proprietary vendor process inside the guest. As the copyright holder, the project grants an explicit additional permission under GPL-3.0 section 7: you may load, link and run this shim with the proprietary webOS `hidd` process for the purpose of using the emulator, and distribute the shim for that purpose, without the shim's GPL licence extending to that proprietary program. This permission does not grant any rights to the vendor software itself.

## Screenshots

The pictures in `docs/screenshots/` were captured from this project running SDK emulator images. They show Palm/HP webOS interface artwork, wallpapers and application icons that belong to their respective owners, are included only to show what the software does, and are not covered by the GPL licence.

## Icon

The icon (`app/Resources/AppIcon.png`, also used by the sample applications) was supplied by the project owner on 2026-11-30; how the artwork was made is not recorded. It shows the webOS name and a tablet resembling HP's TouchPad, without HP's logo. The owner permits its distribution with this project and its sample applications; it is not offered under the GPL. It implies no endorsement.

## Tools carried inside the application

A release build carries the tools below in `Contents/Resources/Tools`, so that nothing has to be installed. They are other projects' work, each under its own licence, and this project's licence does not cover them. For each component the application holds the licence texts in `Contents/Resources/Licences/<component>/`: whole files, or the opening notice of a file, byte for byte from the source archives. `Contents/Resources/Tools/COMPONENTS.json` says which component each carried file belongs to.

Each release also attaches `webosonmac-v<version>-tool-sources.tar`: the exact source archive of every component below, and the scripts in `scripts/tools/` that build them. `scripts/tools/sources.json` pins each archive by SHA-256. The firmware was not built by this project: the files are the ones the QEMU release ships, and their sources are inside the QEMU archive. For each component built here, and for the firmware, the application also holds `collected-notices.txt` in its folder: the copyright and permission notices from the comments of the source files that went into it, read from what the build compiled (for the firmware, from the source folders in the QEMU archive), each different one given once with the files that hold it. Files under GPL or LGPL terms only are left to their licence texts. Notices that sit in data a generator reads, or outside comments, are not collected and are in the attached sources. Python and the libraries built into it carry their licence files only.

| Component | Version | Licence | What is carried |
|---|---|---|---|
| qemu | 11.1.3 | GPL-2.0-only | `qemu-system-i386`, `qemu-img` and the keyboard layout `keymaps/en-us`. QEMU as a whole is GPL version 2; parts of it, SoftFloat and the key code database among them, have compatible licences of their own. |
| seabios | 1.17.0 | LGPL-3.0-only AND BSD-3-Clause AND MIT | `bios-256k.bin`. Its boot-picture and SHA code are under BSD terms, its multiboot header under MIT terms, and its LZMA decoder is offered under the LGPL or the CPL. |
| seavgabios | 1.17.0 | LGPL-3.0-only | `vgabios-stdvga.bin`. Its fonts are in the public domain. |
| ipxe-e1000 | snapshot in QEMU 11.1.3 | GPL-2.0-or-later | `efi-e1000.rom`, a network boot ROM. Parts of iPXE are also offered under its Unmodified Binary Distribution Licence; the EFI headers it uses are under BSD terms. |
| ipxe-pcnet | snapshot in QEMU 11.1.3 | GPL-2.0-only | `efi-pcnet.rom`. Its driver includes a header that is under GPL version 2 only. |
| kvmvapic | 11.1.3 | GPL-2.0-or-later | `kvmvapic.bin`, from `pc-bios/optionrom` in QEMU. |
| e2fsprogs | 1.47.4 | GPL-2.0-only AND GPL-2.0-or-later AND LGPL-2.0-only AND LGPL-2.0-or-later AND BSD-3-Clause AND MIT AND Kazlib | `debugfs` and `e2fsck`, with the e2fsprogs libraries built into them. |
| glib | 2.90.2 | LGPL-2.1-or-later | `libglib-2.0`, a library QEMU loads. |
| pcre2 | 10.49 | BSD-3-Clause WITH PCRE2-exception | `libpcre2-8`, without its just-in-time compiler. |
| gettext | 1.0 | LGPL-2.1-or-later | `libintl` only, from `gettext-runtime/intl`; none of the GPL gettext programs. |
| pixman | 0.46.4 | MIT | `libpixman-1`. |
| libslirp | 4.9.7 | BSD-3-Clause AND MIT | `libslirp`, the guest's user-mode network. |
| python | 3.12.16+20261124 | PSF-2.0 | The CPython interpreter and part of its standard library, as prebuilt by python-build-standalone (tag 20261124, whose build scripts and patches are under MPL-2.0 and are among the sources). Software incorporated in CPython keeps its own notices, among them HACL* under MIT terms. |
| openssl | 3.5.9 | Apache-2.0 | Built into the `python3` binary. |
| sqlite | 3.54.1 | blessing | Built into the `python3` binary; in the public domain. |
| libffi | 3.8.1 | MIT | Built into the `python3` binary. |
| xz | 5.8.4 | 0BSD | `liblzma`, built into the `python3` binary. |
| bzip2 | 1.0.8 | bzip2-1.0.6 | Built into the `python3` binary. |
| expat | 2.11.0 | MIT | Built into the `python3` binary. |
| mpdecimal | 4.0.0 | BSD-2-Clause | Built into the `python3` binary. |
| libuuid | 1.0.3 | BSD-3-Clause | Built into the `python3` binary. |

zlib, libedit, ncurses and libpanel (which the `python3` binary loads) are the ones macOS provides and are not carried.

## What a release does not carry

A build made without bundled tools (a developer build: `scripts/build-app.sh` without `WEBOS_TOOLS`) carries none of the above. It uses the QEMU, firmware, e2fsprogs tools and Python installed on the computer, under their providers' licences.

| Component | Current local use | License/provenance boundary |
|---|---|---|
| SeaVGABIOS compatibility ROM | Generated on the user's computer from the display ROM of the QEMU in use | VGA source includes LGPL version 3 notices. Distributing a generated ROM would carry the applicable source and licence obligations; none is distributed. |
| Swift/AppKit/ImageIO/CryptoKit | Apple toolchain and system frameworks | Subject to Apple SDK/framework terms. Frontend links system frameworks. |
| xorriso, lld/clang, novacom tooling | Optional development/research tools | Not runtime payloads and not bundled. Their exact source/package licenses must be reviewed if distribution scope changes. |

Whether application components form a derivative/combined work is not decided by merely running them as separate processes; obtain appropriate review before public distribution.

## Proprietary material acquired separately

webOS 1.4.5.465, 2.2.4 and 3.0.5.676 SDK disks, boot media, Luna, stock applications and original artwork are Palm/HP vendor material. Public archival availability is not proof of permission to redistribute or use under every circumstance. Users must acquire images they are entitled to use; setup verifies known SHA-256 values before extraction. The 1.4.5 profile additionally uses the separately acquired 2.2.4 SDK boot ISO. Neither source images nor generated vendor-library compatibility copies are included in the local app/DMG.

The compatibility patcher is original transformation code. It requires exact version-specific vendor hashes, a single expected path and verified instruction bytes, then writes only a generated copy. This technical constraint does not resolve all legal questions about modification, reverse engineering or vendor license terms. Those questions remain explicitly unresolved.

## Primary references

* [QEMU license overview](https://www.qemu.org/docs/master/about/license.html) and [component LICENSE file](https://gitlab.com/qemu-project/qemu/-/blob/master/LICENSE).
* [SeaVGABIOS VGA implementation notice](https://gitlab.com/qemu-project/seabios/-/blob/master/vgasrc/vgabios.c), [LGPL version 3 text](https://gitlab.com/qemu-project/seabios/-/blob/master/COPYING.LESSER), and [GPL version 3 text](https://gitlab.com/qemu-project/seabios/-/blob/master/COPYING).
* Original acquisition links and known checksums: `configs/versions.json` and `docs/IMAGE_ACQUISITION.md`.

No licence for proprietary vendor material is granted by this project.
