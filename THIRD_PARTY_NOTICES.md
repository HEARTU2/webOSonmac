# Third-party notices and distribution boundaries

Updated 2026-11-30. This is an independent preservation project. The application is a frontend for separately acquired SDK images; it does not emulate complete physical Palm/HP hardware. Palm, HP, LG, webOS and device names belong to their respective rights holders; no endorsement is claimed.

## Distributed project material

This repository holds original project Swift, Python, shell and C source, and two small sample applications. It contains no vendor SDK images, boot media, display ROMs, patched vendor plugins or built binaries. The build compiles the freestanding guest input helpers from the included source and places them, with that source, in the application bundle. The project's own source code and documentation are licensed under GPL-3.0-only (see `LICENSE`), copyright 2026 HEARTU2.

The preload shim (`guest/touchshim.c`) is loaded into a proprietary vendor process inside the guest. As the copyright holder, the project grants an explicit additional permission under GPL-3.0 section 7: you may load, link and run this shim with the proprietary webOS `hidd` process for the purpose of using the emulator, and distribute the shim for that purpose, without the shim's GPL licence extending to that proprietary program. This permission does not grant any rights to the vendor software itself.

## Screenshots

The pictures in `docs/screenshots/` were captured from this project running SDK emulator images. They show Palm/HP webOS interface artwork, wallpapers and application icons that belong to their respective owners, are included only to show what the software does, and are not covered by the GPL licence.

## Icon

The icon (`app/Resources/AppIcon.png`, also used by the sample applications) was supplied by the project owner on 2026-11-30; how the artwork was made is not recorded. It shows the webOS name and a tablet resembling HP's TouchPad, without HP's logo. The owner permits its distribution with this project and its sample applications; it is not offered under the GPL. It implies no endorsement.

## External dependencies

| Component | Current local use | License/provenance boundary |
|---|---|---|
| QEMU / qemu-img | Installed QEMU 11.1.3, selected/detected externally | QEMU as a whole is GPL version 2; some files/components have specific licenses. No QEMU executable or its dylibs are bundled. |
| SeaVGABIOS | Source ROM shipped with the selected QEMU; compatibility ROM generated locally | VGA source includes LGPL version 3 notices. Generated derivatives need the applicable source/license obligations assessed before redistribution. No ROM is bundled. |
| e2fsprogs debugfs/e2fsck | Installed 1.47.4, externally detected/selected | Components use GPL/LGPL and other notices; inspect the exact distribution if ever bundled. Not bundled here. |
| Python | External Python 3 stdlib runtime | Python/PSF and bundled-component notices apply to its distribution. Not bundled. |
| Swift/AppKit/ImageIO/CryptoKit | Apple toolchain and system frameworks | Subject to Apple SDK/framework terms. Frontend links system frameworks. |
| xorriso, lld/clang, novacom tooling | Optional development/research tools | Not runtime payloads and not bundled. Their exact source/package licenses must be reviewed if distribution scope changes. |

Copying a Homebrew QEMU executable alone is insufficient: the inspected binary refers to external Homebrew dylibs. A future bundled QEMU must include all required runtime libraries/firmware and satisfy each component's notices and corresponding-source obligations. Whether application components form a derivative/combined work is not decided by merely running them as separate processes; obtain appropriate review before public distribution.

## Proprietary material acquired separately

webOS 1.4.5.465, 2.2.4 and 3.0.5.676 SDK disks, boot media, Luna, stock applications and original artwork are Palm/HP vendor material. Public archival availability is not proof of permission to redistribute or use under every circumstance. Users must acquire images they are entitled to use; setup verifies known SHA-256 values before extraction. The 1.4.5 profile additionally uses the separately acquired 2.2.4 SDK boot ISO. Neither source images nor generated vendor-library compatibility copies are included in the local app/DMG.

The compatibility patcher is original transformation code. It requires exact version-specific vendor hashes, a single expected path and verified instruction bytes, then writes only a generated copy. This technical constraint does not resolve all legal questions about modification, reverse engineering or vendor license terms. Those questions remain explicitly unresolved.

## Primary references

* [QEMU license overview](https://www.qemu.org/docs/master/about/license.html) and [component LICENSE file](https://gitlab.com/qemu-project/qemu/-/blob/master/LICENSE).
* [SeaVGABIOS VGA implementation notice](https://gitlab.com/qemu-project/seabios/-/blob/master/vgasrc/vgabios.c), [LGPL version 3 text](https://gitlab.com/qemu-project/seabios/-/blob/master/COPYING.LESSER), and [GPL version 3 text](https://gitlab.com/qemu-project/seabios/-/blob/master/COPYING).
* Original acquisition links and known checksums: `configs/versions.json` and `docs/IMAGE_ACQUISITION.md`.

No licence for proprietary vendor material is granted by this project.
