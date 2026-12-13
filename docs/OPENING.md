# Opening the app the first time

webOS on macOS is an **experimental project**, provided as is and without
warranty. The app is not notarized by Apple, so macOS blocks a downloaded copy
the first time. Continue only if you downloaded it from this project's
[releases page](https://github.com/HEARTU2/webOSonmac/releases) (github.com/HEARTU2/webOSonmac).

The disk image opens a window that shows these steps next to the app and the
Applications folder:

<img src="screenshots/app-dmg-window.png" alt="The disk image's window: drag Classic webOS to Applications, with the first-open steps below" width="560">

1. Drag **Classic webOS** to Applications.
2. Open it. When macOS says it cannot check the app, click **Done**. Do not move
   it to the Trash.
3. Open **System Settings > Privacy & Security** and scroll to **Security**.
4. Beside the message about Classic webOS, click **Open Anyway**. The button stays
   for about an hour after step 2.
5. Enter the name and password of an administrator of this Mac (on a standard account,
   ask whoever manages it). If macOS asks once more whether to open it, confirm.

macOS remembers this; from then on, open the app normally. On macOS 13 or 14 you
can instead Control-click the app, choose **Open**, then click **Open**.

## If it does not work

* **No Open Anyway button:** repeat step 2, then look again.
* **macOS says the app is damaged:** delete it, download again and compare the
  checksum with `SHA256SUMS.txt` on the releases page.
* Never turn Gatekeeper off.

Nothing else has to be installed: the app carries the tools it needs.

Checked on 2026-12-11 on a clean macOS 15.6.1 virtual machine, with the disk image
downloaded in Safari inside it: opening the app gave the warning "Classic webOS"
Not Opened ("Apple could not verify ... is free of malware ...") with the buttons
**Done** and **Move to Trash**; **System Settings > Privacy & Security** then
showed "Classic webOS was blocked to protect your Mac." with **Open Anyway**, which
asked for an administrator name and password, and the app opened. The macOS 13 and
14 path (Control-click, Open) was not tried. The wording of macOS warnings can
change with a macOS update. Read
[Apple's guidance and warning](https://support.apple.com/en-us/102445) before
overriding a security setting.
