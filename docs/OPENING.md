# Opening the app the first time

webOS on macOS is an **experimental project**, provided as is and without
warranty. The app is not notarized by Apple, so macOS blocks a downloaded copy
the first time. Continue only if you downloaded it from this project's
[releases page](https://github.com/HEARTU2/webOSonmac/releases).

1. Drag **Classic webOS** to Applications.
2. Open it. When macOS warns that it cannot verify the app, click **Done**. Do
   not move it to the Trash.
3. Open **System Settings → Privacy & Security** and scroll to **Security**.
4. Beside the message about Classic webOS, click **Open Anyway**. The button
   stays for about an hour after step 2.
5. Enter your login password, then confirm that you want to open it.

macOS remembers this; from then on, open the app normally. On macOS 13 or 14 you
can instead Control-click the app, choose **Open**, then click **Open**.

## If it does not work

* **No Open Anyway button:** repeat step 2, then look again.
* **macOS says the app is damaged:** delete it, download again and compare the
  checksum with `SHA256SUMS.txt` on the releases page.
* Never turn Gatekeeper off.

Version 0.1.0 also needs tools installed with [Homebrew](https://brew.sh):
`brew install qemu python e2fsprogs`.

These steps follow Apple's guidance and have not been checked on a freshly set up
Mac for this app, so the wording of macOS warnings may differ. Read
[Apple's guidance and warning](https://support.apple.com/en-us/102445) before
overriding a security setting.
