# Security and privacy

## Trust model

The webOS guest is an obsolete, unpatched operating system and is treated as
untrusted. Its kernel, services, browser and network stack may be vulnerable.
Do not enter personal credentials, private keys or sensitive documents into it.
Do not expose its services beyond loopback.

The native frontend and host CLI are trusted project code. Vendor guest binaries
are not redistributed and are patched only in disposable overlay images.

A release app carries the tools it runs (QEMU, Python, `debugfs`/`e2fsck` and the
libraries they load) in its bundle. QEMU, e2fsprogs and their libraries are built
from source archives pinned by SHA-256; Python is a pinned prebuilt
python-build-standalone binary, with its source archive. All are attached to the
release, each with its licence. The app runs those and not the
copies on your Mac. A tools or firmware folder you choose yourself in the app is
run instead of them: choose one only if you trust it, and use **Use Built-in
Tools** to go back. An app built from a checkout without the bundled tools runs the
tools installed on your Mac.

## Defaults

| Control | Default | Notes |
|---|---|---|
| Host QEMU window | None | QEMU runs headless; the AppKit app is the only UI |
| WTP touch | Private Unix socket | Pointer records only; no command/file interface |
| VNC/RFB | Private Unix socket | CLI only: `--vnc-tcp` serves `127.0.0.1:5901` with no password |
| QMP | Private Unix socket | Controls the machine |
| Developer root shell | **Off in the native app** | Opt-in checkbox/Preferences; private Unix socket |
| Host SSH/Luna/legacy forwards | **Off in the native app** | Opt-in; loopback only |
| Guest network | **Off** | QEMU `restrict=on`; app preference or CLI `--online` turns it on; touch and host forwards work either way |
| Native app telemetry | None | No analytics, ads or tracking. The only network requests are the image downloads (made after you agree) and the update check, both listed under Network requests; the update check can be switched off |
| macOS Gatekeeper/SIP | Unchanged | No protections are disabled |

Private sockets live in `/tmp/classic-webos-<user id>/<device>/`, a folder only
its owner can open. Other user accounts and web pages cannot reach them.
**Programs running as you can.** The developer shell has no authentication (the
SDK image's root account is passwordless by design), so it stays disabled until
explicitly enabled and is intended for local development only.

The two optional forwards, in the Advanced section, are ordinary TCP ports on
`127.0.0.1`, both off by default: **SSH** (5522 to the guest's port 22) and
**Developer ports** (5511 and 5512 to the Luna service bus, 5858 the debugger, 9991 the
inspector, 5580 HTTP). While one is on, any account on this Mac can connect to its
ports, and so can a web page open in a browser on this Mac, which can send HTTP
requests to loopback (cross-protocol and DNS-rebinding attempts). The guest runs
these services as root and none of them asks who is connecting. Turn them on only
while you use them; the command line has the same two choices (`--host-forwards`,
`--debug-forwards`).

## Verified offline behavior

Unless the network is turned on (`--online` in the CLI, or clearing “Offline
guest network” in the app), QEMU adds `restrict=on`; WTP touch works either way.
The setting is the same for every webOS version, but the live check that a guest
cannot reach the host (a guest `wget` to the host, expected to fail) did not work
on 1.4.5: its `wget` rejects one of the options used, so it fails whether or not
the network is blocked. Blocking was therefore not verified from inside a 1.4.5
guest (K-31).

This blocks guest-initiated traffic. It is not a sandbox against a compromised
host, and it does not make the obsolete guest safe to browse the internet.

## Network requests

The app and `./webos setup` make these requests, and only these:

* **Image downloads** from `github.com` (2.2.4 and 3.0.5) and `app.box.com`
  (1.4.5), and from the storage servers those hosts redirect to. They happen only
  after you have seen each file's size and host and agreed, and only for the
  images you chose. A request carries the host, a fixed program name, `Accept`,
  `Connection` and, when resuming, `Range`: no cookies, no account, no identifier
  and nothing about your Mac or your devices. Every address, including each
  redirect, must be HTTPS with a certificate verified against the system certificate
  file (not the Keychain: a root added only there is not trusted); no more bytes than the
  expected size are accepted; the SHA-256 is checked before the file is used.
  Cancel or quit stops it, and a partial file is kept to resume.
* **Update check** at `api.github.com`, when the app opens (including the first
  launch, before the welcome screen and its checkbox appear) and when you choose
  **Check for Updates…** in the app menu. It is one request,
  `GET /repos/HEARTU2/webOSonmac/releases`, to learn whether a newer release exists.
  It carries the method, the path, the host, `Accept: application/vnd.github+json`
  and the user agent `webOSonmac`, plus fixed words for `Accept-Language` (`en`),
  `Accept-Encoding` (`identity`) and `Connection`. The system's own user agent and
  language list, which would describe your Mac, are not sent. No cookies, no cache
  validators, no account, no identifier, nothing about your Mac, its software, your
  devices or your use of the app. As with any web request, GitHub sees your
  network address. The connection must be HTTPS with a verified certificate, the
  answer is read for at most 5 seconds and 1 MB, only a plain success reply is
  used, and a redirect is followed only to the same host over HTTPS. If a newer
  release exists the app shows a notice with its version, **View release**
  (opens the release page in your browser when you click it) and **Skip this
  version**. **Nothing is downloaded or installed by the app.** Errors at launch
  are ignored silently; the menu command reports them. It is on by default and
  switched off by the checkbox on the welcome screen or in Preferences; the
  menu command always asks, because you chose it. There is no check in the
  command-line modes, in tests (when `WEBOS_DATA_ROOT` is set) or in a build with
  no version number. Version 0.1.0 does not check, so it cannot tell you about
  0.2.0.

Nothing else is sent anywhere. The guest has no network unless you allow it.

## Image and file handling

* Vendor images are downloaded only from the documented archive URLs, after you
  agree, and checked against SHA-256 before use (see Network requests).
* OVA/ZIP extraction rejects path traversal, symlinks and non-file tar members.
* Images, overlays, snapshots and keys are git-ignored.
* Proprietary images and patched vendor binaries are never included in Git or
  the app DMG.
* IPK installation serves the one chosen file on a private Unix socket for the
  length of the install; the guest fetches it through a QEMU forward and installs
  it with `ipkg`. Packages are not executed on the host. While the developer shell
  is enabled the guest can connect to that forward at any time, but nothing
  answers outside an install.
* Guest command execution is only available through the opt-in developer shell.

## Process isolation

The native app owns exactly one QEMU child per profile and stops it through QMP
or by that child PID. It never uses a blanket `pkill`; unrelated QEMU processes
are never enumerated for termination.

## Known residual risks

1. The guest is obsolete and must not be used with sensitive data.
2. If the developer shell is enabled, any program running as the same user has
   unauthenticated root inside the guest. The setting is remembered. Dropping a
   package onto the window asks to turn the shell on and restart the device; if
   that restart then fails, the shell stays switched on (K-35). Check **Advanced**.
3. The app carries other projects' tools under their own licences, and derived
   display ROMs are made on your Mac; see `THIRD_PARTY_NOTICES.md`. A flaw in one
   of those tools is fixed by a new release of this app, not by updating them on
   your Mac.
4. The native app is ad-hoc signed, not notarized, and has no hardened-runtime
   distribution claims.
5. A complete local IPC/port threat-model review against a compromised host
   process is not complete.

There is no telemetry or remote reporting. The update check asks a question and
reports nothing about you.

## Reporting a problem

Report security problems privately through GitHub: open the repository's
**Security** tab and choose **Report a vulnerability**. Please do not describe
them in a public issue.
