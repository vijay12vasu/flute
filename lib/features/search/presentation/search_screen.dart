import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../audio/audio_preview_service.dart';
import '../../../audio/playable_track.dart';
import '../../../audio/playback_providers.dart';
import '../../../audio/playback_snapshot.dart';
import '../../../core/database/app_database.dart';
import '../../../core/database/library_repository.dart';
import '../../../core/database/playlist_repository.dart';
import '../../../core/database/recent_search_repository.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/providers/connectivity_providers.dart';
import '../../../core/services/native_device_features.dart';
import '../../../core/services/search_click_learning_service.dart';
import '../../../core/theme/artwork_accent_extractor.dart';
import '../../../core/theme/flute_icons.dart';
import '../../../core/theme/aurora_colors.dart';
import '../../../core/widgets/aurora_glass.dart';
import '../../../core/widgets/duration_formatter.dart';
import '../../../core/widgets/online_track_artwork.dart';
import '../../../core/widgets/shimmer_skeleton.dart';
import '../../../core/widgets/top_floating_pill.dart';
import '../../../online_music/online_music_models.dart';
import '../../../online_music/online_music_provider.dart';
import '../../../online_music/strict_query_relevance_filter.dart';
import '../../playlists/presentation/playlist_providers.dart';
import '../../home/presentation/mood_detail_screen.dart';
import 'artist_album_screen.dart';
import 'paste_link_dialog.dart';
import 'search_personalization.dart';
import 'search_providers.dart';

/// Global Search screen.
///
/// Hides provider names and ranks studio tracks ahead of remixes, slowed
/// edits, and covers across Top Result, Songs, Artists, and Albums.
class SearchScreen extends ConsumerStatefulWidget {
  /// Creates a [SearchScreen].
  const SearchScreen({
    super.key,
    required this.account,
    this.isActiveTab = true,
    this.focusSearchTrigger,
    this.sharedSearchQuery,
  });

