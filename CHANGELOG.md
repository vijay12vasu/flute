# Changelog

## v1.0.3 (2026-12-23)
- Updated the empty Search screen layout so **Recent played** appears above **Trending now**, collapsing cleanly without blank space when recent history is empty

## v1.0.2 (2026-12-23)
- Streamlined navigation to the 3-tab dock (`Home`, `Search`, `Playlists`), removing the unused Library tab and MP3 upload UI while updating Paste Link and Share → Flute actions
- Added typo-tolerant artist/author search with automatic canonical top-songs expansion
- Improved actual-duration lyrics auto-sync with persistent per-song `-0.5s` / `+0.5s` sync nudge controls
- Made the artist/author name tappable on Now Playing (`ArtistAlbumScreen` for single artist, picker sheet for multiple artists, docked `MiniPlayerBar` on the artist page)
- Boosted drag, scrub, and scroll responsiveness (removed live `BackdropFilter` from `NavigationDock` / `AuroraLiquidGlassOverlay`, enabled `DragStartBehavior.down` gestures, isolated `_NowPlayingScrubberLeaf`, and switched artist tracks to `SliverFixedExtentList`)

## v1.0.1 (2026-12-23)
- Replaced launcher icon, splash logo, and in-app brand mark with the minimalist 5-bar symmetrical diamond soundwave emblem (`#FFFFFF` on `#000000`)

## v1.0.0 (2026-12-22)
- Full monochrome rebrand (`com.flute.app`) with custom adaptive icon and updated notifications/widgets
- Locked Google Drive music vault (`Flute Music`) with automatic cross-device library, favorites, and playlist sync
- Multi-source online search & playback with verified `NewPipe` ↔ `YouTube` ↔ `JioSaavn` failover and fast stream startup
- Synced lyrics, hardware equalizer, sleep timer, and background/lock-screen controls
