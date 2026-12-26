# Changelog

## v1.2.0 (2026-12-26)
- Updated app icon to the violet layered-wave eighth-note mark across Android adaptive/monochrome icons and the in-app logo
- Redesigned the Android opening splash screen on a `#0C0C0E` obsidian canvas with a pure-vector animated eighth note, smooth native exit fade, and matching `FluteRootShell` crossfade
- Redesigned App Settings and Playlist Settings sheets with clean grouped obsidian cards
- Added a 5-second active listening threshold before incrementing `playCount` so quick skips and seeks do not skew **Sort by Most Played**
- Upgraded Online Search to a 4-stage ranking engine with rich/phonetic query normalization, 4-way intent classification, exploratory mood/era/language support, dual LRCLIB + YouTube Music lyric-to-studio bridging, JioSaavn & Deezer album/movie expansion, log-scaled popularity and cross-catalog consensus ranking, bounded on-device personal affinity, 5-second-engaged click learning, `0ms` instant local prefix hits, and strict filtering of Shorts, statuses, ringtones, trailers, and jukeboxes
- Improved network and UI smoothness with `IOClient` socket pooling and instant reset on Wi-Fi/mobile handoffs, silent transient retries and auto-resume, `15s–45s` ExoPlayer buffering, prewarm throttling during active buffering, a `100 MiB` image cache, DPR-exact artwork decoding, and `FadeForwards` page transitions
- Fixed swipe-away playback cleanup (`FluteTaskCleanupService`, `android:stopWithTask="false"`, and unconditional `onTaskRemoved()`/`stop()` teardown) so clearing Flute from Recent Apps stops audio and removes notifications while minimizing or locking keeps background playback running

## v1.1.0 (2026-12-24)
- Redesigned UI on an obsidian `#0C0C0E` palette with artwork-driven ambient washes, matte tonal surfaces, and offline bundled **Plus Jakarta Sans** typography (Pure Black `#000000` AMOLED preserved)
- Added motion and layout polish: rounded-corner drag-to-dismiss on Now Playing, floating scrubber timestamp pill, artwork crossfades, sliding 3-tab dock pill, collapsing pinned headers on Playlist Detail and Artist screens, status-bar scroll scrims, stepped Full-Screen Lyrics focus hierarchy, unified bottom sheets, and refreshed Onboarding
- Removed Listening History from Home while keeping Queue Undo intact
- Upgraded in-playlist Search with a `44px` matte field, `100ms` debounced filtering, memoized track indexing, `X of Y songs` counter, and a `No matching songs` state with `Clear search`
- Added activity-based **Suggested for you** new-song recommendations on Home (20-minute cache, excludes already-saved/played tracks, manual refresh button)
- Added a dedicated `MoodDetailScreen` so tapping mood cards on Home or Search opens the song list instead of auto-playing
- Made Play / Pause faster across the app by removing the blocking pause volume ramp, adding optimistic `isPlaying` updates with rapid-tap race guards, and isolating `RepaintBoundary` Play / Pause controls
- Added automatic background refresh for **Trending now** on Search (15-minute stale-while-revalidate on app resume, active foreground timer, tab return, and connectivity recovery)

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
