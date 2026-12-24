import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../audio/floating_island_bridge.dart';
import '../../../audio/playable_track.dart';
import '../../../audio/playback_providers.dart';
import '../../../audio/playback_snapshot.dart';
import '../../../core/database/app_database.dart';
import '../../../core/database/playlist_repository.dart';
import '../../../core/providers/connectivity_providers.dart';
import '../../../core/services/native_device_features.dart';
import '../../../core/services/share_intent_service.dart';
import '../../../core/theme/aurora_colors.dart';
import '../../../core/theme/flute_icons.dart';
import '../../../core/widgets/aurora_glass.dart';
import '../../../core/widgets/top_floating_pill.dart';
import '../../../online_music/online_music.dart';
import '../../home/presentation/home_screen.dart';
import '../../player/presentation/mini_player_bar.dart';
import '../../player/presentation/car_mode_screen.dart';
import '../../player/presentation/now_playing_screen.dart';
import '../../playlists/presentation/playlist_detail_screen.dart';
import '../../playlists/presentation/playlist_providers.dart';
import '../../playlists/presentation/playlists_screen.dart';
import '../../playlists/presentation/smart_playlist_detail_screen.dart';
import '../../search/presentation/search_screen.dart';
import '../../search/presentation/paste_link_dialog.dart';
import 'navigation_dock.dart';

/// Connected main navigation shell featuring a floating 3-tab OLED dock
/// (**Home**, **Search**, **Playlists**), morphing **Mini-Player**
/// docked above, offline banner, and automatic RAM synced-lyrics prefetching.
class ConnectedMainShell extends ConsumerStatefulWidget {
  /// Creates a [ConnectedMainShell].
  const ConnectedMainShell({super.key, required this.account});

  final CloudAccount account;

  @override
  ConsumerState<ConnectedMainShell> createState() => _ConnectedMainShellState();
}

