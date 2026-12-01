# Security and privacy

## Trust model

The webOS guest is an obsolete, unpatched operating system and is treated as
untrusted. Its kernel, services, browser and network stack may be vulnerable.
Do not enter personal credentials, private keys or sensitive documents into it.
Do not expose its services beyond loopback.

The native frontend and host CLI are trusted project code. Vendor guest binaries
are not redistributed and are patched only in disposable overlay images.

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
| Native app telemetry | None | No analytics, ads, tracking or remote calls |
| macOS Gatekeeper/SIP | Unchanged | No protections are disabled |

Private sockets live in `/tmp/classic-webos-<user id>/<device>/`, a folder only
its owner can open. Other user accounts and web pages cannot reach them.
**Programs running as you can.** The developer shell has no authentication (the
SDK image's root account is passwordless by design), so it stays disabled until
explicitly enabled and is intended for local development only.

The optional SSH, Luna and legacy forwards are ordinary TCP ports on
`127.0.0.1`: any account on this Mac can connect to them while they are enabled.

## Verified offline behavior

Unless the network is turned on (`--online` in the CLI, or clearing “Offline
guest network” in the app), QEMU adds `restrict=on`. In the 1.4.5 test, WTP touch still opened the Launcher, while a
guest `wget` to the host failed with exit 1.

This blocks guest-initiated traffic. It is not a sandbox against a compromised
host, and it does not make the obsolete guest safe to browse the internet.

## Image and file handling

* Vendor images are downloaded only from documented archive URLs and checked
  against SHA-256 before extraction.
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
   unauthenticated root inside the guest.
3. QEMU and derived ROMs are external dependencies; see
   `THIRD_PARTY_NOTICES.md`.
4. The native app is ad-hoc signed, not notarized, and has no hardened-runtime
   distribution claims.
5. A complete local IPC/port threat-model review against a compromised host
   process is not complete.

There is no telemetry or remote reporting.

## Reporting a problem

Report security problems privately through GitHub: open the repository's
**Security** tab and choose **Report a vulnerability**. Please do not describe
them in a public issue.
