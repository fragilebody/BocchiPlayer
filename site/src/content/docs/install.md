---
title: Install
description: Install BocchiPlayer on your Mac, iPhone or iPad, and keep it up to date.
---

## On a Mac

You need a Mac with **Apple silicon** and **macOS 15 (Sequoia)** or later.

1. Download the latest `.dmg` from <a href="https://github.com/fragilebody/BocchiPlayer/releases/latest" target="_blank" rel="noopener">GitHub</a>.
2. Open it and drag **BocchiPlayer** into **Applications**.
3. Open Terminal and run:

   ```bash
   xattr -cr /Applications/BocchiPlayer.app
   ```

4. Open BocchiPlayer from Applications.

### Why the Terminal command?

macOS blocks apps from the internet that Apple hasn't notarized. Notarizing needs a paid Apple Developer account, which BocchiPlayer doesn't have. The command removes the mark macOS puts on downloaded files, for this app only.

To check your download first, compare it with the `.sha256` file next to it on the release page:

```bash
shasum -a 256 ~/Downloads/BocchiPlayer-*.dmg
```

## On an iPhone or iPad

You need **iOS 27** or **iPadOS 27**. Download the latest `.ipa` from <a href="https://github.com/fragilebody/BocchiPlayer/releases/latest" target="_blank" rel="noopener">GitHub</a>. It needs to be sideloaded.

Upscaling is only in the Mac app.

## Updates

On an iPhone or iPad, install the newer `.ipa` the same way. The Mac app does it by itself: it looks for new versions and asks before it installs one. To look right away, choose **BocchiPlayer ▸ Check for Updates…**. You can turn the automatic check off in **Settings ▸ General**.
