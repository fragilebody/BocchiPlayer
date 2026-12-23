---
title: Install
description: Download BocchiPlayer, open it for the first time, and keep it up to date.
---

You need a Mac with **Apple silicon** and **macOS 15 (Sequoia)** or later.

1. Download the latest `.dmg` from <a href="https://github.com/fragilebody/BocchiPlayer/releases/latest" target="_blank" rel="noopener">GitHub</a>.
2. Open it and drag **BocchiPlayer** into **Applications**.
3. Open Terminal and run:

   ```bash
   xattr -cr /Applications/BocchiPlayer.app
   ```

4. Open BocchiPlayer from Applications.

## Why the Terminal command?

macOS blocks apps from the internet that Apple hasn't notarized. Notarizing needs a paid Apple Developer account, which BocchiPlayer doesn't have. The command removes the mark macOS puts on downloaded files, for this app only.

To check your download first, compare it with the `.sha256` file next to it on the release page:

```bash
shasum -a 256 ~/Downloads/BocchiPlayer-*.dmg
```

## Updates

BocchiPlayer looks for new versions by itself and asks before it installs one. To look right away, choose **BocchiPlayer ▸ Check for Updates…**. You can turn the automatic check off in **Settings ▸ General**.
