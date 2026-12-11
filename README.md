# Sweeply

A small, free cleanup app that lives in your Mac's menu bar.

- **Cache Crusher** finds app caches, old logs, Trash, and Xcode, Simulator and npm leftovers, and shows how much space each one takes.
- **Drive Diver** draws your whole disk as rings, so you can see what's big and click into it.
- **RAM Rinse** shows what's using your memory and lets you quit heavy apps.
- **Launch Lineup** shows what launches with your Mac.

<!-- Screenshots: add images to docs/ and link them here, e.g. ![Drive Diver](docs/drive-diver.png) -->

## Your data stays on your Mac

Sweeply runs entirely on your Mac and never sends your data anywhere. It has no account, ads, tracking or update checks, and its code makes no internet connections at all. What it finds on your disk is only shown to you.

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

## What it deletes, and what it doesn't

- **It asks first.** Cache Crusher lists each category and its size, and nothing is removed until you confirm.
- **Cache Crusher deletes permanently.** Caches, logs and developer leftovers don't go to the Trash, and the Trash category empties your Trash. Every category it finds is ticked to start with, so untick anything you want to keep.
- **Old Downloads are off by default.** If you turn them on, they're moved to the Trash, not deleted.
- **Drive Diver only moves things to the Trash**, after asking, and only from inside your home folder. It won't touch your passwords, mail, messages, Safari or iCloud data.
- **Clearing Time Machine snapshots can't be undone.** It only affects the local copies on your Mac, not your backup disk, and it asks first.

Full Disk Access lets Sweeply read protected folders so it can measure them. Nothing it reads leaves your Mac. It works without it, but the map will have gaps and the Trash may show as locked.

## Build from source

You need Apple's Command Line Tools (`xcode-select --install`). Full Xcode isn't required.

```bash
git clone https://github.com/rosho92/Sweeply.git
cd Sweeply
bash build.sh
open Sweeply.app
```

macOS treats each unsigned rebuild as a new app, so it forgets Full Disk Access. To avoid that, run `bash make-signing-cert.sh` once before building. It creates a signing certificate that stays on your Mac.

## License

[MIT](LICENSE)
