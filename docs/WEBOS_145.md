# webOS 1.4.5 (Palm Pre class)

## Status: supported locally

Genuine Palm webOS **1.4.5.465** runs under QEMU x86 TCG at **320×480**, with
the original Pre Launcher, first-launch notification behavior, app grid, Web
app, card view, touch and authentic upward-flick dismissal.

This is a different SDK image and binary generation from 2.2.4/3.0.5. It must
not inherit their vendor-library instruction patches.

## Archive and integrity

| Item | Value |
|---|---|
| Preserved source | Independent webOS Archive community project; the copy the app downloads is a public share on `app.box.com` |
| File | `SDK 1.4.5.465.vmdk.zip` |
| Size | 164,460,248 bytes |
| SHA-256 | `43ee680bf6859664070143769853574bc52cf980d5392828137ab80c31c55fbe` |
| Disk | `nova-cust-image-sdk1457.vmdk`, 800 MiB virtual |
| Guest kernel | Linux 2.6.26, `/boot/bzImage-2.6.26` |

The app and `./webos setup 1.4.5` can download this archive from a public share
on `app.box.com` (it may redirect to that host's storage servers) after you have
seen the size and host and agreed. They say that the files are proprietary
Palm/HP software hosted by a third party, that downloading gives you no rights to
them, and that you should continue only if you are entitled to use them. The
SHA-256 above is checked before the file is used. A third-party link can
disappear; if it does, nothing is installed and you can obtain an archive you
are entitled to use, place it at `images/original/SDK 1.4.5.465.vmdk.zip` (or
choose Import SDK Archive… in the app), and verify the SHA-256 above.

The archive contains only the data disk. Its MBR has GRUB stage 1 but the image
contains no `/boot/grub` stage-2 files, so it does **not** self-boot. The profile
reuses the original webOS 2.2.4 SDK GRUB boot ISO as a host-side boot shim. The
2.2.4 image is therefore needed too: choosing 1.4.5 downloads both under one
consent, preparing 2.2.4 first.

This dependency is documented rather than hidden or replaced with a new
bootloader. Both original images remain local and proprietary; neither is
redistributed.

## Virtual hardware

| Component | Configuration |
|---|---|
| Machine / CPU | QEMU `pc`, `qemu32`, 1 vCPU, 512 MiB |
| Disk | IDE qcow2 converted from the archived VMDK |
| Boot | shared SDK GRUB ISO, `-boot order=dc` |
| Video | `stdvga` + SeaVGABIOS mode 0x160 patched to 320×480×32 |
| Network | PCnet32, QEMU user net |
| Audio device | AC'97 (host audio was blocked with Homebrew's QEMU build and is unverified with the QEMU the app carries, K-10, K-34) |
| USB tablet | omitted; 1.4.5 touch remains on the WTP/virtual-device path |

## Input compatibility

The 1.4.5 `libhidtouchpanel.so` is smaller and ABI-different from 2.2.4. It
already contains BTN_LEFT handling and opens `/dev/input/event3` rather than
`keypad0`/the 2.x node. The overlay therefore applies **one** reversible change:
replace that path with `/dev/touchpanel`, NUL-padded to the same length.
**No instruction patches are applied to 1.4.5.**

Reusable project components:

* WTP/1 `webos-touchd` on guest `tcp/2324`, reached through a private host socket
* generic uinput device and `/dev/vboxadd` ioctl shim
* hidd setup before exec
* same touch transport, snapshot-resume reconnect fix, and 320×480 geometry

Verified:

* Launcher open and close by touch, and a Web app opened from its icon
* Clock card view and upward-flick dismissal
* Package installation and taps in the installed app
* Quick Save and Quick Resume

A mouse click in the app window opened the Launcher on 2026-11-29 (see K-26 in
`KNOWN_ISSUES.md`).

## Commands

```sh
./webos setup 2.2.4              # provides the shared SDK boot ISO (1.4.5 setup does this too)
./webos setup 1.4.5              # verify/download/extract/convert the archive
./webos devshell 1.4.5           # build the version-specific overlay and run
./webos touch-info 1.4.5
./webos tap 1.4.5 285 445        # Launcher
./webos screenshot 1.4.5 shot.png
./webos quick-save 1.4.5
./webos quick-resume 1.4.5       # validates compatibility metadata first
```

## Other archived versions

The same archived page exposes 1.3.5, 1.4.0, 1.4.1, 2.1.0 and 2.2.0 shares.
Their downloads are still live, but they are **not implemented or tested**.
Each will need its own exact boot medium, ROM geometry, touchpanel ABI, and
guest tooling verification. No existing 2.x patches may be assumed valid.
