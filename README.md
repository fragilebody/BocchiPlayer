# BocchiPlayer

A native bittorrent streaming player for anime on the Mac, iPhone and iPad, written in Swift, SwiftUI, and Metal.

![example screenshot](example.webp)

Website and guides: [bocchiplayer.holo.ovh](https://bocchiplayer.holo.ovh)

## Features

- AniList Integration:
  - Browse trending, seasonal, and top anime
  - Manage your AniList watchlist
  - Syncs episode progress automatically
- Instant BitTorrent Streaming: Streams episodes directly over BitTorrent via `libtorrent`
- Online Streaming: Watch anime from online sources via Seanime extensions
- Native Playback & ASS Subtitles:
  - Hardware-accelerated video decoding (with HDR support)
  - Picture-in-Picture (with subtitles in the PIP window)
  - Full styled ASS/SSA subtitle rendering (`libass`)
- Real-Time 4K Upscaling on Apple Silicon:
  - ArtCNN (Quality / Fast, with optional Denoise & Sharpen) — closer to the original image.
  - Tomori (Quality / Fast) — real-time Apple Neural Engine upscaler for sharper, cleaner 1080p→4K playback.
- Seanime Source Extensions: Uses Seanime extensions as sources for anime
  -  Only Anime Torrent and Online Streaming Seanime extensions are supported
- Shiru Source Extensions: Shiru extensions are also compatible
- Skip Segments & Episode Metadata: Automatic intro/outro/recap skipping (via ani-skip API).
- iPhone and iPad App: Without upscaling, but it can play and copy the episodes on your Mac over your Wi-Fi
- Sync Between Your Devices (optional): Keeps your history, resume points and sources the same on your devices, encrypted

## Requirements

- Mac: Apple Silicon (`arm64`), macOS 15.0 (Sequoia) or later
- iPhone and iPad: iOS or iPadOS 27

## Installation

### Mac

1. Download the latest `BocchiPlayer-<version>-arm64.dmg` from [Releases](../../releases).
2. Open the `.dmg` and drag **BocchiPlayer** into `/Applications`.
3. Because releases are ad-hoc signed (not notarized with a paid Apple Developer account), macOS Gatekeeper will block the first launch. Clear the quarantine attribute in Terminal:

   ```bash
   xattr -cr /Applications/BocchiPlayer.app
   ```

   Then open **BocchiPlayer** normally from Applications.

### iPhone and iPad

Download the latest `BocchiPlayer-<version>.ipa` from [Releases](../../releases). It needs to be sideloaded.

## Credits

- [AetherEngine](https://github.com/fragilebody/AetherEngine) - video player
- [Seanime](https://github.com/5rahim/seanime) - this app relies on extensions built for Seanime
- [Shiru](https://github.com/RockinChaos/Shiru) - this app relies on extensions built for Shiru and is inspired by Miru/Shiru
- [Anitomy](https://github.com/erengy/anitomy) - filename parsing
- [libtorrent](https://github.com/arvidn/libtorrent) - bittorrent library
- [libass](https://github.com/libass/libass) - ASS subs rendering
- [SwiftAssRenderer](https://github.com/mihaiseremet/swift-ass-renderer) - libass swift library
- [ArtCNN](https://github.com/Artoriuz/ArtCNN) - built-in upscaler

## Disclaimer

Made with Claude Opus 5.5 and Gemini 4 Neon. No sources for anime or any kind of media are provided in releases.
