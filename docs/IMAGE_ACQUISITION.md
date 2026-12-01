# Image acquisition and verification

The guest operating system is proprietary HP/Palm software. Nothing in this
repository redistributes it. You must obtain the appliance yourself and verify
the checksum before use. The links below point at the independent **webOS
Archive** community project, not at an HP, Palm or LG service; they do not grant
rights to the vendor software.

## 1. Automated (2.2.4 and 3.0.5 only)

```sh
./webos setup 2.2.4
./webos setup 3.0.5
```

This:

1. downloads the OVA from the community archive release listed in
   `configs/versions.json`;
2. verifies the version's **SHA-256** and size;
3. extracts the tar, keeps the original VMDK and boot ISO under
   `images/work/extract-<tag>/`;
4. converts the VMDK to `images/work/webos<tag>-base.qcow2` (the immutable
   golden base);
5. copies it to `images/work/webos<tag>.qcow2` (the mutable working disk).

The 1.4.5 profile has **no automated download**. Obtain an archive you are
entitled to use, place it at `images/original/SDK 1.4.5.465.vmdk.zip`, and run
`./webos setup 1.4.5`. The expected SHA-256 is
`43ee680bf6859664070143769853574bc52cf980d5392828137ab80c31c55fbe`.

## 2. Manual

```sh
mkdir -p images/original
curl -L -o images/original/webOS.2.2.4.480x800.ova \
  https://github.com/webOSArchive/webos-emulator/releases/download/2.2.4/webOS.2.2.4.480x800.ova
shasum -a 256 images/original/webOS.2.2.4.480x800.ova
# must print bcd9699163b7529d47c91bbace6939c9569a2781a144f2fb4839c48b87301dc5
```

Then run `./webos setup 2.2.4` to extract and convert.

## 3. What is inside (verified 2026-11-28)

| File | Bytes | Notes |
|---|---|---|
| `webOS 2.2.4 (480x800).ovf` | 9,791 | VirtualBox machine description |
| `webOS 2.2.4 (480x800)-disk001.vmdk` | 227,945,984 | streamOptimized VMDK, 838,926,336 bytes virtual |
| `webOS 2.2.4 (480x800)-disk002.iso` | 661,504 | GRUB 1 El Torito boot ISO |

Provenance: the webOS Archive community project re-packaged HP/Palm's SDK
emulator images (originally Java JARs expanded by a VirtualBox tool) as OVA
appliances on 2023-10-01/02. The guest logs inside the image contain that
authoring session, which is independent confirmation that the image is the
vendor build and not something reconstructed.

## 4. Other versions

| Version | Source status | Notes |
|---|---|---|
| 2.2.4 (Pre 3, 480x800) | Community archive | Release `2.2.4` of `webOSArchive/webos-emulator` |
| 3.0.5.676 (TouchPad, 1024x768) | Community archive | Release `3.0.5` of the same repository |
| 1.4.5.465 (original Pre, 320x480) | **Manual import only** | Obtain an archive you are entitled to use; this project does not link to or automate that download. The ZIP SHA-256 is in `configs/versions.json`. Run `./webos setup 2.2.4` first because the archive has no GRUB stage 2 and the profile reuses the 2.2.4 boot ISO. |
| 1.3.5 / 1.4.0 / 1.4.1 | Archived shares reported | Research only; not implemented/profiled |
| 2.1.0 | Archived share reported | Research only; not implemented/profiled |
| 1.0 | Not located | Do not assume availability. |

Never apply the 2.2.4/3.0.5 vendor touchpanel instruction patches to an older
image without verifying its exact binary. See `docs/WEBOS_145.md`.

## 5. Safety

* Images are stored in git-ignored directories (`images/original`, `images/work`).
* The guest is treated as untrusted legacy software: no personal credentials are
  ever entered in it, and its services are only reachable from `127.0.0.1`
  through QEMU's user-mode networking.
* The emulator has an outdated TLS stack; do not browse the public internet from
  it. See `KNOWN_ISSUES.md` K-06.