class _ConnectedMainShellState extends ConsumerState<ConnectedMainShell>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  late final AnimationController _tabTransition = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
    value: 1,
  );
  int _selectedTab = 0;
  bool _isNavVisible = true;
  double _downwardRevealDistance = 0;
  int? _lastTappedTab;
  DateTime? _lastTabTapAt;
  final ValueNotifier<int> _homeScrollTopSignal = ValueNotifier<int>(0);
  final ValueNotifier<int> _searchFocusSignal = ValueNotifier<int>(0);
  final ValueNotifier<String?> _sharedSearchQuery = ValueNotifier<String?>(
    null,
  );
  StreamSubscription<String>? _shareSubscription;

  void _selectTab(int index) {
    final DateTime now = DateTime.now();
    final bool isDoubleTapActive =
        index == _selectedTab &&
        _lastTappedTab == index &&
        _lastTabTapAt != null &&
        now.difference(_lastTabTapAt!) <= const Duration(milliseconds: 380);
    _lastTappedTab = index;
    _lastTabTapAt = now;

    if (isDoubleTapActive) {
      if (index == 0) {
        _homeScrollTopSignal.value += 1;
      } else if (index == 1) {
        _searchFocusSignal.value += 1;
      }
    }

    if (index != _selectedTab) _tabTransition.forward(from: 0);
    setState(() {
      _selectedTab = index;
      _isNavVisible = true;
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    NativeDeviceFeatures.instance.setShortcutNavigationHandler(
      _handleShortcutRoute,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        final ShareIntentService shareService = ShareIntentService.instance;
        _shareSubscription = shareService.sharedTexts.listen(_handleSharedText);
        shareService.start();
        ref.read(connectivityControllerProvider.notifier).checkNow();
        final FloatingIslandController island = ref.read(
          floatingIslandControllerProvider.notifier,
        );
        island.setAppForeground(true);
        island.syncPlaybackSnapshot(ref.read(playbackControllerProvider));
        unawaited(
          NativeDeviceFeatures.instance.consumeInitialShortcutTarget().then((
            String? route,
          ) {
            if (route != null && mounted) {
              _handleShortcutRoute(route);
            }
          }),
        );
      }
    });
  }

  Future<void> _handleSharedText(String rawText) async {
    final SharedContent? shared = ShareIntentParser.parse(rawText);
    if (!mounted || shared == null) return;
    if (shared.kind == SharedContentKind.searchText) {
      _sharedSearchQuery.value = shared.value;
      _selectTab(1);
      _searchFocusSignal.value += 1;
      return;
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (BuildContext sheetContext) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                'Shared to Flute',
                style: Theme.of(sheetContext).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              Text(
                shared.value,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(sheetContext).textTheme.bodyMedium,
              ),
              const SizedBox(height: 14),
              if (shared.kind == SharedContentKind.playlistUrl)
                FilledButton.icon(
                  onPressed: () {
                    Navigator.of(sheetContext).pop();
                    unawaited(
                      performSharedLinkAction(
                        context,
                        ref,
                        account: widget.account,
                        url: shared.value,
                        action: SharedLinkAction.importPlaylist,
                      ),
                    );
                  },
                  icon: const Icon(FluteIcons.playlistAdd),
                  label: const Text('Import Playlist'),
                )
              else ...<Widget>[
                FilledButton.icon(
                  onPressed: () {
                    Navigator.of(sheetContext).pop();
                    unawaited(
                      performSharedLinkAction(
                        context,
                        ref,
                        account: widget.account,
                        url: shared.value,
                        action: SharedLinkAction.playNow,
                      ),
                    );
                  },
                  icon: const Icon(FluteIcons.play),
                  label: const Text('Play Now'),
                ),
                OutlinedButton.icon(
                  onPressed: () {
                    Navigator.of(sheetContext).pop();
                    unawaited(
                      performSharedLinkAction(
                        context,
                        ref,
                        account: widget.account,
                        url: shared.value,
                        action: SharedLinkAction.playNext,
                      ),
                    );
                  },
                  icon: const Icon(FluteIcons.playlist),
                  label: const Text('Play Next'),
                ),
                OutlinedButton.icon(
                  onPressed: () {
                    Navigator.of(sheetContext).pop();
                    unawaited(
                      performSharedLinkAction(
                        context,
                        ref,
                        account: widget.account,
                        url: shared.value,
                        action: SharedLinkAction.addToPlaylist,
                      ),
                    );
                  },
                  icon: const Icon(FluteIcons.playlistAdd),
                  label: const Text('Add to Playlist'),
                ),
                OutlinedButton.icon(
                  onPressed: () {
                    Navigator.of(sheetContext).pop();
                    unawaited(
                      performSharedLinkAction(
                        context,
                        ref,
                        account: widget.account,
                        url: shared.value,
                        action: SharedLinkAction.addToFavorites,
                      ),
                    );
                  },
                  icon: const Icon(FluteIcons.heart),
                  label: const Text('Add to Favorites'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  void _handleShortcutRoute(String route) {
    if (!mounted) {
      return;
    }
    if (route == 'search') {
      _selectTab(1);
      _searchFocusSignal.value += 1;
      return;
    }
    if (route == 'favorites') {
      _selectTab(2);
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => SmartPlaylistDetailScreen(
            type: SmartPlaylistType.favorites,
            account: widget.account,
          ),
        ),
      );
      return;
    }
    if (route == 'now_playing') {
      if (ref.read(playbackControllerProvider).currentTrack != null) {
        Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const NowPlayingScreen()),
        );
      }
      return;
    }
    if (route.startsWith('playlist:')) {
      final int? id = int.tryParse(route.substring(9));
      if (id != null) {
        _selectTab(2);
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) =>
                PlaylistDetailScreen(playlistId: id, account: widget.account),
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    _tabTransition.dispose();
    unawaited(_shareSubscription?.cancel());
    _homeScrollTopSignal.dispose();
    _searchFocusSignal.dispose();
    _sharedSearchQuery.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final bool foreground = state == AppLifecycleState.resumed;
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      ref.read(playbackControllerProvider.notifier).persistCurrentState();
    }
    ref
        .read(floatingIslandControllerProvider.notifier)
        .setAppForeground(foreground);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<int>(carModeLaunchRequestProvider, (int? previous, int next) {
      if (previous != null && next > previous && mounted) {
        Navigator.of(
          context,
        ).push(MaterialPageRoute<void>(builder: (_) => const CarModeScreen()));
      }
    });
    // Sync track & play-state updates cleanly to the background Floating Island.
    ref.listen<({String? remoteId, bool isPlaying, FluteProcessingState proc})>(
      playbackControllerProvider.select(
        (s) => (
          remoteId: s.currentTrack?.remoteFileId,
          isPlaying: s.isPlaying,
          proc: s.processingState,
        ),
      ),
      (_, _) {
        ref
            .read(floatingIslandControllerProvider.notifier)
            .syncPlaybackSnapshot(ref.read(playbackControllerProvider));
      },
    );

    // Auto-prefetch LRCLIB synced lyrics into RAM cleanly when a track starts.
    ref.listen<PlayableTrack?>(
      playbackControllerProvider.select((s) => s.currentTrack),
      (PlayableTrack? previous, PlayableTrack? next) {
        if (next != null &&
            (previous?.remoteFileId != next.remoteFileId ||
                previous?.title != next.title)) {
          unawaited(
            ref
                .read(lrclibLyricsServiceProvider)
                .fetchLyrics(
                  title: next.title,
                  artist: next.artist,
                  duration: next.duration,
                )
                .catchError((Object _) => TrackLyricsResult(title: next.title)),
          );
        }
      },
    );

    ref.listen<String?>(
      playbackControllerProvider.select((s) => s.noticeMessage),
      (String? previous, String? next) {
        if (next != null && next.trim().isNotEmpty) {
          showTopFloatingPill(
            context,
            message: next,
            icon: Icons.info_outline_rounded,
          );
          ref.read(playbackControllerProvider.notifier).clearNotice();
        }
      },
    );

    ref.listen<bool>(
      playbackControllerProvider.select((s) => s.canRetryNetwork),
      (bool? previous, bool next) {
        if (next && previous != true) {
          ref.read(connectivityControllerProvider.notifier).checkNow();
        }
      },
    );

    ref.listen<List<PlaylistSummary>>(
      playlistsStreamProvider.select(
        (v) => v.value ?? const <PlaylistSummary>[],
      ),
      (_, List<PlaylistSummary> playlists) {
        final PlaylistSummary? topPinned = playlists
            .cast<PlaylistSummary?>()
            .firstWhere(
              (PlaylistSummary? p) => p?.playlist.isPinned == true,
              orElse: () => playlists.isNotEmpty ? playlists.first : null,
            );
        unawaited(
          NativeDeviceFeatures.instance.updateTopPlaylistShortcut(
            playlistId: topPinned?.playlist.id,
            playlistName: topPinned?.playlist.name,
          ),
        );
      },
    );

    final ConnectivityState connectivity = ref.watch(
      connectivityControllerProvider,
    );
    final bool hasActiveTrack = ref.watch(
      playbackControllerProvider.select((s) => s.currentTrack != null),
    );
    // Keep global Per-Playlist Smart Resume persistence active across all tabs
    // and background playback transitions without forcing shell rebuilds.
    ref.listen<PlaybackContextInfo>(playbackContextProvider, (_, _) {});
    return Scaffold(
      extendBody: true,
      resizeToAvoidBottomInset: false,
      body: AuroraScaffoldBackground(
        child: Stack(
          children: <Widget>[
            Column(
              children: <Widget>[
                if (connectivity.showOfflineBanner)
                  _OfflineBanner(
                    isChecking: connectivity.isChecking,
                    onRetry: () async {
                      final bool online = await ref
                          .read(connectivityControllerProvider.notifier)
                          .checkNow();
                      if (online &&
                          ref
                              .read(playbackControllerProvider)
                              .canRetryNetwork) {
                        await ref
                            .read(playbackControllerProvider.notifier)
                            .retryPlayback();
                      }
                    },
                    onDismiss: () {
                      ref
                          .read(connectivityControllerProvider.notifier)
                          .dismissBanner();
                    },
                  ),
                Expanded(
                  child: MediaQuery.removePadding(
                    context: context,
                    removeTop: connectivity.showOfflineBanner,
                    child: Listener(
                      onPointerDown: (_) => _downwardRevealDistance = 0,
                      onPointerMove: (PointerMoveEvent event) {
                        if (event.delta.dy > 0) {
                          _downwardRevealDistance += event.delta.dy;
                          if (!_isNavVisible && _downwardRevealDistance >= 16) {
                            _downwardRevealDistance = 0;
                            setState(() => _isNavVisible = true);
                          }
                        } else if (event.delta.dy < 0) {
                          _downwardRevealDistance = 0;
                        }
                      },
                      onPointerUp: (_) => _downwardRevealDistance = 0,
                      onPointerCancel: (_) => _downwardRevealDistance = 0,
                      child: NotificationListener<ScrollNotification>(
                        onNotification: (ScrollNotification notification) {
                          if (notification.metrics.axis == Axis.vertical) {
                            final double? scrollDelta =
                                notification is ScrollUpdateNotification
                                ? notification.scrollDelta
                                : null;
                            final bool scrollingDown =
                                scrollDelta != null && scrollDelta > 0;
                            final bool scrollingUp =
                                scrollDelta != null && scrollDelta < 0;
                            final bool userScrollingDown =
                                notification is UserScrollNotification &&
                                notification.direction ==
                                    ScrollDirection.reverse;
                            final bool userScrollingUp =
                                notification is UserScrollNotification &&
                                notification.direction ==
                                    ScrollDirection.forward;
                            if ((scrollingDown || userScrollingDown) &&
                                _isNavVisible &&
                                notification.metrics.pixels > 24) {
                              setState(() => _isNavVisible = false);
                            } else if ((scrollingUp || userScrollingUp) &&
                                !_isNavVisible) {
                              setState(() => _isNavVisible = true);
                            }
                          }
                          return false;
                        },
                        child: FadeTransition(
                          opacity: Tween<double>(begin: 0.72, end: 1).animate(
                            CurvedAnimation(
                              parent: _tabTransition,
                              curve: Curves.easeOut,
                            ),
                          ),
                          child: IndexedStack(
                            index: _selectedTab,
                            children: <Widget>[
                              HomeScreen(
                                account: widget.account,
                                onOpenSearch: () => _selectTab(1),
                                onOpenPlaylists: () => _selectTab(2),
                                scrollToTopTrigger: _homeScrollTopSignal,
                              ),
                              SearchScreen(
                                account: widget.account,
                                isActiveTab: _selectedTab == 1,
                                focusSearchTrigger: _searchFocusSignal,
                                sharedSearchQuery: _sharedSearchQuery,
                              ),
                              PlaylistsScreen(
                                account: widget.account,
                                onOpenDetail: () {
                                  if (!_isNavVisible) {
                                    setState(() => _isNavVisible = true);
                                  }
                                },
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            // Keep the entire bottom transport and tab dock in one anchored
            // column so the player can never overlap the navigation controls.
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: SafeArea(
                top: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    if (hasActiveTrack)
                      MiniPlayerBar(
                        onOpenNowPlaying: () {
                          if (!_isNavVisible) {
                            setState(() => _isNavVisible = true);
                          }
                        },
                      ),
                    IgnorePointer(
                      ignoring: !_isNavVisible,
                      child: ClipRect(
                        key: const ValueKey<String>(
                          'flute_navigation_collapse',
                        ),
                        child: AnimatedAlign(
                          alignment: Alignment.topCenter,
                          heightFactor: _isNavVisible ? 1.0 : 0.0,
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOutCubic,
                          child: AnimatedOpacity(
                            opacity: _isNavVisible ? 1.0 : 0.0,
                            duration: const Duration(milliseconds: 220),
                            curve: Curves.easeOutCubic,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                const SizedBox(height: 6),
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    14,
                                    0,
                                    14,
                                    6,
                                  ),
                                  child: NavigationDock(
                                    selectedIndex: _selectedTab,
                                    onSelect: _selectTab,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 220),
                      curve: Curves.easeOutCubic,
                      height: hasActiveTrack && !_isNavVisible ? 8 : 0,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _OfflineBanner extends StatelessWidget {
  const _OfflineBanner({
    required this.isChecking,
    required this.onRetry,
    required this.onDismiss,
  });

  final bool isChecking;
  final VoidCallback onRetry;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 2),
        child: AuroraGlassCard(
          borderRadius: 14,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: <Widget>[
              const Icon(
                Icons.wifi_off_rounded,
                color: AuroraColors.errorCoral,
                size: 18,
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  'Offline — Cloud & online songs require internet. Local MP3s stay playable.',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AuroraColors.crispLight,
                    fontSize: 12,
                  ),
                ),
              ),
              TextButton(
                onPressed: isChecking ? null : onRetry,
                child: Text(isChecking ? 'Checking...' : 'Retry'),
              ),
              IconButton(
                tooltip: 'Dismiss offline notice',
                visualDensity: VisualDensity.compact,
                icon: const Icon(
                  Icons.close_rounded,
                  size: 18,
                  color: AuroraColors.mutedSlate,
                ),
                onPressed: onDismiss,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
