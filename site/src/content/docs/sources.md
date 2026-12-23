---
title: Sources
description: Add Seanime and Shiru extensions, put them in order, and choose between torrents and online streams.
---

BocchiPlayer finds episodes through extensions made for [Seanime](https://github.com/5rahim/seanime) and [Shiru](https://github.com/RockinChaos/Shiru). It comes with none, and this site doesn't list any.

:::caution
An extension is code from someone else. Only add ones you trust, and only play what you're allowed to.
:::

## Add one

1. Open **Settings ▸ Sources** and click **+**.
2. Enter its address and choose **Add**.

| Extension | Address |
|---|---|
| Seanime anime-torrent provider | Link to its `manifest.json` |
| Seanime online-streaming provider | Link to its `manifest.json` |
| Shiru extensions | `gh:user/repo`, `npm:package`, a link to the `index.json`, or a folder on your Mac |

Other kinds of Seanime extensions don't work.

## Which torrent plays

The best match goes by audio, seeders, quality and release group, then by the order of your sources. In **Settings ▸ Sources** you can:

- drag a source up to prefer it
- set the **Quality** and **Audio** you want
- list your favourite **Release groups**, in order

To pick a torrent yourself, choose **Sources ▸ Choose Torrent…** on the anime's page.

## Torrents or online streams

Set **Play episodes from** in **Settings ▸ Sources** to **Torrents** or **Online streams**. For a single anime, use **Sources ▸ Choose Torrent…** or **Choose Stream…** on its page. BocchiPlayer remembers that choice for the anime.

:::note
With BitTorrent, others in the swarm can see your IP address, and you upload while you download. Limits for speed and seeding are in **Settings ▸ Torrents**.
:::

## Magnet links

Choose **File ▸ Open Magnet Link…** to play a torrent directly. It plays the largest video in it.
