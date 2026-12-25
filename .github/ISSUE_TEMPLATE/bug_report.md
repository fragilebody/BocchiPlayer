---
name: Bug report
about: Report a crash, playback issue, or UI bug in BocchiPlayer
title: "[Bug] "
labels: bug
---

## Environment
- **BocchiPlayer version:**
- **macOS version:** (e.g. macOS 15.4 / 26.2 / 27.2)
- **Mac model / chip:** (e.g. MacBook Pro M2 Pro)
- **Upscaler setting:** (Off / ArtCNN Quality / ArtCNN Fast / Tomori Quality / Tomori Fast)

## What happened?
A clear description of the bug.

## Steps to reproduce
1.
2.
3.

## Expected behavior
What you expected to happen.

## Logs / Screenshots (optional)
In BocchiPlayer, choose **Help ▸ Export Diagnostics…** and drag the zip into this box. It holds the
current run's logs, your player settings and recent crash reports, with tokens and your user name removed.

Or capture recent logs in Terminal with:
```bash
/usr/bin/log show --predicate 'process == "BocchiPlayer"' --last 5m
```
