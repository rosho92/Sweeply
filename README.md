<p align="center">
  <img src="docs/header.svg" alt="Sweeply: see what's filling your Mac, and clear it out." width="100%">
</p>

<p align="center">
  A free cleanup app that lives in your Mac's menu bar.<br>
  Open source, nothing to sign up for, and your data never leaves your Mac.
</p>

<p align="center">
  <a href="https://github.com/rosho92/Sweeply/releases/latest"><img src="docs/download.svg" alt="Download Sweeply" height="48"></a>
</p>

<p align="center">
  macOS 13 or later · Apple silicon and Intel · <a href="#install">How to install</a>
</p>

<p align="center">
  <img src="docs/main-panel.png" alt="Sweeply's main panel, with free disk space, junk, Trash, memory, startup items and the busiest apps" width="640">
</p>

## Drive Diver: see where your space went

Your whole disk, drawn as rings. The bigger the slice, the more space it takes. Click a slice to look inside, and move what you don't need to the Trash.

<p align="center">
  <img src="docs/drive-diver.png" alt="Drive Diver showing a whole disk as colored rings, with a list of folders and their sizes" width="820">
</p>

<table>
<tr>
<td width="50%" valign="top">

## Cache Crusher

Finds app caches, old logs, Trash, and Xcode, Simulator and npm leftovers. You see how much space each one takes, and nothing goes until you confirm.

<img src="docs/cache-crusher.png" alt="Cache Crusher listing app caches, logs, Trash and developer leftovers with checkboxes">

</td>
<td width="50%" valign="top">

## RAM Rinse

Shows how your memory is being used and which apps use the most. Quit a heavy one with a click.

<img src="docs/ram-rinse.png" alt="RAM Rinse showing memory in use, memory pressure and the apps using the most memory">

</td>
</tr>
</table>

**Launch Lineup**, in the main panel, shows what starts with your Mac and takes you to the setting to change it.

<sub>Some app names in these screenshots are covered for privacy.</sub>

## Your data stays on your Mac

Sweeply runs entirely on your Mac and never sends your data anywhere. It has no account, ads or tracking. What it finds on your disk is only shown to you.

It makes one internet connection: once a day it asks GitHub for the number of the latest Sweeply release, so it can tell you when there's a new one. Nothing about you, your Mac or your files is in that request, though GitHub sees your IP address, as any website does. To stop it, turn off **Check for Updates Automatically** in the gear menu.

If Drive Diver saves your last map so it can open faster, that file stays on your Mac too. It's in `~/Library/Application Support/Sweeply/`, it includes file and folder names, and you can delete it any time.

You don't have to take that on trust: all the code is [here to read](Sources/Sweeply).

## Install

You need macOS 13 (Ventura) or later, on Apple silicon or Intel. You don't need Terminal.

1. Download **Sweeply.zip** from the [latest release](https://github.com/rosho92/Sweeply/releases/latest) and double-click it to unpack it.
2. Drag **Sweeply** into your **Applications** folder.
3. Open Sweeply. macOS will block it the first time, because Sweeply is free and isn't notarized by Apple. Close that message.
4. Go to **System Settings > Privacy & Security**, scroll down to **Security**, and click **Open Anyway** next to the message about Sweeply. Confirm, and enter your password if asked. The button is only there for about an hour after you try to open the app, so if it's missing, open Sweeply again first.
5. Sweeply asks for **Full Disk Access**. Click **Open Settings** and switch Sweeply on. If it isn't in the list, click **+** and pick it from Applications. If macOS offers to quit and reopen Sweeply, accept.

You only do this once. On macOS 14 and earlier, you can also Control-click Sweeply and choose **Open** in place of step 4.

Only override this warning for apps you trust. If you'd rather not, you can read the code here and [build it yourself](#build-from-source).

**Can't find it?** Sweeply has no Dock icon. Look for the sparkles icon in the menu bar. On a MacBook with a notch, a crowded menu bar can hide it. If it isn't running, open it again from Applications.

## Update

When there's a new version, a **Get** button with its number appears at the bottom of Sweeply's panel. You can also look any time with **Check for Updates…** in the gear menu. Sweeply never downloads or installs anything by itself.

1. Click **Get** and download **Sweeply.zip** from the page that opens.
2. Quit Sweeply from its gear menu.
3. Unpack the zip and drag the new **Sweeply** into **Applications**, replacing the old one. macOS may ask you to click **Open Anyway** again.

Versions 0.3 and earlier don't check for updates, so get the next one from the [latest release](https://github.com/rosho92/Sweeply/releases/latest).

## What it deletes, and what it doesn't

- **It asks first.** Cache Crusher lists each category and its size, and nothing is removed until you confirm.
- **Cache Crusher deletes permanently.** Caches, logs and developer leftovers don't go to the Trash, and the Trash category empties your Trash. Every category it finds is ticked to start with, so untick anything you want to keep.
- **Old Downloads are off by default.** If you turn them on, they're moved to the Trash, not deleted.
- **Drive Diver only moves things to the Trash**, after asking, and only from inside your home folder. It won't touch your passwords, mail, messages, Safari or iCloud data.
- **Clearing Time Machine snapshots can't be undone.** It only affects the local copies on your Mac, not your backup disk, and it asks first.

Full Disk Access lets Sweeply read protected folders so it can measure them. Nothing it reads leaves your Mac. It works without it, but the map will have gaps and the Trash may show as locked.

## Build from source

You need Apple's Command Line Tools (`xcode-select --install`). Full Xcode isn't required.

> [!IMPORTANT]
> **Run `bash make-signing-cert.sh` once before you build.** macOS treats each unsigned rebuild as a new app, so it forgets Full Disk Access. This script avoids that by creating a signing certificate that stays on your Mac. macOS will ask for your password.
>
> You don't need this if you downloaded Sweeply from the releases page.

```bash
git clone https://github.com/rosho92/Sweeply.git
cd Sweeply
bash make-signing-cert.sh   # only needed once
bash build.sh
open Sweeply.app
```

## License

[MIT](LICENSE)
