<p align="center"><img src="docs/icon.png" width="128" alt="Cove icon"></p>

<h1 align="center">Cove</h1>

<p align="center">A second, completely separate macOS in a window on your Mac. One button downloads macOS from Apple and sets it up.</p>

## Download

1. Download **Cove.dmg** from the [latest release](../../releases/latest).
2. Open it and drag **Cove** into Applications.
3. Open Cove and click **Download and Install macOS**.

The first time, macOS may say Cove can't be opened, because it isn't from the App Store. Go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. You only need to do this once.

## What you need

- A Mac with Apple Silicon (M1 or newer). Intel Macs aren't supported.
- macOS 14 Sonoma or newer.
- About 70 GB of free disk space. The macOS download is about 25 GB and is removed once it's installed.

## What you can do

- Start and stop the second macOS. It runs in its own window and has its own accounts, apps and files.
- Change how many CPUs, how much memory and how much disk it gets.
- Clone it, or export it as a `.cove` file to hand to someone else, for example on a USB stick.

Cove has no accounts and no tracking. It only connects to Apple to download macOS.

## Build it yourself

Needs the Swift 6 toolchain (Xcode or the command-line tools).

```bash
swift test
scripts/build.sh        # makes dist/Cove.app and dist/Cove.dmg
```
