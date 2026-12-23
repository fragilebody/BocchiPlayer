---
title: Troubleshooting
description: What to do when BocchiPlayer won't open, finds nothing, or plays badly.
---

## macOS says the app is damaged or can't be opened

Run the command from [Install](/install/) and open it again:

```bash
xattr -cr /Applications/BocchiPlayer.app
```

## No torrents or streams are found

- Check that a source is added and turned on in **Settings ▸ Sources**.
- An episode that just aired may not be out yet.
- Choose **Sources ▸ Choose Torrent…** on the anime's page to see everything that was found.

## A torrent doesn't start

The number of seeders matters most. Pick one with more of them. If nothing arrives, a **Try Another Torrent** button shows up.

If no torrent ever starts, your network or VPN may block BitTorrent. The port and how peers are found are in **Settings ▸ Torrents ▸ Connection**.

## The video stutters

Open the stats with **⌘I**. If many frames are dropped, set **Video ▸ Upscaling** to **ArtCNN Fast** or **Off**. If the video keeps loading, the torrent or stream is too slow.

## An anime shows old details

Choose **View ▸ Refresh**. If that doesn't help, use **Clear Cache** in **Settings ▸ Interface**. Your history, sign-in and torrents stay.

## Report a problem

1. Choose **Help ▸ Export Diagnostics…** right after it happened, before you quit the app.
2. Choose **Help ▸ Report an Issue…**, describe what happened, and attach the zip.

The zip holds logs, your player settings and recent crash reports. Tokens and your user name are removed from it.
