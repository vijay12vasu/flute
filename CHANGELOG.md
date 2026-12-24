# Changelog

## v1.0.3 (2026-12-23)
- Updated the empty Search screen layout so **Recent played** appears above **Trending now**, collapsing cleanly without blank space when recent history is empty

## v1.0.2 (2026-12-23)
- Simplified navigation to a 3-tab dock (`Home`, `Search`, `Playlists`), removed the unused Library tab and MP3 upload UI, and updated Paste Link / Share → Flute actions
- Added typo-tolerant artist/author search with canonical top-songs expansion
- Improved actual-duration lyrics auto-sync and saved per-song `-0.5s` / `+0.5s` sync offset controls
- Made the artist/author name tappable on Now Playing (`ArtistAlbumScreen` for single artist, picker sheet for multi-artist, docked `MiniPlayerBar` on the artist page)
- Improved drag, scrub, and scroll responsiveness by removing live `BackdropFilter` blur on the dock overlay, enabling `DragStartBehavior.down` gestures, isolating `_NowPlayingScrubberLeaf`, and switching artist tracks to `SliverFixedExtentList`

## v1.0.1 (2026-12-23)
- Updated launcher icon, splash logo, and in-app mark to the 5-bar diamond soundwave emblem

## v1.0.0 (2026-12-22)
- Initial Flute (`com.flute.app`) release with adaptive icon and notification controls
- Google Drive `Flute Music` folder isolation (`drive.file`) with cross-device library, favorites, and playlist sync
- Online search and playback failover across `JioSaavn`, `YouTube`, and `NewPipe`
- Synced lyrics, sleep timer, and background/lock-screen playback controls
