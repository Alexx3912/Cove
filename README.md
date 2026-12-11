<p align="center"><img src="docs/icon.png" width="128" alt="Cove icon"></p>

<h1 align="center">Cove</h1>

Cove runs a second, completely separate macOS in a window on your Mac. One button downloads macOS from Apple and sets it up.

## Download

1. Download **Cove.dmg** from the [latest release](../../releases/latest).
2. Open it and drag **Cove** onto your Desktop.
3. Open Cove and click **Download and Install macOS**.

## "Cove can't be opened"

macOS shows this warning for any app downloaded from the internet that isn't from the App Store. To open Cove anyway, open the **Terminal** app, paste this line and press Return:

```bash
xattr -d com.apple.quarantine ~/Desktop/Cove.app
```

Now Cove opens with a normal double-click. (If you put Cove somewhere other than the Desktop, change the path to match.)

Needs an Apple Silicon Mac (M1 or newer), macOS 14 or newer, and about 70 GB free.
