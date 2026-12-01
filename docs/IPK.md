# Installing applications (IPK)

webOS packages are Debian-style `.ipk` files: a GNU `ar` archive containing
`debian-binary`, `control.tar.gz` and `data.tar.gz`. This project builds them on
the host without the HP SDK.

## 1. Build a package

```sh
python3 scripts/build-ipk.py guest/apps/hello-webos guest/build/hello-webos_1.0.0_all.ipk
```

The application directory needs at least `appinfo.json` and `icon.png`.

### Mojo (webOS 2.2) layout

```
appinfo.json
index.html                     # loads /usr/palm/frameworks/mojo/mojo.js
icon.png
sources.json                   # at the app root
app/controllers/stage-assistant.js
app/controllers/main-assistant.js
app/views/main/main-scene.html
```

`app/views/<scene>/<scene>-scene.html` is required: the framework looks for the
view under a directory named after the scene.

### Enyo layout (0.10)

```
appinfo.json
index.html                     # loads /usr/palm/frameworks/enyo/0.10/framework/enyo.js
depends.js                     # enyo.depends("app.js");
app.js                         # enyo.kind({ name: "App", ... })
```

Enyo packages install and launch. The sample now renders and accepts taps; its
`index.html` must instantiate/render the app kind, and Button handlers in this
Enyo 0.10 build use `onclick`, not `ontap` (K-14).

## 2. Deliver it to the guest

In the app, drag the `.ipk` onto the window with the developer shell enabled; this
works with the guest network blocked. By hand, boot with
`./webos devshell 2.2.4 --online` (any guest connection to your Mac needs it), then
use `10.0.2.2`, which QEMU's user-mode network maps to the Mac:

```sh
cd guest/build && python3 -m http.server 8000 --bind 127.0.0.1
```

Inside the guest (use `./webos shell 2.2.4`):

```sh
cd /tmp
wget -q -O hello.ipk http://10.0.2.2:8000/hello-webos_1.0.0_all.ipk
```

## 3. Install, register, launch

```sh
ipkg install /tmp/hello.ipk
luna-send -n 1 palm://com.palm.applicationManager/rescan '{}'
luna-send -n 1 palm://com.palm.applicationManager/launch '{"id":"io.github.heartu2.hellowebos"}'
```

A successful launch returns:

```json
{ "returnValue": true, "processId": "success" }
```

Without the `rescan`, launch returns `"... was not found"`.

## 4. Remove

```sh
ipkg remove io.github.heartu2.hellowebos
luna-send -n 1 palm://com.palm.applicationManager/rescan '{}'
```

## Notes

* Packages are installed on the guest disk and survive reboots.
* Reinstalling over a running app does not reload its WebView. Query
  `palm://com.palm.applicationManager/running`, close the matching `processId`,
  then launch it again before testing replacement files.
* JavaScript applications (Mojo/Enyo) are architecture-neutral and work on the
  x86 emulator. ARM-compiled PDK applications do not.
* Unsigned packages install because the SDK image is a developer build; do not
  assume the same on a retail device.
* `ipkg` needs explicit directory entries in `data.tar.gz`; `build-ipk.py`
  generates them.
