# Image acquisition and verification

The guest operating system is proprietary HP/Palm software. Nothing in this
repository redistributes it. Downloading it gives you **no rights** to it:
continue only if you are entitled to use it. The app and the command line fetch
an image only after you have seen where it comes from and agreed, and verify its
checksum before use. The links are third-party hosts, not HP, Palm or LG
services, and they do not grant rights to the vendor software.

## 0. Where the three images come from

| Version | Host | Size |
|---|---|---|
| 2.2.4 | `github.com` (the independent webOS Archive project's release) | 228,619,776 bytes |
| 3.0.5 | `github.com` (the same project's release) | 230,302,720 bytes |
| 1.4.5 | `app.box.com` (a public share that project listed) | 164,460,248 bytes |

A link may redirect to the storage servers of those hosts; every redirect must
also be HTTPS. Nothing else is contacted. Third-party links can disappear or
change without notice. If one does, nothing is installed and you can still
import a file you already have (section 2, or **Import SDK Archive…** in the
app).

## In the app

**New Device…** has everything on one window. **Download Images…** shows where each
file comes from and how big it is, and fetches nothing until you agree;
**Import SDK Archive…** uses a file you already have; **Image Sources…** shows
the link each image comes from (the checksums are in this document); **Delete Downloaded Files…** removes the downloaded archives
again.

<img src="screenshots/app-new-device-window.png" alt="The New Device window with Import SDK Archive, Download Images, Image Sources, Delete Downloaded Files and Dependencies" width="460">

The guided setup that opens at the first launch has the same step. While a
download runs, only **Cancel Download** is available; Cancel keeps the partial file
so the next try resumes it.

<img src="screenshots/app-guide-get-files.png" alt="Guide me: Get the webOS files, with Import SDK Archive and Download Images" width="420">
<img src="screenshots/app-download-running.png" alt="A download is running: Cancel Download is the only way to go back" width="420">

The same steps from the command line:

## 1. Automated (all three versions)

```sh
./webos setup 2.2.4
./webos setup 3.0.5
```

This:

1. prints, for each file still needed, its version, size and host, then the
   notice that the files are proprietary Palm/HP software hosted by third
   parties, that downloading gives you no rights to them, and that you should
   continue only if you are entitled to use them, and asks `Download? [y/N]`
   (`--yes` answers it; without a terminal and without `--yes` nothing is
   downloaded). Choosing 1.4.5 also needs the 2.2.4 image; both are fetched under
   that one answer, 2.2.4 first;
2. downloads the archives listed in `configs/versions.json` over HTTPS with
   progress, automatic retries (up to three tries in all, waiting 2 seconds and then 4 seconds between them), a free-space check
   first and never more bytes than the file should have; an interrupted download
   is kept as `<name>.partial` and **resumes** the next time. If the app that
   started the download is force-quit or crashes, the downloader notices within
   about a second, stops and keeps the `.partial` the same way, so no download is
   left running on its own;
3. verifies the version's **SHA-256** and size before the file is used (a file that
   does not match is discarded and nothing is installed);
4. extracts the archive, keeps the original VMDK and boot ISO under
   `images/work/extract-<tag>/`;
5. converts the VMDK to `images/work/webos<tag>-base.qcow2` (the immutable
   golden base);
6. copies it to `images/work/webos<tag>.qcow2` (the mutable working disk).

The verified archive stays in `images/original/` and is reused, never fetched a
second time. The expected SHA-256 for 1.4.5 is
`43ee680bf6859664070143769853574bc52cf980d5392828137ab80c31c55fbe`. If you would
rather supply the file yourself, place it at
`images/original/SDK 1.4.5.465.vmdk.zip` (or choose **Import SDK Archive…** in
the app); setup then asks nothing.

In the app, **Download Images…** in the New Device window shows the same notice
(`Download webOS images?`) with one line per image, and downloads only after you
choose **Download**. **Cancel Download** stops it and keeps what was received. If
a download fails, the message says what happened and offers **Retry**,
**Import SDK Archive…** or **Close**, and **Copy Details** copies the technical
details. **Delete Downloaded Files…** removes the archives and unfinished
downloads from the app's `images/original` folder after asking `Delete
downloaded webOS files? Your devices are not affected.` It never touches a
device, a template or any file outside that folder. The command line equivalent
is the app's own downloader: `image_download.py clear --root DIR`.

The welcome screen's **Guide me** path uses the same download and the same notice.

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
| 2.2.4 (Pre 3, 480x800) | Community archive (`github.com`) | Release `2.2.4` of `webOSArchive/webos-emulator` |
| 3.0.5.676 (TouchPad, 1024x768) | Community archive (`github.com`) | Release `3.0.5` of the same repository |
| 1.4.5.465 (original Pre, 320x480) | Third-party public share (`app.box.com`), or import | Downloaded after consent like the others, or import a file you are entitled to use. The ZIP SHA-256 is in `configs/versions.json`. The archive has no GRUB stage 2, so the profile reuses the 2.2.4 boot ISO; setup fetches and prepares 2.2.4 first under the same consent. |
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
