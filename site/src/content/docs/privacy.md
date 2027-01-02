---
title: Privacy
description: What BocchiPlayer sends when device sync is turned on.
---

## Sync and what it sends

Sync is in **Settings ▸ Devices** and off by default. While it is off, none of this is sent.

While it is on, BocchiPlayer's own server keeps, so that your other devices can fetch it:

- how far you got in each episode, whether you watched it, and when
- the addresses, settings and order of your sources
- the name and type of each device, and when it was last there

All of it is encrypted on your device with a key that only your paired devices have. The server can't read it. It does see
how many records you have, how big they are, and when they change. Names of videos that don't belong to an anime are never
sent, nor is your AniList sign-in.

So that nobody can fill it up, the server counts for a day how many times sync was turned on from an internet address. It
keeps a scrambled form of the address for that, not the address.

It is sent when you open, return to or leave the app, before an episode plays, when you pause or stop, every two minutes
while you watch, and after you mark an episode. **Reset Pairing** deletes it from the server, and so does half a year without use.

Playing a Mac's Library on an iPhone or iPad goes directly between the two over your own network, not through the server.