  final CloudAccount account;
  final bool isActiveTab;
  final ValueListenable<int>? focusSearchTrigger;
  final ValueListenable<String?>? sharedSearchQuery;

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen>
    with WidgetsBindingObserver {
  static const List<({String label, String query})> _browseTiles =
      <({String label, String query})>[
        (label: 'Chill', query: 'chill lo-fi acoustic'),
        (label: 'Workout', query: 'workout upbeat energy hits'),
        (label: 'Late Night', query: 'late night midnight soul'),
        (label: 'Melody', query: 'romantic melody unplugged'),
        (label: 'Party', query: 'party dance hits'),
        (label: 'Focus', query: 'focus instrumental ambient'),
        (label: 'Tamil', query: 'tamil hits anirudh ar rahman'),
        (label: 'Hindi', query: 'hindi bollywood hits'),
        (label: 'English', query: 'english pop top hits'),
        (label: 'K-Pop', query: 'k-pop hits'),
      ];

  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final FocusNode _searchFocusNode = FocusNode();
  Timer? _trendingRefreshTimer;
  int _radioSeedGeneration = 0;

  Future<void> _playSearchTrackWithTasteRadio(
    OnlineTrackResult seed,
    Track? existingSaved,
  ) async {
    final int generation = ++_radioSeedGeneration;
    final PlayableTrack playable = onlineResultToPlayableTrack(
      seed,
      cloudType: widget.account.cloudType,
      savedTrack: existingSaved,
    );
    final String activeQuery = _searchController.text.trim().isNotEmpty
        ? _searchController.text.trim()
        : ref.read(onlineSearchControllerProvider).query.trim();
    if (activeQuery.length >= 2) {
      ref
          .read(searchClickLearningServiceProvider)
          .notePendingTap(
            query: activeQuery,
            remoteFileId: playable.remoteFileId,
            title: seed.title,
            artist: seed.artist,
          );
    }
    _recordClickedTrack(seed);
    ref
        .read(tasteRadioSeedProvider.notifier)
        .setSeed(
          seed: seed,
          cloudType: widget.account.cloudType,
          mood: TasteRadioMood.moreLikeThis,
        );
    await ref
        .read(playbackControllerProvider.notifier)
        .playTracks(
          <PlayableTrack>[playable],
          startIndex: 0,
          seedRelatedRadio: false,
        );
    unawaited(() async {
      try {
        final List<OnlineTrackResult> radio = await ref
            .read(onlineMusicProvider)
            .buildTasteRadioQueue(
              seed,
              mood: TasteRadioMood.moreLikeThis,
              limit: 18,
            );
        if (!mounted || generation != _radioSeedGeneration || radio.isEmpty) {
          return;
        }
        final List<PlayableTrack> mapped = radio
            .map(
              (OnlineTrackResult item) => onlineResultToPlayableTrack(
                item,
                cloudType: widget.account.cloudType,
              ),
            )
            .toList(growable: false);
        await ref
            .read(playbackControllerProvider.notifier)
            .startRadioQueue(mapped);
      } catch (_) {
        // Keep the tapped track playing if discovery is unavailable.
      }
    }());
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scrollController.addListener(_onScroll);
    widget.focusSearchTrigger?.addListener(_onFocusSearchTrigger);
    widget.sharedSearchQuery?.addListener(_onSharedSearchQuery);
    _scheduleTrendingTimer();
  }

  @override
  void didUpdateWidget(covariant SearchScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusSearchTrigger != widget.focusSearchTrigger) {
      oldWidget.focusSearchTrigger?.removeListener(_onFocusSearchTrigger);
      widget.focusSearchTrigger?.addListener(_onFocusSearchTrigger);
    }
    if (oldWidget.sharedSearchQuery != widget.sharedSearchQuery) {
      oldWidget.sharedSearchQuery?.removeListener(_onSharedSearchQuery);
      widget.sharedSearchQuery?.addListener(_onSharedSearchQuery);
    }
    if (!oldWidget.isActiveTab && widget.isActiveTab) {
      _scheduleTrendingTimer();
      unawaited(ref.read(trendingTracksProvider.notifier).refreshIfStale());
    } else if (oldWidget.isActiveTab && !widget.isActiveTab) {
      _cancelTrendingTimer();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _scheduleTrendingTimer();
      if (widget.isActiveTab) {
        unawaited(ref.read(trendingTracksProvider.notifier).refreshIfStale());
      }
    } else if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _cancelTrendingTimer();
    }
  }

  void _cancelTrendingTimer() {
    _trendingRefreshTimer?.cancel();
    _trendingRefreshTimer = null;
  }

  void _scheduleTrendingTimer() {
    _cancelTrendingTimer();
    final AppLifecycleState? lifecycle = WidgetsBinding.instance.lifecycleState;
    final bool isForeground =
        lifecycle == null || lifecycle == AppLifecycleState.resumed;
    if (!mounted || !widget.isActiveTab || !isForeground) {
      return;
    }
    _trendingRefreshTimer = Timer(TrendingTracksController.staleThreshold, () {
      _trendingRefreshTimer = null;
      if (!mounted || !widget.isActiveTab) {
        return;
      }
      unawaited(ref.read(trendingTracksProvider.notifier).refreshIfStale());
      _scheduleTrendingTimer();
    });
  }

  @override
  void dispose() {
    _cancelTrendingTimer();
    WidgetsBinding.instance.removeObserver(this);
    widget.focusSearchTrigger?.removeListener(_onFocusSearchTrigger);
    widget.sharedSearchQuery?.removeListener(_onSharedSearchQuery);
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  void _onFocusSearchTrigger() {
    if (!mounted) {
      return;
    }
    _searchFocusNode.requestFocus();
  }

  void _onSharedSearchQuery() {
    final String query = widget.sharedSearchQuery?.value?.trim() ?? '';
    if (!mounted || query.isEmpty) return;
    _searchController.value = TextEditingValue(
      text: query,
      selection: TextSelection.collapsed(offset: query.length),
    );
    final OnlineSearchController search = ref.read(
      onlineSearchControllerProvider.notifier,
    );
    search.setQuery(query);
    search.submitNow(query);
    setState(() {});
  }

  void _onScroll() {
    if (!_scrollController.hasClients) {
      return;
    }
    final ScrollPosition position = _scrollController.position;
    if (position.maxScrollExtent - position.pixels <= 240) {
      ref.read(onlineSearchControllerProvider.notifier).loadMore();
    }
  }

  /// Saves an Online Search track metadata record strictly for Playlists or
  /// Favorites (`inLibrary: false`) so Online Search tracks never appear in
  /// Library Vault.
  Future<Track> _saveForPlaylistOrFavorite(OnlineTrackResult item) async {
    final Track saved = await ref
        .read(libraryRepositoryProvider)
        .addOnlineTrack(
          cloudAccountId: widget.account.id,
          cloudType: widget.account.cloudType,
          track: item,
          inLibrary: false,
        );
    await triggerPlaylistBackupBestEffort(ref, widget.account.cloudType);
    return saved;
  }

  Future<void> _handleSongAction(
    String action,
    OnlineTrackResult item,
    Track? existingSaved,
  ) async {
    final PlaybackController playback = ref.read(
      playbackControllerProvider.notifier,
    );

    switch (action) {
      case 'play_next':
        HapticFeedback.selectionClick();
        final FlutePlaybackSnapshot beforeState = ref.read(
          playbackControllerProvider,
        );
        final bool wasEmptyQueue = beforeState.queue.isEmpty;
        await playback.playNext(
          onlineResultToPlayableTrack(
            item,
            cloudType: widget.account.cloudType,
            savedTrack: existingSaved,
          ),
        );
        if (mounted) {
          showTopFloatingPill(
            context,
            message: 'Playing "${item.title}" next',
            icon: Icons.playlist_play_rounded,
            duration: const Duration(seconds: 4),
            actionLabel: 'Undo',
            onAction: () {
              final FlutePlaybackSnapshot nowState = ref.read(
                playbackControllerProvider,
              );
              if (nowState.queue.isEmpty) {
                return;
              }
              final int removeIndex = wasEmptyQueue
                  ? 0
                  : (nowState.currentIndex + 1).clamp(
                      0,
                      nowState.queue.length - 1,
                    );
              playback.removeFromQueue(removeIndex);
            },
          );
        }
        return;

      case 'play_last':
        HapticFeedback.selectionClick();
        await playback.addToQueue(
          onlineResultToPlayableTrack(
            item,
            cloudType: widget.account.cloudType,
            savedTrack: existingSaved,
          ),
        );
        if (mounted) {
          showTopFloatingPill(
            context,
            message: 'Added "${item.title}" to queue',
            icon: Icons.add_to_queue_rounded,
          );
        }
        return;

      case 'toggle_favorite':
        HapticFeedback.lightImpact();
        final Track saved =
            existingSaved ?? await _saveForPlaylistOrFavorite(item);
        final bool isFav = await ref
            .read(libraryRepositoryProvider)
            .toggleFavorite(saved.id);
        await triggerPlaylistBackupBestEffort(ref, widget.account.cloudType);
        if (mounted) {
          showTopFloatingPill(
            context,
            message: isFav
                ? 'Added "${item.title}" to Favorites'
                : 'Removed "${item.title}" from Favorites',
            icon: isFav
                ? Icons.favorite_rounded
                : Icons.favorite_border_rounded,
          );
        }
        return;

      case 'add_playlist':
        final Track saved =
            existingSaved ?? await _saveForPlaylistOrFavorite(item);
        if (mounted) {
          await showAddToPlaylistSheet(
            context,
            ref,
            tracks: <Track>[saved],
            cloudType: widget.account.cloudType,
            focusNodeToLock: _searchFocusNode,
          );
        }
        return;

      case 'go_artist':
        final String? artist = item.artist?.trim();
        if (artist != null && artist.isNotEmpty && mounted) {
          _openArtistView(
            artist: artist.split(',').first.trim(),
            artistId: item.artistId,
            art: item.artworkUrl,
          );
        }
        return;

      case 'go_album':
        final String? album = item.album?.trim();
        if (album != null && album.isNotEmpty && mounted) {
          _openAlbumView(
            album: album,
            artist: item.artist,
            albumId: item.albumId,
            art: item.artworkUrl,
          );
        }
        return;

      case 'share':
        final String text = (item.artist?.trim().isNotEmpty ?? false)
            ? '${item.title} — ${item.artist}'
            : item.title;
        await NativeDeviceFeatures.instance.shareText(
          text: 'Listen to $text on Flute',
          subject: item.title,
        );
        if (mounted) {
          showTopFloatingPill(
            context,
            message: 'Shared "$text"',
            icon: Icons.ios_share_rounded,
          );
        }
        return;
    }
  }

  void _openBrowseMoodScreen(String label, String query, Color accentColor) {
    HapticFeedback.selectionClick();
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MoodDetailScreen(
          account: widget.account,
          title: label,
          query: query,
          accentColor: accentColor,
          subtitle: 'Curated studio songs',
        ),
      ),
    );
  }

  void _recordClickedTrack(OnlineTrackResult item) {
    unawaited(
      ref
          .read(recentSearchRepositoryProvider)
          .recordTrack(item)
          .catchError((Object _) {}),
    );
  }

  void _openArtistView({
    required String artist,
    String? artistId,
    String? art,
  }) {
    unawaited(
      ref
          .read(recentSearchRepositoryProvider)
          .recordEntity(
            entityKey: 'artist:${artist.toLowerCase()}',
            title: artist,
            subtitle: 'Artist',
            artworkUrl: art,
          )
          .catchError((Object _) {}),
    );
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ArtistAlbumScreen(
          account: widget.account,
          title: artist,
          isAlbum: false,
          entityId: artistId,
          heroArtworkUrl: art,
        ),
      ),
    );
  }

  void _openAlbumView({
    required String album,
    String? artist,
    String? albumId,
    String? art,
  }) {
    unawaited(
      ref
          .read(recentSearchRepositoryProvider)
          .recordEntity(
            entityKey: 'album:${album.toLowerCase()}',
            title: album,
            subtitle: artist?.trim().isNotEmpty == true ? artist : 'Album',
            artworkUrl: art,
          )
          .catchError((Object _) {}),
    );
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ArtistAlbumScreen(
          account: widget.account,
          title: album,
          isAlbum: true,
          artistName: artist,
          entityId: albumId,
          heroArtworkUrl: art,
        ),
      ),
    );
  }

  Future<void> _showQuickActionsMenu(
    OnlineTrackResult item,
    Track? existingSaved,
  ) async {
    HapticFeedback.lightImpact();
    final bool isFavorite = existingSaved?.isFavorite ?? false;
    final String? action = await showModalBottomSheet<String>(
      context: context,
      builder: (BuildContext sheetContext) {
        return SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              ListTile(
                leading: OnlineTrackArtwork(
                  artworkUrl: item.artworkUrl,
                  size: 42,
                  borderRadius: 8,
                ),
                title: Text(
                  item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: item.searchSubtitle != null
                    ? Text(
                        item.searchSubtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      )
                    : null,
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.playlist_play_rounded),
                title: const Text('Play Next'),
                onTap: () => Navigator.of(sheetContext).pop('play_next'),
              ),
              ListTile(
                leading: const Icon(Icons.add_to_queue_rounded),
                title: const Text('Play Last'),
                onTap: () => Navigator.of(sheetContext).pop('play_last'),
              ),
              ListTile(
                leading: const Icon(Icons.playlist_add_rounded),
                title: const Text('Add to Playlist'),
                onTap: () => Navigator.of(sheetContext).pop('add_playlist'),
              ),
              ListTile(
                leading: Icon(
                  isFavorite
                      ? Icons.favorite_rounded
                      : Icons.favorite_border_rounded,
                  color: isFavorite ? AuroraColors.electricMintCyan : null,
                ),
                title: Text(
                  isFavorite ? 'Remove Favorite' : 'Add to Favorites',
                ),
                onTap: () => Navigator.of(sheetContext).pop('toggle_favorite'),
              ),
              if (item.artist != null && item.artist!.trim().isNotEmpty)
                ListTile(
                  leading: const Icon(Icons.person_outline_rounded),
                  title: const Text('Go to Artist'),
                  onTap: () => Navigator.of(sheetContext).pop('go_artist'),
                ),
              if (item.album != null && item.album!.trim().isNotEmpty)
                ListTile(
                  leading: const Icon(Icons.album_outlined),
                  title: const Text('Go to Album'),
                  onTap: () => Navigator.of(sheetContext).pop('go_album'),
                ),
              ListTile(
                leading: const Icon(Icons.share_outlined),
                title: const Text('Share'),
                onTap: () => Navigator.of(sheetContext).pop('share'),
              ),
            ],
          ),
        );
      },
    );

    if (action != null && mounted) {
      await _handleSongAction(action, item, existingSaved);
    }
  }

  Future<void> _applySuggestion(String value) async {
    _searchController.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
    await ref
        .read(onlineSearchControllerProvider.notifier)
        .selectSuggestion(value);
  }

  Future<void> _startVoiceSearch() async {
    HapticFeedback.selectionClick();
    final String? spoken = await NativeDeviceFeatures.instance
        .promptVoiceSearch();
    if (!mounted) {
      return;
    }
    if (spoken == null || spoken.trim().isEmpty) {
      showTopFloatingPill(
        context,
        message: 'No voice input recognized',
        icon: Icons.mic_off_rounded,
      );
      return;
    }
    await _applySuggestion(spoken.trim());
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<bool>(
      connectivityControllerProvider.select(
        (ConnectivityState s) => s.isOnline,
      ),
      (bool? previous, bool next) {
        if (previous == false && next) {
          final List<OnlineTrackResult> current =
              ref.read(trendingTracksProvider).value ??
              const <OnlineTrackResult>[];
          if (current.isEmpty) {
            unawaited(
              ref
                  .read(trendingTracksProvider.notifier)
                  .refreshIfStale(force: true),
            );
          }
        }
      },
    );
    final OnlineSearchState searchState = ref.watch(
      onlineSearchControllerProvider,
    );
    final OnlineSearchController searchController = ref.read(
      onlineSearchControllerProvider.notifier,
    );
    final String? currentRemoteFileId = ref.watch(
      playbackControllerProvider.select((s) => s.currentTrack?.remoteFileId),
    );
    final bool isPlaybackPlaying = ref.watch(
      playbackControllerProvider.select((s) => s.isPlaying),
    );
    final List<Track> allTracks =
        ref.watch(allAccountTracksProvider(widget.account.id)).value ??
        const <Track>[];
    ref.watch(searchPersonalProfileProvider(widget.account.id));
    ref.watch(searchClickLearningProvider);
    final Map<String, Track> savedByRemoteId = <String, Track>{
      for (final Track t in allTracks) t.remoteFileId: t,
    };
    final SavedCollectionIndex savedIndex =
        ref.watch(savedCollectionIndexProvider(widget.account.id)).value ??
        SavedCollectionIndex.empty;

    final double bottomDockSpace =
        MediaQuery.paddingOf(context).bottom +
        98 +
        MediaQuery.viewInsetsOf(context).bottom;
    final double bottomPadding =
        (currentRemoteFileId != null ? 82 : 18) + bottomDockSpace;

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        SafeArea(
          bottom: false,
          child: Column(
            children: <Widget>[
              // Header & Paste-Link Control
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
                child: Row(
                  children: <Widget>[
                    const Expanded(
                      child: Text(
                        'Search',
                        style: TextStyle(
                          color: AuroraColors.studioWhite,
                          fontSize: 26,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.7,
                        ),
                      ),
                    ),
                    AuroraIconCapsule(
                      tooltip: 'Paste Link',
                      icon: Icons.add_link_rounded,
                      iconColor: AuroraColors.studioWhite,
                      size: 40,
                      iconSize: 20,
                      onPressed: () => showPasteAnyLinkDialog(
                        context,
                        account: widget.account,
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color:
                            Theme.of(context).scaffoldBackgroundColor ==
                                AuroraColors.studioCanvas
                            ? const Color(0xFF1A1A1F)
                            : Theme.of(context).colorScheme.surface,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: _searchFocusNode.hasFocus
                              ? Colors.white.withValues(alpha: 0.18)
                              : AuroraColors.hairlineDivider,
                          width: _searchFocusNode.hasFocus ? 1.0 : 0.75,
                        ),
                      ),
                      child: SizedBox(
                        height: 48,
                        child: TextField(
                          controller: _searchController,
                          focusNode: _searchFocusNode,
                          textInputAction: TextInputAction.search,
                          onChanged: (String val) {
                            setState(() {});
                            searchController.setQuery(
                              val,
                              accountId: widget.account.id,
                            );
                          },
                          onSubmitted: (String val) => searchController.submitNow(
                            val,
                            widget.account.id,
                          ),
                          decoration: InputDecoration(
                            hintText: 'What do you want to listen to?',
                            filled: false,
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            prefixIcon: const Icon(
                              FluteIcons.search,
                              color: AuroraColors.coolGrey,
                              size: 21,
                            ),
                            suffixIcon: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                if (_searchController.text.isNotEmpty)
                                  IconButton(
                                    tooltip: 'Clear online search',
                                    icon: const Icon(
                                      FluteIcons.close,
                                      color: AuroraColors.coolGrey,
                                    ),
                                    onPressed: () {
                                      _searchController.clear();
                                      searchController.clear();
                                      setState(() {});
                                    },
                                  ),
                                IconButton(
                                  tooltip: 'Voice search',
                                  icon: const Icon(
                                    FluteIcons.microphone,
                                    color: AuroraColors.coolGrey,
                                  ),
                                  onPressed: _startVoiceSearch,
                                ),
                              ],
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 14,
                            ),
                          ),
                        ),
                      ),
                    ),
                    if ((searchState.isLoading ||
                            searchState.isPartialRefreshing) &&
                        searchState.results.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          minHeight: 2,
                          backgroundColor: Theme.of(context).colorScheme.surface
                              .withValues(alpha: 0.8),
                          valueColor: AlwaysStoppedAnimation<Color>(
                            Theme.of(context).colorScheme.primary,
                          ),
                        ),
                      ),
                    ],
                    if (searchState.query.trim().length >= 2) ...<Widget>[
                      const SizedBox(height: 8),
                      SizedBox(
                        height: 36,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          children: OnlineSearchCategory.values
                              .map((OnlineSearchCategory category) {
                                final bool selected =
                                    searchState.categoryFilter == category;
                                return Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: AuroraFilterCapsule(
                                    label: category.label,
                                    selected: selected,
                                    onTap: () => searchController
                                        .setCategoryFilter(category),
                                  ),
                                );
                              })
                              .toList(growable: false),
                        ),
                      ),
                      if (searchState.correctedQuery != null) ...<Widget>[
                        const SizedBox(height: 6),
                        InkWell(
                          borderRadius: BorderRadius.circular(8),
                          onTap: () =>
                              _applySuggestion(searchState.correctedQuery!),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Text.rich(
                              TextSpan(
                                children: <InlineSpan>[
                                  const TextSpan(
                                    text: 'Did you mean: ',
                                    style: TextStyle(
                                      color: AuroraColors.mutedSlate,
                                      fontSize: 12.5,
                                    ),
                                  ),
                                  TextSpan(
                                    text: searchState.correctedQuery!,
                                    style: const TextStyle(
                                      color: AuroraColors.studioWhite,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 12.5,
                                      decoration: TextDecoration.underline,
                                    ),
                                  ),
                                ],
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ],
                      if (searchState.suggestions.isNotEmpty &&
                          searchState.results.isEmpty) ...<Widget>[
                        const SizedBox(height: 6),
                        SizedBox(
                          height: 30,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            itemCount: searchState.suggestions.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(width: 6),
                            itemBuilder: (BuildContext context, int i) {
                              final String s = searchState.suggestions[i];
                              return ActionChip(
                                label: Text(
                                  s,
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    color: AuroraColors.crispLight,
                                  ),
                                ),
                                backgroundColor: Theme.of(context)
                                    .colorScheme
                                    .surface,
                                side: BorderSide.none,
                                padding: EdgeInsets.zero,
                                materialTapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap,
                                onPressed: () {
                                  HapticFeedback.selectionClick();
                                  _applySuggestion(s);
                                },
                              );
                            },
                          ),
                        ),
                      ],
                    ],
                  ],
                ),
              ),

              Expanded(
                child: _buildBody(
                  context: context,
                  searchState: searchState,
                  searchController: searchController,
                  currentRemoteFileId: currentRemoteFileId,
                  isPlaybackPlaying: isPlaybackPlaying,
                  savedByRemoteId: savedByRemoteId,
                  savedIndex: savedIndex,
                  bottomPadding: bottomPadding,
                ),
              ),
            ],
          ),
        ),
        const StatusBarScrollScrim(),
      ],
    );
  }

  Widget _buildBody({
    required BuildContext context,
    required OnlineSearchState searchState,
    required OnlineSearchController searchController,
    required String? currentRemoteFileId,
    required bool isPlaybackPlaying,
    required Map<String, Track> savedByRemoteId,
    required SavedCollectionIndex savedIndex,
    required double bottomPadding,
  }) {
    final String trimmedQuery = searchState.query.trim();

    if (searchState.errorMessage != null) {
      return CustomScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        scrollCacheExtent: const ScrollCacheExtent.pixels(600),
        slivers: <Widget>[
          SliverPadding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, bottomPadding),
            sliver: SliverToBoxAdapter(
              child: AuroraGlassCard(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      searchState.isNetworkError
                          ? Icons.wifi_off_rounded
                          : Icons.error_outline_rounded,
                      size: 38,
                      color: AuroraColors.errorCoral,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      searchState.errorMessage!,
                      style: const TextStyle(color: AuroraColors.crispLight),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 14),
                    AuroraAccentButton(
                      label: 'Retry',
                      icon: Icons.refresh_rounded,
                      expand: false,
                      onPressed: () => searchController.submitNow(),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    }

    if (trimmedQuery.length < 2) {
      final List<RecentSearchItem> persistedRecent =
          ref.watch(recentSearchItemsProvider).value ??
          const <RecentSearchItem>[];
      final RecentSearchRepository recentRepo = ref.read(
        recentSearchRepositoryProvider,
      );
      final List<OnlineTrackResult> trending =
          ref.watch(trendingTracksProvider).value ??
          const <OnlineTrackResult>[];
      final List<PlayableTrack> trendingQueue = trending
          .map(
            (OnlineTrackResult t) => onlineResultToPlayableTrack(
              t,
              cloudType: widget.account.cloudType,
              savedTrack:
                  savedByRemoteId[LibraryRepository.onlineRemoteFileId(t)],
            ),
          )
          .toList(growable: false);

      return CustomScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        scrollCacheExtent: const ScrollCacheExtent.pixels(600),
        slivers: <Widget>[
          if (persistedRecent.isNotEmpty) ...<Widget>[
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 6, 12, 8),
              sliver: SliverToBoxAdapter(
                child: Row(
                  children: <Widget>[
                    const Expanded(child: _SectionHeading('Recent played')),
                    TextButton(
                      onPressed: () {
                        HapticFeedback.selectionClick();
                        recentRepo.clearAll();
                      },
                      child: const Text(
                        'Clear all',
                        style: TextStyle(
                          fontSize: 12,
                          color: AuroraColors.coolGrey,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: SizedBox(
                height: 170,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  addAutomaticKeepAlives: false,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: persistedRecent.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 12),
                  itemBuilder: (BuildContext context, int index) {
                    final RecentSearchItem recent = persistedRecent[index];
                    final OnlineTrackResult? track = recent.track;
                    final String? remoteId = track != null
                        ? LibraryRepository.onlineRemoteFileId(track)
                        : null;
                    final Track? existingSaved = remoteId != null
                        ? savedByRemoteId[remoteId]
                        : null;
                    final bool isSaved =
                        track != null &&
                        remoteId != null &&
                        ((existingSaved?.isFavorite ?? false) ||
                            savedIndex.containsTrack(
                              remoteId: remoteId,
                              title: track.title,
                              artist: track.artist,
                            ));

                    return SizedBox(
                      width: 118,
                      child: AuroraSpringPressable(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: () {
                            HapticFeedback.selectionClick();
                            if (recent.isTrack && track != null) {
                              _playSearchTrackWithTasteRadio(
                                track,
                                existingSaved,
                              );
                            } else {
                              _applySuggestion(recent.title);
                            }
                          },
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Stack(
                                children: <Widget>[
                                  DecoratedBox(
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(14),
                                      boxShadow: <BoxShadow>[
                                        BoxShadow(
                                          color: Colors.black.withValues(
                                            alpha: 0.35,
                                          ),
                                          blurRadius: 12,
                                          offset: const Offset(0, 6),
                                        ),
                                      ],
                                    ),
                                    child: OnlineTrackArtwork(
                                      artworkUrl: recent.artworkUrl,
                                      size: 116,
                                      borderRadius: 14,
                                      cacheSize: 220,
                                    ),
                                  ),
                                  if (isSaved)
                                    Positioned(
                                      left: 6,
                                      bottom: 6,
                                      child: Container(
                                        padding: const EdgeInsets.all(2),
                                        decoration: const BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: Colors.black54,
                                        ),
                                        child: const Icon(
                                          Icons.check_circle_rounded,
                                          size: 15,
                                          color: AuroraColors.statusEmerald,
                                        ),
                                      ),
                                    ),
                                  Positioned(
                                    top: 4,
                                    right: 4,
                                    child: Material(
                                      color: Colors.black.withValues(
                                        alpha: 0.54,
                                      ),
                                      shape: const CircleBorder(),
                                      child: IconButton(
                                        tooltip: 'Remove recent search',
                                        constraints:
                                            const BoxConstraints.tightFor(
                                              width: 24,
                                              height: 24,
                                            ),
                                        padding: EdgeInsets.zero,
                                        icon: const Icon(
                                          Icons.close_rounded,
                                          size: 14,
                                          color: Colors.white,
                                        ),
                                        onPressed: () => recentRepo.removeEntry(
                                          recent.entryKey,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Text(
                                recent.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: AuroraColors.studioWhite,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13,
                                ),
                              ),
                              if (recent.subtitle?.trim().isNotEmpty == true)
                                Text(
                                  recent.subtitle!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: AuroraColors.coolGrey,
                                    fontSize: 11.5,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 12)),
          ],
          if (trending.isNotEmpty) ...<Widget>[
            const SliverPadding(
              padding: EdgeInsets.fromLTRB(16, 6, 16, 8),
              sliver: SliverToBoxAdapter(
                child: _SectionHeading('Trending now'),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
              sliver: SliverList.builder(
                addAutomaticKeepAlives: false,
                itemCount: trending.length.clamp(0, 8),
                itemBuilder: (BuildContext context, int i) {
                  final OnlineTrackResult item = trending[i];
                  final String remoteId = LibraryRepository.onlineRemoteFileId(
                    item,
                  );
                  final Track? existingSaved = savedByRemoteId[remoteId];
                  final bool isCurrent = currentRemoteFileId == remoteId;
                  return RepaintBoundary(
                    child: AuroraSpringPressable(
                      child: Material(
                        color: isCurrent
                            ? Theme.of(context).colorScheme.primary
                                  .withValues(alpha: 0.10)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(14),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: () {
                            HapticFeedback.selectionClick();
                            _recordClickedTrack(item);
                            ref
                                .read(playbackControllerProvider.notifier)
                                .playTracks(trendingQueue, startIndex: i);
                          },
                          onLongPress: () =>
                              _showQuickActionsMenu(item, existingSaved),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 6,
                            ),
                            child: Row(
                              children: <Widget>[
                                SizedBox(
                                  width: 26,
                                  child: Text(
                                    '${i + 1}',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      color: i < 3
                                          ? AuroraColors.studioWhite
                                          : AuroraColors.coolGrey,
                                      fontWeight: i < 3
                                          ? FontWeight.w700
                                          : FontWeight.w600,
                                      fontSize: i < 3 ? 16 : 14,
                                      fontFeatures: tabularNumericFeatures,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Stack(
                                  alignment: Alignment.center,
                                  children: <Widget>[
                                    OnlineTrackArtwork(
                                      artworkUrl: item.artworkUrl,
                                      size: 52,
                                      borderRadius: 8,
                                      cacheSize: 144,
                                    ),
                                    if (isCurrent)
                                      Container(
                                        width: 52,
                                        height: 52,
                                        decoration: BoxDecoration(
                                          color: Colors.black.withValues(
                                            alpha: 0.54,
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            8,
                                          ),
                                        ),
                                        child: Center(
                                          child: AnimatedMiniEqualizer(
                                            isPlaying: isPlaybackPlaying,
                                            size: 16,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: <Widget>[
                                      if (isCurrent)
                                        MarqueeText(
                                          item.title,
                                          style: const TextStyle(
                                            color: AuroraColors.studioWhite,
                                            fontWeight: FontWeight.w700,
                                            fontSize: 15,
                                          ),
                                        )
                                      else
                                        Text(
                                          item.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: AuroraColors.studioWhite,
                                            fontWeight: FontWeight.w600,
                                            fontSize: 15,
                                          ),
                                        ),
                                      if (item.artist?.trim().isNotEmpty ??
                                          false)
                                        Text(
                                          item.artist!,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: AuroraColors.coolGrey,
                                            fontSize: 13,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  tooltip: 'More options',
                                  icon: const Icon(
                                    Icons.more_vert_rounded,
                                    color: AuroraColors.mutedSlate,
                                    size: 19,
                                  ),
                                  onPressed: () => _showQuickActionsMenu(
                                    item,
                                    existingSaved,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 8)),
          ],
          const SliverPadding(
            padding: EdgeInsets.fromLTRB(16, 6, 16, 10),
            sliver: SliverToBoxAdapter(
              child: _SectionHeading('Browse moods & languages'),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverGrid.builder(
              addAutomaticKeepAlives: false,
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                mainAxisExtent: 82,
              ),
              itemCount: _browseTiles.length,
              itemBuilder: (BuildContext context, int index) {
                final ({String label, String query}) tile = _browseTiles[index];
                const List<Color> editorialPalette = <Color>[
                  Color(0xFF25374D),
                  Color(0xFF6A352C),
                  Color(0xFF244235),
                  Color(0xFF572536),
                  Color(0xFF5B4021),
                  Color(0xFF2D2E48),
                ];
                final Color tileBase =
                    editorialPalette[index % editorialPalette.length];
                return RepaintBoundary(
                  child: AuroraSpringPressable(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: <Color>[
                              tileBase,
                              Color.lerp(tileBase, Colors.black, 0.24)!,
                            ],
                          ),
                        ),
                        child: Material(
                          type: MaterialType.transparency,
                          child: InkWell(
                            onTap: () => _openBrowseMoodScreen(
                              tile.label,
                              tile.query,
                              tileBase,
                            ),
                            child: SizedBox.expand(
                              child: Stack(
                                children: <Widget>[
                                  Positioned.fill(
                                    child: DecoratedBox(
                                      decoration: BoxDecoration(
                                        gradient: RadialGradient(
                                          center: const Alignment(-0.7, -0.7),
                                          radius: 1.4,
                                          colors: <Color>[
                                            Colors.white.withValues(
                                              alpha: 0.14,
                                            ),
                                            Colors.transparent,
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                  Positioned(
                                    right: -10,
                                    bottom: -10,
                                    child: Transform.rotate(
                                      angle: 0.34,
                                      child: Container(
                                        width: 54,
                                        height: 54,
                                        decoration: BoxDecoration(
                                          color: Colors.white.withValues(
                                            alpha: 0.14,
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            8,
                                          ),
                                        ),
                                        child: Icon(
                                          Icons.music_note_rounded,
                                          color: Colors.white.withValues(
                                            alpha: 0.65,
                                          ),
                                          size: 26,
                                        ),
                                      ),
                                    ),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.all(14),
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: <Widget>[
                                        Expanded(
                                          child: Text(
                                            tile.label,
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontWeight: FontWeight.w800,
                                              fontSize: 15.5,
                                              letterSpacing: -0.2,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          SliverPadding(padding: EdgeInsets.only(bottom: bottomPadding)),
        ],
      );
    }

    if (searchState.isLoading && searchState.results.isEmpty) {
      return const TrackRowSkeletonList(itemCount: 7);
    }

    if (searchState.results.isEmpty) {
      return CustomScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        scrollCacheExtent: const ScrollCacheExtent.pixels(600),
        slivers: <Widget>[
          SliverPadding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, bottomPadding),
            sliver: SliverToBoxAdapter(
              child: AuroraGlassCard(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    const Icon(
                      Icons.music_off_rounded,
                      size: 38,
                      color: AuroraColors.mutedSlate,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      'No matching songs found',
                      style: Theme.of(context).textTheme.titleMedium,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Check spelling or paste a direct audio link to play right away.',
                      style: Theme.of(context).textTheme.bodyMedium,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 14),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 10,
                      runSpacing: 8,
                      children: <Widget>[
                        AuroraGlassPill(
                          icon: Icons.add_link_rounded,
                          label: 'Paste Link',
                          accentColor: AuroraColors.electricMintCyan,
                          onTap: () => showPasteAnyLinkDialog(
                            context,
                            account: widget.account,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    }

    final ({
      OnlineTrackResult? topResult,
      List<OnlineTrackResult> songs,
      List<OnlineTrackResult> related,
      List<OnlineTrackResult> remixes,
      bool hasTier1TopResult,
    })
    partitioned = StrictQueryRelevanceFilter.partitionByTier(
      trimmedQuery,
      searchState.results,
    );

    final List<OnlineTrackResult> orderedForQueue = <OnlineTrackResult>[
      if (partitioned.topResult != null) partitioned.topResult!,
      ...partitioned.songs,
      ...partitioned.related,
      ...partitioned.remixes,
    ];
    final List<PlayableTrack> queueItems = orderedForQueue
        .map(
          (OnlineTrackResult r) => onlineResultToPlayableTrack(
            r,
            cloudType: widget.account.cloudType,
            savedTrack:
                savedByRemoteId[LibraryRepository.onlineRemoteFileId(r)],
          ),
        )
        .toList(growable: false);

    final OnlineTrackResult topResult = partitioned.topResult!;
    final List<OnlineTrackResult> remainingPrimary = partitioned.songs;
    final List<OnlineTrackResult> highlightPool = <OnlineTrackResult>[
      if (partitioned.topResult != null &&
          StrictQueryRelevanceFilter.classifyTier(
                trimmedQuery,
                partitioned.topResult!,
              ) !=
              SearchResultTier.derivativeRemix)
        partitioned.topResult!,
      ...partitioned.songs,
      ...partitioned.related,
    ];
    final List<OnlineTrackResult> effectiveHighlightSource =
        highlightPool.isNotEmpty ? highlightPool : orderedForQueue;

    final List<({String name, String? id, String? art})> artists =
        searchState.artists.isNotEmpty
        ? searchState.artists
              .map(
                (OnlineArtistHighlight a) =>
                    (name: a.name, id: a.artistId, art: a.artworkUrl),
              )
              .toList(growable: false)
        : _extractDistinctArtists(effectiveHighlightSource);
    final bool prioritizeArtistStrip =
        artists.isNotEmpty &&
        StrictQueryRelevanceFilter.isArtistMatch(
          searchState.correctedQuery ?? trimmedQuery,
          topResult,
        );
    final List<({String name, String? artist, String? id, String? art})>
    albums = searchState.albums.isNotEmpty
        ? searchState.albums
              .map(
                (OnlineAlbumHighlight a) => (
                  name: a.title,
                  artist: a.artist,
                  id: a.albumId,
                  art: a.artworkUrl,
                ),
              )
              .toList(growable: false)
        : _extractDistinctAlbums(effectiveHighlightSource);

    final bool showFooter =
        searchState.hasMore ||
        searchState.isLoadingMore ||
        searchState.loadMoreError != null;

    final OnlineSearchCategory cat = searchState.categoryFilter;

    if (cat == OnlineSearchCategory.songs) {
      return CustomScrollView(
        controller: _scrollController,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        scrollCacheExtent: const ScrollCacheExtent.pixels(600),
        slivers: <Widget>[
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            sliver: SliverList.builder(
              addAutomaticKeepAlives: false,
              itemCount: orderedForQueue.length,
              itemBuilder: (BuildContext context, int index) {
                return _buildSearchRow(
                  item: orderedForQueue[index],
                  queueItems: queueItems,
                  queueIndex: index,
                  currentRemoteFileId: currentRemoteFileId,
                  isPlaybackPlaying: isPlaybackPlaying,
                  savedByRemoteId: savedByRemoteId,
                  savedIndex: savedIndex,
                );
              },
            ),
          ),
          if (showFooter)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              sliver: SliverToBoxAdapter(
                child: _PaginationFooter(
                  isLoadingMore: searchState.isLoadingMore,
                  loadMoreError: searchState.loadMoreError,
                  onLoadMore: searchController.loadMore,
                ),
              ),
            ),
          SliverPadding(padding: EdgeInsets.only(bottom: bottomPadding)),
        ],
      );
    }

    if (cat == OnlineSearchCategory.artists) {
      final List<OnlineArtistHighlight> artistCards =
          searchState.artists.isNotEmpty
          ? searchState.artists
          : artists
                .map(
                  (a) => OnlineArtistHighlight(
                    name: a.name,
                    artistId: a.id,
                    artworkUrl: a.art,
                  ),
                )
                .toList(growable: false);
      return CustomScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        scrollCacheExtent: const ScrollCacheExtent.pixels(600),
        slivers: <Widget>[
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
            sliver: SliverList.builder(
              itemCount: artistCards.length,
              itemBuilder: (BuildContext context, int index) {
                final OnlineArtistHighlight artist = artistCards[index];
                return ListTile(
                  contentPadding: const EdgeInsets.symmetric(vertical: 4),
                  leading: OnlineTrackArtwork(
                    artworkUrl: artist.artworkUrl,
                    size: 52,
                    isCircular: true,
                    cacheSize: 128,
                  ),
                  title: Text(
                    artist.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: AuroraColors.crispLight,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: artist.trackCount > 0
                      ? Text(
                          '${artist.trackCount} matching tracks',
                          style: const TextStyle(
                            color: AuroraColors.mutedSlate,
                            fontSize: 12,
                          ),
                        )
                      : null,
                  trailing: const Icon(
                    Icons.chevron_right_rounded,
                    color: AuroraColors.mutedSlate,
                  ),
                  onTap: () => _openArtistView(
                    artist: artist.name,
                    artistId: artist.artistId,
                    art: artist.artworkUrl,
                  ),
                );
              },
            ),
          ),
          SliverPadding(padding: EdgeInsets.only(bottom: bottomPadding)),
        ],
      );
    }

    if (cat == OnlineSearchCategory.albums) {
      final List<OnlineAlbumHighlight> albumCards =
          searchState.albums.isNotEmpty
          ? searchState.albums
          : albums
                .map(
                  (a) => OnlineAlbumHighlight(
                    title: a.name,
                    artist: a.artist,
                    albumId: a.id,
                    artworkUrl: a.art,
                  ),
                )
                .toList(growable: false);
      return CustomScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        scrollCacheExtent: const ScrollCacheExtent.pixels(600),
        slivers: <Widget>[
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
            sliver: SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                mainAxisSpacing: 14,
                crossAxisSpacing: 14,
                childAspectRatio: 0.78,
              ),
              itemCount: albumCards.length,
              itemBuilder: (BuildContext context, int index) {
                final OnlineAlbumHighlight album = albumCards[index];
                return InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => _openAlbumView(
                    album: album.title,
                    artist: album.artist,
                    albumId: album.albumId,
                    art: album.artworkUrl,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(14),
                          child: OnlineTrackArtwork(
                            artworkUrl: album.artworkUrl,
                            size: 160,
                            borderRadius: 14,
                            cacheSize: 320,
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        album.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AuroraColors.crispLight,
                          fontWeight: FontWeight.w600,
                          fontSize: 13,
                        ),
                      ),
                      if (album.artist?.trim().isNotEmpty ?? false)
                        Text(
                          album.artist!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: AuroraColors.mutedSlate,
                            fontSize: 11.5,
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
          SliverPadding(padding: EdgeInsets.only(bottom: bottomPadding)),
        ],
      );
    }

    return CustomScrollView(
      controller: _scrollController,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      scrollCacheExtent: const ScrollCacheExtent.pixels(600),
      slivers: <Widget>[
        // Top Result Hero Card
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const _SectionHeading('Top result'),
                const SizedBox(height: 6),
                _TopResultCard(
                  item: topResult,
                  isCurrent:
                      currentRemoteFileId ==
                      LibraryRepository.onlineRemoteFileId(topResult),
                  isSaved: savedIndex.containsTrack(
                    remoteId: LibraryRepository.onlineRemoteFileId(topResult),
                    title: topResult.title,
                    artist: topResult.artist,
                  ),
                  onPlay: () {
                    HapticFeedback.selectionClick();
                    searchController.dismissSuggestions();
                    _playSearchTrackWithTasteRadio(
                      topResult,
                      savedByRemoteId[LibraryRepository.onlineRemoteFileId(
                        topResult,
                      )],
                    );
                  },
                  onLongPress: () => _showQuickActionsMenu(
                    topResult,
                    savedByRemoteId[LibraryRepository.onlineRemoteFileId(
                      topResult,
                    )],
                  ),
                  onAddToPlaylist: () => _handleSongAction(
                    'add_playlist',
                    topResult,
                    savedByRemoteId[LibraryRepository.onlineRemoteFileId(
                      topResult,
                    )],
                  ),
                  onTapArtist: (topResult.artist?.trim().isNotEmpty ?? false)
                      ? () => _openArtistView(
                          artist: topResult.artist!.split(',').first.trim(),
                          artistId: topResult.artistId,
                          art: topResult.artworkUrl,
                        )
                      : null,
                ),
              ],
            ),
          ),
        ),

        if (prioritizeArtistStrip && artists.isNotEmpty)
          ..._buildArtistsStripSlivers(context, artists),

        // Songs Section
        if (remainingPrimary.isNotEmpty) ...<Widget>[
          const SliverPadding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
            sliver: SliverToBoxAdapter(child: _SectionHeading('Songs')),
          ),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverList.builder(
              addAutomaticKeepAlives: false,
              itemCount: remainingPrimary.length,
              itemBuilder: (BuildContext context, int index) {
                return _buildSearchRow(
                  item: remainingPrimary[index],
                  queueItems: queueItems,
                  queueIndex: index + 1,
                  currentRemoteFileId: currentRemoteFileId,
                  isPlaybackPlaying: isPlaybackPlaying,
                  savedByRemoteId: savedByRemoteId,
                  savedIndex: savedIndex,
                );
              },
            ),
          ),
        ],

        if (!prioritizeArtistStrip && artists.isNotEmpty)
          ..._buildArtistsStripSlivers(context, artists),

        // Albums Strip
        if (albums.isNotEmpty) ...<Widget>[
          const SliverPadding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 6),
            sliver: SliverToBoxAdapter(child: _SectionHeading('Albums')),
          ),
          SliverToBoxAdapter(
            child: SizedBox(
              height: 138,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: albums.length,
                separatorBuilder: (_, _) => const SizedBox(width: 10),
                itemBuilder: (BuildContext context, int index) {
                  final album = albums[index];
                  return SizedBox(
                    width: 104,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => _openAlbumView(
                        album: album.name,
                        artist: album.artist,
                        albumId: album.id,
                        art: album.art,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          OnlineTrackArtwork(
                            artworkUrl: album.art,
                            size: 100,
                            borderRadius: 8,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            album.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: AuroraColors.crispLight,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ],

        if (partitioned.related.isNotEmpty) ...<Widget>[
          const SliverPadding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 4),
            sliver: SliverToBoxAdapter(child: _SectionHeading('Related songs')),
          ),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverList.builder(
              addAutomaticKeepAlives: false,
              itemCount: partitioned.related.length,
              itemBuilder: (BuildContext context, int index) {
                final int queueIdx = 1 + remainingPrimary.length + index;
                return _buildSearchRow(
                  item: partitioned.related[index],
                  queueItems: queueItems,
                  queueIndex: queueIdx,
                  currentRemoteFileId: currentRemoteFileId,
                  isPlaybackPlaying: isPlaybackPlaying,
                  savedByRemoteId: savedByRemoteId,
                  savedIndex: savedIndex,
                );
              },
            ),
          ),
        ],

        if (partitioned.remixes.isNotEmpty) ...<Widget>[
          const SliverPadding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, 4),
            sliver: SliverToBoxAdapter(
              child: _SectionHeading('Remixes & other versions', muted: true),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            sliver: SliverList.builder(
              addAutomaticKeepAlives: false,
              itemCount: partitioned.remixes.length,
              itemBuilder: (BuildContext context, int index) {
                final int queueIdx =
                    1 +
                    remainingPrimary.length +
                    partitioned.related.length +
                    index;
                return _buildSearchRow(
                  item: partitioned.remixes[index],
                  queueItems: queueItems,
                  queueIndex: queueIdx,
                  currentRemoteFileId: currentRemoteFileId,
                  isPlaybackPlaying: isPlaybackPlaying,
                  savedByRemoteId: savedByRemoteId,
                  savedIndex: savedIndex,
                );
              },
            ),
          ),
        ],

        if (showFooter)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            sliver: SliverToBoxAdapter(
              child: _PaginationFooter(
                isLoadingMore: searchState.isLoadingMore,
                loadMoreError: searchState.loadMoreError,
                onLoadMore: searchController.loadMore,
              ),
            ),
          ),
        SliverPadding(padding: EdgeInsets.only(bottom: bottomPadding)),
      ],
    );
  }

  List<Widget> _buildArtistsStripSlivers(
    BuildContext context,
    List<({String name, String? id, String? art})> artists,
  ) {
    return <Widget>[
      const SliverPadding(
        padding: EdgeInsets.fromLTRB(16, 14, 16, 8),
        sliver: SliverToBoxAdapter(child: _SectionHeading('Artists')),
      ),
      SliverToBoxAdapter(
        child: SizedBox(
          height: 46,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: artists.length,
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemBuilder: (BuildContext context, int index) {
              final artist = artists[index];
              return InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () => _openArtistView(
                  artist: artist.name,
                  artistId: artist.id,
                  art: artist.art,
                ),
                child: Container(
                  padding: const EdgeInsets.fromLTRB(6, 4, 12, 4),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      OnlineTrackArtwork(
                        artworkUrl: artist.art,
                        size: 32,
                        isCircular: true,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        artist.name,
                        style: const TextStyle(
                          color: AuroraColors.crispLight,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    ];
  }

  List<({String name, String? id, String? art})> _extractDistinctArtists(
    List<OnlineTrackResult> items,
  ) {
    final List<({String name, String? id, String? art})> list =
        <({String name, String? id, String? art})>[];
    final Set<String> seen = <String>{};
    for (final OnlineTrackResult item in items) {
      final String raw = (item.artist ?? '').split(',').first.trim();
      if (raw.isEmpty || !seen.add(raw.toLowerCase())) {
        continue;
      }
      list.add((name: raw, id: item.artistId, art: item.artworkUrl));
      if (list.length >= 6) {
        break;
      }
    }
    return list;
  }

  List<({String name, String? artist, String? id, String? art})>
  _extractDistinctAlbums(List<OnlineTrackResult> items) {
    final List<({String name, String? artist, String? id, String? art})> list =
        <({String name, String? artist, String? id, String? art})>[];
    final Set<String> seen = <String>{};
    for (final OnlineTrackResult item in items) {
      final String raw = (item.album ?? '').trim();
      if (raw.isEmpty || !seen.add(raw.toLowerCase())) {
        continue;
      }
      list.add((
        name: raw,
        artist: item.artist,
        id: item.albumId,
        art: item.artworkUrl,
      ));
      if (list.length >= 6) {
        break;
      }
    }
    return list;
  }

  Widget _buildSearchRow({
    required OnlineTrackResult item,
    required List<PlayableTrack> queueItems,
    required int queueIndex,
    required String? currentRemoteFileId,
    required bool isPlaybackPlaying,
    required Map<String, Track> savedByRemoteId,
    required SavedCollectionIndex savedIndex,
  }) {
    final String remoteId = LibraryRepository.onlineRemoteFileId(item);
    final Track? existingSaved = savedByRemoteId[remoteId];
    final bool isSaved =
        (existingSaved?.isFavorite ?? false) ||
        savedIndex.containsTrack(
          remoteId: remoteId,
          title: item.title,
          artist: item.artist,
        );
    final bool isCurrent = currentRemoteFileId == remoteId;
    final String? subtitle = item.searchSubtitle;

    return RepaintBoundary(
      key: ValueKey<String>('search-$remoteId'),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: AuroraTrackSwipeRow(
          dismissKey: ValueKey<String>('search-dismiss-$remoteId'),
          rightLabel: 'Play Next',
          rightIcon: Icons.playlist_play_rounded,
          leftLabel: isSaved ? 'Saved' : 'Add to Playlist',
          leftIcon: isSaved
              ? Icons.check_circle_rounded
              : Icons.playlist_add_rounded,
          onSwipeRight: () =>
              _handleSongAction('play_next', item, existingSaved),
          onSwipeLeft: () =>
              _handleSongAction('add_playlist', item, existingSaved),
          child: AuroraSpringPressable(
            child: GestureDetector(
              onLongPressStart: (_) {
                HapticFeedback.selectionClick();
                ref.read(audioPreviewServiceProvider).startPreview(item);
              },
              onLongPressEnd: (_) {
                ref.read(audioPreviewServiceProvider).stopPreview();
              },
              onLongPressCancel: () {
                ref.read(audioPreviewServiceProvider).stopPreview();
              },
              child: Material(
                color: isCurrent
                    ? Theme.of(context).colorScheme.surface
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
                child: InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () {
                    HapticFeedback.selectionClick();
                    ref
                        .read(onlineSearchControllerProvider.notifier)
                        .dismissSuggestions();
                    _playSearchTrackWithTasteRadio(item, existingSaved);
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 7,
                    ),
                    child: Row(
                      children: <Widget>[
                        Stack(
                          alignment: Alignment.center,
                          children: <Widget>[
                            DecoratedBox(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: OnlineTrackArtwork(
                                artworkUrl: item.artworkUrl,
                                size: 52,
                                borderRadius: 8,
                              ),
                            ),
                            if (isCurrent)
                              Container(
                                width: 52,
                                height: 52,
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.54),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Center(
                                  child: AnimatedMiniEqualizer(
                                    isPlaying: isPlaybackPlaying,
                                    size: 18,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              if (isCurrent)
                                MarqueeText(
                                  item.title,
                                  style: const TextStyle(
                                    color: AuroraColors.studioWhite,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 15,
                                  ),
                                )
                              else
                                Text(
                                  item.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: AuroraColors.studioWhite,
                                    fontWeight: FontWeight.w600,
                                    fontSize: 15,
                                  ),
                                ),
                              const SizedBox(height: 3),
                              Row(
                                children: <Widget>[
                                  if (subtitle != null)
                                    Expanded(
                                      child: Text(
                                        subtitle,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: AuroraColors.coolGrey,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ),
                                  if (item.durationMs != null) ...<Widget>[
                                    if (subtitle != null)
                                      const Text(
                                        ' • ',
                                        style: TextStyle(
                                          color: AuroraColors.coolGrey,
                                          fontSize: 12,
                                        ),
                                      ),
                                    Text(
                                      formatTrackDuration(
                                        Duration(
                                          milliseconds: item.durationMs!,
                                        ),
                                      ),
                                      style: const TextStyle(
                                        color: AuroraColors.coolGrey,
                                        fontSize: 12,
                                        fontFeatures: tabularNumericFeatures,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: isSaved
                              ? 'Saved in collection'
                              : 'Add to Playlist',
                          icon: Icon(
                            isSaved
                                ? Icons.check_circle_rounded
                                : Icons.playlist_add_rounded,
                            color: isSaved
                                ? AuroraColors.statusEmerald
                                : AuroraColors.coolGrey,
                          ),
                          onPressed: () => _handleSongAction(
                            'add_playlist',
                            item,
                            existingSaved,
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: 'More options',
                          icon: const Icon(
                            Icons.more_vert_rounded,
                            color: AuroraColors.mutedSlate,
                          ),
                          onPressed: () =>
                              _showQuickActionsMenu(item, existingSaved),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading(this.label, {this.muted = false});

  final String label;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: TextStyle(
        color: muted ? AuroraColors.coolGrey : AuroraColors.studioWhite,
        fontSize: muted ? 15 : 18,
        fontWeight: muted ? FontWeight.w600 : FontWeight.w700,
        letterSpacing: muted ? -0.2 : -0.3,
      ),
    );
  }
}

class _TopResultCard extends ConsumerWidget {
  const _TopResultCard({
    required this.item,
    required this.isCurrent,
    required this.isSaved,
    required this.onPlay,
    required this.onLongPress,
    required this.onAddToPlaylist,
    this.onTapArtist,
  });

  final OnlineTrackResult item;
  final bool isCurrent;
  final bool isSaved;
  final VoidCallback onPlay;
  final VoidCallback onLongPress;
  final VoidCallback onAddToPlaylist;
  final VoidCallback? onTapArtist;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final Color? artAccent = ref
        .watch(artworkAccentColorProvider(item.artworkUrl))
        .value;
    final Color surface = Theme.of(context).colorScheme.surface;
    final Color cardTint = artAccent != null
        ? Color.lerp(artAccent, surface, 0.68)!
        : surface;

    return AuroraSpringPressable(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: <Color>[cardTint, surface],
            ),
            border: Border.all(
              color: AuroraColors.hairlineDivider,
              width: 0.75,
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: onPlay,
              onLongPress: onLongPress,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: <Widget>[
                    OnlineTrackArtwork(
                      artworkUrl: item.artworkUrl,
                      size: 74,
                      borderRadius: 10,
                      cacheSize: 152,
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            item.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: AuroraColors.studioWhite,
                              fontWeight: FontWeight.w700,
                              fontSize: 17.5,
                              letterSpacing: -0.3,
                            ),
                          ),
                          if (item.searchSubtitle != null) ...<Widget>[
                            const SizedBox(height: 4),
                            GestureDetector(
                              onTap: onTapArtist,
                              child: Text(
                                item.searchSubtitle!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: AuroraColors.coolGrey,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    AuroraIconCapsule(
                      tooltip: isSaved
                          ? 'Saved in collection'
                          : 'Add to Playlist',
                      icon: isSaved
                          ? Icons.check_circle_rounded
                          : Icons.add_rounded,
                      iconColor: isSaved
                          ? AuroraColors.statusEmerald
                          : AuroraColors.studioWhite,
                      size: 38,
                      iconSize: 20,
                      onPressed: onAddToPlaylist,
                    ),
                    const SizedBox(width: 8),
                    Container(
                      width: 44,
                      height: 44,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        color: AuroraColors.studioWhite,
                      ),
                      child: IconButton(
                        tooltip: 'Play Top Result',
                        padding: EdgeInsets.zero,
                        icon: const Icon(
                          Icons.play_arrow_rounded,
                          color: AuroraColors.studioCanvas,
                          size: 26,
                        ),
                        onPressed: onPlay,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PaginationFooter extends StatelessWidget {
  const _PaginationFooter({
    required this.isLoadingMore,
    required this.loadMoreError,
    required this.onLoadMore,
  });

  final bool isLoadingMore;
  final String? loadMoreError;
  final VoidCallback onLoadMore;

  @override
  Widget build(BuildContext context) {
    if (isLoadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 14),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            ShimmerBox(width: 24, height: 14, borderRadius: 7),
            SizedBox(width: 10),
            Text(
              'Loading more songs...',
              style: TextStyle(color: AuroraColors.mutedSlate, fontSize: 12),
            ),
          ],
        ),
      );
    }

    if (loadMoreError != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Column(
          children: <Widget>[
            Text(
              loadMoreError!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: AuroraColors.errorCoral,
                fontSize: 12,
              ),
            ),
            const SizedBox(height: 8),
            AuroraGlassPill(
              icon: Icons.refresh_rounded,
              label: 'Retry More',
              accentColor: AuroraColors.electricMintCyan,
              onTap: onLoadMore,
            ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Center(
        child: AuroraGlassPill(
          icon: Icons.expand_more_rounded,
          label: 'Load More Songs',
          accentColor: AuroraColors.electricMintCyan,
          onTap: onLoadMore,
        ),
      ),
    );
  }
}
