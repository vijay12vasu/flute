# Flute (`com.flute.app`)

Android music streaming player built with Flutter, supporting online search, synced lyrics, local playback, and Google Drive playlist sync.

**Download latest APK:** [app-release.apk](https://github.com/vijay12vasu/flute/releases/latest/download/app-release.apk)

## Features
- **3-Tab Shell**: `Home`, `Search`, and `Playlists` with a compact mini-player and full-screen Now Playing view
- **Online Search & Stream Failover**: Fuzzy/typo-tolerant artist and song search backed by `JioSaavn`, `YouTube`, and `NewPipe` fallback with direct tap-to-open artist pages
- **Synced Lyrics**: Timed lyrics via LRCLIB with optional line translation and saved per-song `-0.5s` / `+0.5s` timing nudges
- **Cloud Sync & Guest Mode**: Optional Google Sign-In (`drive.file` scope limited to a `Flute Music` folder) to sync favorites, playlists, and saved tracks across devices, plus Guest mode for local audio and URLs
- **Paste Link & Share-to-Flute**: Open music URLs directly inside Flute and queue, favorite, or add them to playlists

## Project Layout
```text
lib/
  audio/            Playback handler, queue manager, and ExoPlayer adapters
  cloud_providers/  Abstract cloud interface + Google Drive backend
  core/             App config, Drift SQLite DB, themes, and shared widgets
  features/         UI modules (onboarding, home, search, playlists, player, settings)
  online_music/     Catalog search, relevance ranking, and lyrics services
  stream_links/     YouTube/direct URL stream resolution
tool/
  generate_icons.py Icon and monochrome asset generator
```

## Build from Source
```bash
flutter pub get
flutter build apk --release --target-platform android-arm64
```

For Google Sign-In and Drive API OAuth setup, see [GOOGLE_SETUP.md](GOOGLE_SETUP.md) and [CHANGELOG.md](CHANGELOG.md).
