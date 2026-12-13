# Guest access and developer channels

The webOS SDK image was built for developers, so it already contains the
authentic tooling. This page records what works, what does not, and why.

## Channels present in the image

| Channel | Where | Configured by |
|---|---|---|
| novacomd (TCP) | `/sbin/novacomd --connect-ip 10.0.2.2` | `/etc/event.d/novacomd` |
| dropbear SSH | `/usr/sbin/dropbear -F`, port 22 | `/etc/event.d/dropbear` |
| Luna service bus | ports 4411 (public) / 4412 (private) | `ls-hubd_public` / `ls-hubd_private` |
| JS inspector | 9991 | LunaSysMgr |
| Node/V8 debugger | 5858 | LunaSysMgr |
| "hostmode" HTTP | 8080 | LunaSysMgr |
| On-device tools | `strace`, `gdb`, `gdbserver`, `luna-send`, `ipkg`, `novaterm`-compatible shell | image |
| Root shell on console | `root` with empty password (`/etc/passwd`) | image |

None of these is reachable from the Mac unless you enable the optional host port
forwards (SSH, and separately the developer ports: Luna bus, debugger, inspector,
HTTP) or, for the shell, the developer shell. Port forwards listen on
`127.0.0.1` only, never on the local network, but any account on this Mac and web
pages in a browser here can try them.

## novacom over TCP (the authentic SDK channel)

The guest dials **10.0.2.2**, which is both VirtualBox's and QEMU's user-net
gateway. The host side is `novacomd`, which listens on 127.0.0.1:6969 for the
in-transport.

Build it (once):

```sh
brew install libusb-compat
cd third_party
git clone --depth 1 https://github.com/webOSArchive/webOS-SDK-Redux.git
cd webOS-SDK-Redux/novacomd && make host
cd ../novacom && ./build.sh
```

Run it unprivileged (USB disabled — we only need TCP):

```sh
NOVACOMD_NO_USB=1 ./novacomd/build-novacomd/novacomd &
./novacom/build-novacom/novacom -l
```

The `NOVACOMD_NO_USB` behaviour is a **local patch** to
`novacomd/src/host/usb-linux.c`; without root the stock daemon refuses to start
at all. The patch is safe: it only skips the USB transport, which we do not use.
Suggested upstream: honour an env var or `-U` flag for TCP-only mode.

Status: TCP listener verified; the guest has not appeared in `novacom -l` yet.
Next thing to check is whether the guest's novacomd is running at all
(`ps | grep novacomd` via a probe) and whether its handshake reaches the host.

## SSH

dropbear starts on `stopped finish` and accepts connections on guest port 22
(host 5522 through the forward). A TCP connect succeeds but no SSH banner
arrives, even after 90 s. Candidates, in order of likelihood:

1. dropbear blocking on entropy at first connection (no `/dev/random` seeding in
   a freshly booted emulated system);
2. the `console output` stanza in the upstart job interacting badly with the
   absent serial console;
3. pty allocation blocked because `/dev/ptmx`/`devpts` are not mounted as
   expected under this kernel.

A probe should run `ps | grep dropbear`, `cat /proc/sys/kernel/random/entropy_avail`,
`ls -l /dev/ptmx /dev/pts`, and try `dropbear -F -E -p 2222` manually.

## Developer shell (works today)

The image contains `tcpsvd` (ucspi-tcp). `scripts/make-devshell-image.sh` builds
an **overlay copy** of the golden base with an upstart job:

```
start on started LunaSysMgr
respawn
exec /usr/bin/tcpsvd 0.0.0.0 2323 /bin/sh -i
```

Boot it with the shell enabled:

```sh
./webos devshell 2.2.4      # builds the overlay if needed, forwards the shell to a private socket
./webos shell 2.2.4         # root shell (empty root password, uid 0)
```

Why this exists: the authentic channels (dropbear, novacomd) do not attach under
this emulator configuration yet (K-02/K-03), and there is no serial console
(K-04). `tcpsvd` is already in the image, so this needs no new binaries and no
change to the pristine working image.

The guest `tcpsvd` listens on port 2323 inside the guest. QEMU connects it to a
Unix socket, `webos<tag>.shell`, in a folder only your user account can open
(`/tmp/classic-webos-<user id>/<device>/`). Nothing listens on the Mac's network.
The native app leaves the forward disabled unless the developer shell is
explicitly enabled. The shell has no password: while enabled, any program running
as you has root inside the guest. `./webos shell <version>` connects to it.

From the shell you can launch apps and inspect the system:

```
luna-send -n 1 palm://com.palm.applicationManager/launch '{"id":"com.palm.app.clock"}'
cat /proc/fb
cat /sys/class/graphics/fb0/virtual_size
dmesg | grep -i vesafb
pidof hidd; ls -l /proc/$(pidof hidd)/fd
```

## Host→guest file channel over the emulated network

QEMU's user-mode network maps `10.0.2.2` to the host's loopback, so a guest
booted with `--online` can fetch from a host HTTP server:

```sh
cd guest/build && python3 -m http.server 8000 --bind 127.0.0.1
# inside the guest:
wget -q -O /tmp/app.ipk http://10.0.2.2:8000/hello-webos_1.0.0_all.ipk
```

The app's package install does not need this: it hands the guest one file through
a private socket (see `docs/IPK.md`).

## Touch input channel

`./webos devshell 2.2.4` boots the overlay image that wires the pointer path:

```
./webos tap X Y  ->  private touch socket (guest tcp/2324)  ->  webos-touchd
                     (touch down/move/up: developer shell  ->  /tmp/touch.fifo)
   ->  uinput device  ->  hidd touchpanel plugin  ->  vboxadd ioctl (shim)
   ->  Palm touch events  ->  LunaSysMgr
```

Commands accepted on the FIFO: `tap x y`, `down x y`, `move x y`, `up`,
`drag x1 y1 x2 y2 steps`, `swipe x1 y1 x2 y2 steps`, `tapvx <0..65535>`.

## Offline channel (always works)

Because the guest writes to an ext3 disk we can read without mounting:

```sh
# stop the emulator first
python3 scripts/guest_image.py extract images/work/webos224.qcow2 /tmp/part.img
export PATH=/opt/homebrew/opt/e2fsprogs/sbin:$PATH
debugfs -R "dump /var/log/messages /tmp/messages.log" /tmp/part.img
debugfs -R "ls -l /var/log" /tmp/part.img
```

To add a file to an extracted partition, use the verified command. `debugfs`
reports success even when a write fails; this reads the file back and stops if
its contents or permissions differ. `merge` also refuses a partition that fails
a filesystem check.

```sh
python3 scripts/guest_image.py install /tmp/part.img ./job /etc/event.d/job 0100644
```

`scripts/make-probe-image.sh` uses it to install a probe that runs at boot and
stores its findings on disk, which avoids depending on a login channel.

## Installing IPKs later

Once Luna runs and a channel is up:

```
palm-install <package>.ipk          # or
novacom -t tcp run file://bin/sh -c "ipkg install /media/internal/app.ipk"
```

Packages must be architecture-neutral (Mojo/Enyo JS). ARM PDK packages cannot
run in an x86 guest.
