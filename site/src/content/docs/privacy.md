---
title: Privacy
description: What BocchiPlayer sends to the sync server when device sync is enabled.
---

## Device sync

Device sync lives in **Settings ▸ Devices** and is off by default. While it's off, nothing is sent to the sync server.

When sync is enabled, BocchiPlayer's server stores the following so your other devices can stay up to date:

- Episode progress, watch status, and timestamps
- Source URLs, settings, and order
- The name, type, and last-seen time of each paired device

All of this data is end-to-end encrypted on your device with a key shared only by your paired devices. The server can't read what you watch or which sources you use—it only sees how many records you have, their sizes, and when they were updated. Unmatched local video filenames and your AniList login are never sent.

To prevent abuse, the server limits how many new sync groups can be created from the same IP address each day. It stores a daily hash of the IP for this, not the IP address itself.

Your device syncs when you open, return to, or leave the app, before starting an episode, when you pause or stop playback, every two minutes while watching, and after marking an episode. **Reset Pairing** deletes your data from the server immediately, and unused data is automatically deleted after six months.

Streaming or copying episodes from your Mac's Library to an iPhone or iPad happens directly over your local network and never goes through the server.
