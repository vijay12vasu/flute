import 'dart:async';
import 'dart:io' as io;
import 'dart:ui';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/flute_icons.dart';

import '../../../audio/audio_preview_service.dart';
import '../../../audio/playable_track.dart';
import '../../../audio/playback_providers.dart';
import '../../../core/database/app_database.dart';
import '../../../core/database/playlist_repository.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/services/native_device_features.dart';
import '../../../core/services/playlist_share_codec.dart';
import '../../../core/theme/artwork_accent_extractor.dart';
import '../../../core/theme/aurora_colors.dart';
import '../../../core/widgets/aurora_glass.dart';
import '../../../core/widgets/az_side_scrubber.dart';
import '../../../core/widgets/duration_formatter.dart';
import '../../../core/widgets/online_track_artwork.dart';
import '../../../core/widgets/top_floating_pill.dart';
import '../../../online_music/online_music_models.dart';
import '../../../online_music/strict_query_relevance_filter.dart';
import '../../../stream_links/stream_link_models.dart';
import '../../player/presentation/mini_player_bar.dart';
import 'playlist_providers.dart';

/// Detail screen for a single playlist with Play All, Shuffle Play,
/// in-playlist search filter, swipe actions (Play Next / Remove),
/// Swap Stream ("Find Alternate Source"), Select & Play multi-selection,
/// online track cover artwork + artist display, and drag-to-reorder persistence.
class PlaylistDetailScreen extends ConsumerStatefulWidget {
  /// Creates a [PlaylistDetailScreen].
  const PlaylistDetailScreen({
    super.key,
    required this.playlistId,
    required this.account,
  });

  final int playlistId;
  final CloudAccount account;

  @override
  ConsumerState<PlaylistDetailScreen> createState() =>
      _PlaylistDetailScreenState();
}

class _PlaylistDetailScreenState extends ConsumerState<PlaylistDetailScreen> {
  final TextEditingController _filterController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final ValueNotifier<double> _headerCollapse = ValueNotifier<double>(0.0);
  final ValueNotifier<bool> _searchOpenNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<String> _debouncedQueryNotifier = ValueNotifier<String>(
    '',
  );
  final FocusNode _searchFocusNode = FocusNode();
  Timer? _searchDebounce;
  String _indexedTracksSignature = '';
  List<({Track track, String haystack})> _indexedTracks =
      const <({Track track, String haystack})>[];
  bool _selectionMode = false;
  bool _isReordering = false;
  bool _isCleaningPlaylist = false;
  final Set<int> _selectedTrackIds = <int>{};
  List<int>? _frozenMostPlayedOrder;
  List<OnlineTrackResult> _recommendations = <OnlineTrackResult>[];
  bool _loadingRecommendations = false;
  int _recommendationGeneration = 0;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final double next = ((_scrollController.offset - 210.0) / 56.0).clamp(
      0.0,
      1.0,
    );
    if ((next - _headerCollapse.value).abs() > 0.02) {
      _headerCollapse.value = next;
    }
  }

  Future<void> _refreshRecommendations(List<Track> tracks) async {
    if (_loadingRecommendations || tracks.isEmpty) return;
    _loadingRecommendations = true;
    final int generation = ++_recommendationGeneration;
    try {
      final provider = ref.read(onlineMusicProvider);
      final Set<String> existing = tracks
          .map(
            (t) => '${t.title.toLowerCase()}|${(t.artist ?? '').toLowerCase()}',
          )
          .toSet();
      final List<OnlineTrackResult> found = <OnlineTrackResult>[];
      final Set<String> keys = <String>{};
      final List<String> seeds = tracks
          .map((t) => t.artist?.trim() ?? '')
          .where((artist) => artist.isNotEmpty)
          .toSet()
          .take(3)
          .toList(growable: false);
      for (final String seed in seeds) {
        final page = await provider.searchSongs(seed, limit: 8);
        for (final OnlineTrackResult item in page.items) {
          final SearchResultTier tier = StrictQueryRelevanceFilter.classifyTier(
            seed,
            item,
          );
          final String key =
              '${item.title.toLowerCase()}|${(item.artist ?? '').toLowerCase()}';
          if (tier != SearchResultTier.derivativeRemix &&
              !existing.contains(key) &&
              keys.add(key)) {
            found.add(item);
            if (found.length == 5) break;
          }
        }
        if (found.length == 5) break;
      }
      if (mounted && generation == _recommendationGeneration) {
        setState(() => _recommendations = found);
      }
    } catch (_) {
      if (mounted && generation == _recommendationGeneration) {
        setState(() => _recommendations = <OnlineTrackResult>[]);
      }
    } finally {
      _loadingRecommendations = false;
    }
  }

  Future<void> _addRecommendation(OnlineTrackResult item) async {
    final repo = ref.read(libraryRepositoryProvider);
    final Track saved = await repo.addOnlineTrack(
      cloudAccountId: widget.account.id,
      cloudType: widget.account.cloudType,
      track: item,
      inLibrary: false,
    );
    await ref
        .read(playlistRepositoryProvider)
        .addTrackToPlaylist(playlistId: widget.playlistId, trackId: saved.id);
    await triggerPlaylistBackupBestEffort(ref, widget.account.cloudType);
    if (!mounted) return;
    setState(() => _recommendations.remove(item));
    showTopFloatingPill(
      context,
      message: 'Added to playlist',
      icon: FluteIcons.done,
      actionLabel: 'Undo',
      onAction: () async {
        await ref
            .read(playlistRepositoryProvider)
            .removeTrackFromPlaylist(
              playlistId: widget.playlistId,
              trackId: saved.id,
            );
        await triggerPlaylistBackupBestEffort(ref, widget.account.cloudType);
      },
    );
  }

  Future<void> _cleanDuplicatesAndHeal(
    BuildContext context,
    PlaylistDetail detail,
    PlaylistRepository repo,
  ) async {
    if (_isCleaningPlaylist) {
      return;
    }
    setState(() => _isCleaningPlaylist = true);
    try {
      final onlineProvider = ref.read(onlineMusicProvider);
      final result = await repo.cleanDuplicatesAndHealStreams(
        playlistId: widget.playlistId,
        healOnlineTrack: (Track t) async {
          final String q = t.artist?.trim().isNotEmpty == true
              ? '${t.title} ${t.artist}'
              : t.title;
          final page = await onlineProvider.searchSongs(q, limit: 3);
          if (page.items.isEmpty) {
            return null;
          }
          final OnlineTrackResult best = page.items.first;
          return (
            title: best.title,
            artist: best.artist,
            artworkUrl: best.artworkUrl,
            sourceProvider: best.providerId,
            sourceUrl: best.encryptedMediaUrl,
            durationMs: best.durationMs,
          );
        },
      );
      await triggerPlaylistBackupBestEffort(ref, widget.account.cloudType);
      if (context.mounted) {
        final String msg =
            (result.duplicatesRemoved == 0 && result.streamsHealed == 0)
            ? 'Playlist already spotless — no duplicates found'
            : 'Removed ${result.duplicatesRemoved} duplicates • Healed ${result.streamsHealed} streams';
        showTopFloatingPill(context, message: msg, icon: FluteIcons.sparkle);
      }
    } finally {
      if (mounted) {
        setState(() => _isCleaningPlaylist = false);
      }
    }
  }

  Future<void> _openPlaylistSettingsSheet(
    BuildContext context,
    PlaylistDetail detail,
    PlaylistRepository repo,
  ) async {
    final bool isPureBlack =
        Theme.of(context).scaffoldBackgroundColor == AuroraColors.pitchBlack;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: isPureBlack
          ? const Color(0xFF0A0A0A)
          : const Color(0xFF141418),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      showDragHandle: true,
      builder: (BuildContext sheetContext) {
        return Consumer(
          builder: (BuildContext ctx, WidgetRef sheetRef, _) {
            final PlaylistDetail live =
                sheetRef
                    .watch(playlistDetailProvider(widget.playlistId))
                    .value ??
                detail;
            final bool sortMostPlayed =
                live.playlist.sortMostPlayed ||
                live.playlist.sortMode == PlaylistSortModes.mostPlayed;
            final List<String> coverUrls = live.tracks
                .map((Track t) => t.artworkUrl?.trim() ?? '')
                .where((String u) => u.isNotEmpty)
                .toSet()
                .take(4)
                .toList(growable: false);
            final Color cardSurface = isPureBlack
                ? const Color(0xFF121215)
                : const Color(0xFF1B1B20);

            return SafeArea(
              top: false,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.90,
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                        child: Row(
                          children: <Widget>[
                            _PlaylistHeaderArtwork(
                              coverUrls: coverUrls,
                              customCoverPath: live.playlist.customCoverPath,
                              size: 40,
                              borderRadius: 8,
                              showShadow: false,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    live.playlist.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: AuroraColors.studioWhite,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 15.5,
                                      letterSpacing: -0.2,
                                    ),
                                  ),
                                  const SizedBox(height: 1),
                                  Text(
                                    '${live.tracks.length} ${live.tracks.length == 1 ? 'song' : 'songs'}',
                                    style: const TextStyle(
                                      color: Color(0xFF9A9AA6),
                                      fontSize: 12,
                                      fontFeatures: tabularNumericFeatures,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      const _PlaylistSettingsGroupLabel('ORDER & PLAYBACK'),
                      _PlaylistSettingsCard(
                        surfaceColor: cardSurface,
                        children: <Widget>[
                          Material(
                            type: MaterialType.transparency,
                            child: InkWell(
                              onTap: () async {
                                final bool next = !sortMostPlayed;
                                HapticFeedback.selectionClick();
                                if (mounted) {
                                  setState(() => _frozenMostPlayedOrder = null);
                                }
                                if (next && _isReordering && mounted) {
                                  setState(() => _isReordering = false);
                                }
                                await repo.setPlaylistSortMostPlayed(
                                  playlistId: widget.playlistId,
                                  enabled: next,
                                );
                                await triggerPlaylistBackupBestEffort(
                                  ref,
                                  widget.account.cloudType,
                                );
                              },
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  14,
                                  8,
                                  12,
                                  8,
                                ),
                                child: Row(
                                  children: <Widget>[
                                    const _PlaylistSettingsBadge(
                                      icon: FluteIcons.trend,
                                    ),
                                    const SizedBox(width: 12),
                                    const Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: <Widget>[
                                          Text(
                                            'Sort by Most Played',
                                            style: TextStyle(
                                              color: AuroraColors.studioWhite,
                                              fontWeight: FontWeight.w600,
                                              fontSize: 14,
                                            ),
                                          ),
                                          SizedBox(height: 1),
                                          Text(
                                            'Orders by your top listens (5+ sec plays only)',
                                            style: TextStyle(
                                              color: Color(0xFF9A9AA6),
                                              fontSize: 11.5,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Switch.adaptive(
                                      value: sortMostPlayed,
                                      activeTrackColor:
                                          AuroraColors.studioWhite,
                                      activeThumbColor:
                                          AuroraColors.studioCanvas,
                                      onChanged: (bool enabled) async {
                                        HapticFeedback.selectionClick();
                                        if (mounted) {
                                          setState(
                                            () => _frozenMostPlayedOrder = null,
                                          );
                                        }
                                        if (enabled &&
                                            _isReordering &&
                                            mounted) {
                                          setState(() => _isReordering = false);
                                        }
                                        await repo.setPlaylistSortMostPlayed(
                                          playlistId: widget.playlistId,
                                          enabled: enabled,
                                        );
                                        await triggerPlaylistBackupBestEffort(
                                          ref,
                                          widget.account.cloudType,
                                        );
                                      },
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          const Divider(height: 1),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
                            child: Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: <Widget>[
                                for (final String mode in const <String>[
                                  PlaylistSortModes.custom,
                                  PlaylistSortModes.recent,
                                  PlaylistSortModes.title,
                                  PlaylistSortModes.artist,
                                  PlaylistSortModes.mostPlayed,
                                ])
                                  AuroraFilterCapsule(
                                    label: PlaylistSortModes.label(mode),
                                    selected: live.playlist.sortMode == mode,
                                    onTap: () async {
                                      await repo.setPlaylistSortMode(
                                        playlistId: widget.playlistId,
                                        sortMode: mode,
                                      );
                                      await triggerPlaylistBackupBestEffort(
                                        ref,
                                        widget.account.cloudType,
                                      );
                                    },
                                  ),
                              ],
                            ),
                          ),
                          const Divider(height: 1),
                          _PlaylistSettingsRow(
                            icon: FluteIcons.drag,
                            title: 'Reorder Songs',
                            subtitle: 'Arrange track order manually',
                            showChevron: true,
                            onTap: () async {
                              HapticFeedback.selectionClick();
                              Navigator.of(sheetContext).pop();
                              if (_debouncedQueryNotifier.value
                                      .trim()
                                      .isNotEmpty ||
                                  _filterController.text.isNotEmpty) {
                                _clearPlaylistSearchQuery();
                              }
                              if (sortMostPlayed) {
                                await repo.setPlaylistSortMostPlayed(
                                  playlistId: widget.playlistId,
                                  enabled: false,
                                );
                              }
                              if (mounted) {
                                setState(() => _isReordering = true);
                              }
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      const _PlaylistSettingsGroupLabel('MANAGE PLAYLIST'),
                      _PlaylistSettingsCard(
                        surfaceColor: cardSurface,
                        children: <Widget>[
                          if (live.tracks.isNotEmpty) ...<Widget>[
                            _PlaylistSettingsRow(
                              icon: FluteIcons.checklist,
                              title: 'Select Songs',
                              subtitle: 'Pick tracks to play or remove',
                              showChevron: true,
                              onTap: () {
                                Navigator.of(sheetContext).pop();
                                _enterSelectionMode();
                              },
                            ),
                            const Divider(height: 1),
                          ],
                          _PlaylistSettingsRow(
                            icon: FluteIcons.playlistAdd,
                            title: 'Add Songs',
                            subtitle: 'Add from your saved songs & Favorites',
                            showChevron: true,
                            onTap: () async {
                              Navigator.of(sheetContext).pop();
                              await _openAddSongsSheet(
                                context,
                                ref,
                                existingTracks: live.tracks,
                              );
                            },
                          ),
                          const Divider(height: 1),
                          _PlaylistSettingsRow(
                            icon: FluteIcons.share,
                            title: 'Share Playlist',
                            subtitle: 'Song list or import code',
                            showChevron: true,
                            onTap: () {
                              Navigator.of(sheetContext).pop();
                              _openSharePlaylistSheet(context, live);
                            },
                          ),
                          const Divider(height: 1),
                          _PlaylistSettingsRow(
                            icon: Icons.drive_file_rename_outline_rounded,
                            title: 'Rename Playlist',
                            subtitle: live.playlist.name,
                            showChevron: true,
                            onTap: () async {
                              Navigator.of(sheetContext).pop();
                              await _promptRenamePlaylist(context, live, repo);
                            },
                          ),
                          const Divider(height: 1),
                          _PlaylistSettingsRow(
                            icon: FluteIcons.image,
                            title: 'Choose Custom Cover',
                            subtitle: live.playlist.customCoverPath != null
                                ? 'Custom image active'
                                : 'Pick an image from device',
                            showChevron: true,
                            onTap: () async {
                              Navigator.of(sheetContext).pop();
                              await _pickCustomCover(repo);
                            },
                          ),
                          if (live.playlist.customCoverPath != null) ...<Widget>[
                            const Divider(height: 1),
                            _PlaylistSettingsRow(
                              icon: FluteIcons.grid,
                              title: 'Use 2×2 Auto Mosaic',
                              subtitle: 'Restore artwork grid cover',
                              onTap: () async {
                                Navigator.of(sheetContext).pop();
                                await repo.setPlaylistCustomCover(
                                  playlistId: widget.playlistId,
                                  coverPath: null,
                                );
                              },
                            ),
                          ],
                          if (live.hiddenTracks.isNotEmpty) ...<Widget>[
                            const Divider(height: 1),
                            _PlaylistSettingsRow(
                              icon: FluteIcons.eye,
                              title:
                                  'Hidden Songs (${live.hiddenTracks.length})',
                              subtitle: 'Manage hidden tracks in this playlist',
                              showChevron: true,
                              onTap: () async {
                                Navigator.of(sheetContext).pop();
                                await _openHiddenTracksDialog(
                                  context,
                                  repo,
                                  live.hiddenTracks,
                                );
                              },
                            ),
                          ],
                          const Divider(height: 1),
                          _PlaylistSettingsRow(
                            icon: FluteIcons.sparkle,
                            title: 'Clean Duplicates & Heal Streams',
                            subtitle:
                                'Remove repeated tracks & refresh broken links',
                            onTap: () async {
                              Navigator.of(sheetContext).pop();
                              await _cleanDuplicatesAndHeal(
                                context,
                                live,
                                repo,
                              );
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      _PlaylistSettingsCard(
                        surfaceColor: cardSurface,
                        children: <Widget>[
                          _PlaylistSettingsRow(
                            icon: FluteIcons.delete,
                            title: 'Delete Playlist',
                            isDestructive: true,
                            onTap: () async {
                              Navigator.of(sheetContext).pop();
                              await _confirmAndDeletePlaylist(
                                context,
                                live,
                                repo,
                              );
                            },
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _promptRenamePlaylist(
    BuildContext context,
    PlaylistDetail detail,
    PlaylistRepository repo,
  ) async {
    final TextEditingController controller = TextEditingController(
      text: detail.playlist.name,
    );
    String? nextName;
    try {
      nextName = await showDialog<String>(
        context: context,
        builder: (BuildContext dialogContext) {
          return AlertDialog(
            backgroundColor: AuroraColors.frostedGlass,
            title: const Text('Rename Playlist'),
            content: TextField(
              controller: controller,
              autofocus: true,
              textInputAction: TextInputAction.done,
              onSubmitted: (String value) =>
                  Navigator.of(dialogContext).pop(value),
              decoration: const InputDecoration(hintText: 'Playlist name'),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Cancel'),
              ),
              TextButton(
                onPressed: () =>
                    Navigator.of(dialogContext).pop(controller.text),
                child: const Text('Save'),
              ),
            ],
          );
        },
      );
    } finally {
      controller.dispose();
    }
    final String trimmed = nextName?.trim() ?? '';
    if (trimmed.isEmpty || trimmed == detail.playlist.name) {
      return;
    }
    await repo.renamePlaylist(playlistId: widget.playlistId, name: trimmed);
    await triggerPlaylistBackupBestEffort(ref, widget.account.cloudType);
    if (context.mounted) {
      showTopFloatingPill(
        context,
        message: 'Renamed to "$trimmed"',
        icon: Icons.check_circle_outline_rounded,
      );
    }
  }

  Future<void> _confirmAndDeletePlaylist(
    BuildContext context,
    PlaylistDetail detail,
    PlaylistRepository repo,
  ) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        backgroundColor: Theme.of(dialogContext).colorScheme.surface,
        title: Text("Delete '${detail.playlist.name}'?"),
        content: const Text(
          'This removes the playlist and its song order. Saved tracks stay in your account backup.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text(
              'Delete Playlist',
              style: TextStyle(color: AuroraColors.errorCoral),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    await repo.deletePlaylist(widget.playlistId);
    await triggerPlaylistBackupBestEffort(ref, widget.account.cloudType);
    if (!context.mounted) return;
    showTopFloatingPill(
      context,
      message: 'Deleted "${detail.playlist.name}"',
      icon: FluteIcons.delete,
    );
    Navigator.of(context).pop();
  }

  Future<void> _openSharePlaylistSheet(
    BuildContext context,
    PlaylistDetail detail,
  ) async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (BuildContext sheetContext) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 4, 20, 10),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Share Playlist',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                ),
              ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(FluteIcons.share),
              title: const Text('Share Clean Song List'),
              onTap: () async {
                final StringBuffer text = StringBuffer(
                  '🎵 ${detail.playlist.name} (${detail.tracks.length} songs)',
                );
                for (int i = 0; i < detail.tracks.length; i++) {
                  final Track track = detail.tracks[i];
                  final String artist = track.artist?.trim() ?? '';
                  text.write(
                    '\n${i + 1}. ${track.title}${artist.isEmpty ? '' : ' — $artist'}',
                  );
                }
                Navigator.of(sheetContext).pop();
                await NativeDeviceFeatures.instance.shareText(
                  text: text.toString(),
                  subject: detail.playlist.name,
                );
              },
            ),
            ListTile(
              leading: const Icon(FluteIcons.link),
              title: const Text('Copy Flute Import Code'),
              onTap: () async {
                final String code = PlaylistShareCodec.encode(
                  name: detail.playlist.name,
                  tracks: detail.tracks
                      .map(
                        (track) => PlaylistShareEntry(
                          title: track.title,
                          artist: track.artist,
                          durationMs: track.durationMs,
                          provider: track.sourceProvider,
                          trackKey: track.remoteFileId,
                        ),
                      )
                      .toList(growable: false),
                );
                await Clipboard.setData(ClipboardData(text: code));
                if (sheetContext.mounted) Navigator.of(sheetContext).pop();
                if (context.mounted) {
                  showTopFloatingPill(
                    context,
                    message: 'Playlist import code copied',
                    icon: FluteIcons.done,
                  );
                }
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _headerCollapse.dispose();
    _searchOpenNotifier.dispose();
    _debouncedQueryNotifier.dispose();
    _searchFocusNode.dispose();
    _filterController.dispose();
    super.dispose();
  }

  void _setSearchOpen(bool open) {
    if (open) {
      if (_isReordering) {
        setState(() => _isReordering = false);
      }
      _searchOpenNotifier.value = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _searchOpenNotifier.value) {
          _searchFocusNode.requestFocus();
        }
      });
      return;
    }
    _searchDebounce?.cancel();
    _searchFocusNode.unfocus();
    _filterController.clear();
    _debouncedQueryNotifier.value = '';
    _searchOpenNotifier.value = false;
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    if (value.trim().isEmpty) {
      _debouncedQueryNotifier.value = '';
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 100), () {
      if (mounted) {
        _debouncedQueryNotifier.value = value;
      }
    });
  }

  void _clearPlaylistSearchQuery() {
    _searchDebounce?.cancel();
    _filterController.clear();
    _debouncedQueryNotifier.value = '';
  }

  void _syncSearchIndex(List<Track> allTracks) {
    final String sig = allTracks
        .map(
          (Track t) => '${t.id}:${t.title}:${t.artist ?? ''}:${t.album ?? ''}',
        )
        .join('\u0001');
    if (sig == _indexedTracksSignature) return;
    _indexedTracksSignature = sig;
    _indexedTracks = allTracks
        .map(
          (Track track) => (
            track: track,
            haystack:
                '${track.title}\u0000${track.artist ?? ''}\u0000${track.album ?? ''}'
                    .toLowerCase(),
          ),
        )
        .toList(growable: false);
  }

  Future<void> _pickCustomCover(PlaylistRepository repo) async {
    try {
      final List<PlatformFile> picked = await FilePicker.pickFiles(
        type: FileType.image,
      );
      final String? path = picked.firstOrNull?.path;
      if (path == null || path.trim().isEmpty || !mounted) {
        return;
      }
      await repo.setPlaylistCustomCover(
        playlistId: widget.playlistId,
        coverPath: path.trim(),
      );
      await triggerPlaylistBackupBestEffort(ref, widget.account.cloudType);
      if (mounted) {
        showTopFloatingPill(
          context,
          message: 'Playlist cover updated',
          icon: FluteIcons.image,
        );
      }
    } catch (_) {}
  }

  Future<void> _openHiddenTracksDialog(
    BuildContext context,
    PlaylistRepository repo,
    List<Track> hiddenTracks,
  ) async {
    await showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          backgroundColor: Theme.of(dialogContext).colorScheme.surface,
          title: const Text('Hidden Songs in Playlist'),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: hiddenTracks.length,
              itemBuilder: (_, int i) {
                final Track t = hiddenTracks[i];
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    t.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: TextButton(
                    onPressed: () async {
                      await repo.unhideTrackInPlaylist(
                        playlistId: widget.playlistId,
                        trackId: t.id,
                      );
                      await triggerPlaylistBackupBestEffort(
                        ref,
                        widget.account.cloudType,
                      );
                      if (dialogContext.mounted) {
                        Navigator.of(dialogContext).pop();
                      }
                    },
                    child: const Text('Unhide'),
                  ),
                );
              },
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Close'),
            ),
          ],
        );
      },
    );
  }

  void _enterSelectionMode([int? initialTrackId]) {
    setState(() {
      _selectionMode = true;
      if (initialTrackId != null) {
        _selectedTrackIds.add(initialTrackId);
      }
    });
  }

  void _exitSelectionMode() {
    setState(() {
      _selectionMode = false;
      _selectedTrackIds.clear();
    });
  }

  void _toggleSelected(int trackId) {
    setState(() {
      if (_selectedTrackIds.contains(trackId)) {
        _selectedTrackIds.remove(trackId);
      } else {
        _selectedTrackIds.add(trackId);
      }
    });
  }

  List<Track> _applyFilter(List<Track> allTracks, String rawQuery) {
    final String q = rawQuery.trim().toLowerCase();
    if (q.isEmpty) {
      return allTracks;
    }
    _syncSearchIndex(allTracks);
    return _indexedTracks
        .where(
          (({Track track, String haystack}) entry) =>
              entry.haystack.contains(q),
        )
        .map((({Track track, String haystack}) entry) => entry.track)
        .toList(growable: false);
  }

  List<Track> _tracksInStableMostPlayedOrder(PlaylistDetail detail) {
    final bool enabled =
        detail.playlist.sortMostPlayed ||
        detail.playlist.sortMode == PlaylistSortModes.mostPlayed;
    if (!enabled) {
      _frozenMostPlayedOrder = null;
      return detail.tracks;
    }
    final List<int> incomingIds = detail.tracks.map((Track t) => t.id).toList();
    final List<int> currentOrder = _frozenMostPlayedOrder ?? incomingIds;
    final Set<int> presentIds = incomingIds.toSet();
    final List<int> reconciled = currentOrder
        .where(presentIds.contains)
        .toList();
    final Set<int> orderedIds = reconciled.toSet();
    reconciled.addAll(incomingIds.where((int id) => orderedIds.add(id)));
    _frozenMostPlayedOrder = reconciled;
    final Map<int, Track> byId = <int, Track>{
      for (final Track track in detail.tracks) track.id: track,
    };
    return List<Track>.unmodifiable(
      reconciled.map((int id) => byId[id]).whereType<Track>(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final AsyncValue<PlaylistDetail?> detailAsync = ref.watch(
      playlistDetailProvider(widget.playlistId),
    );

    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: AuroraScaffoldBackground(
        child: detailAsync.when(
          loading: () => const Center(
            child: CircularProgressIndicator(color: AuroraColors.studioWhite),
          ),
          error: (Object error, _) => Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                'Failed to load playlist: $error',
                style: const TextStyle(color: AuroraColors.errorCoral),
              ),
            ),
          ),
          data: (PlaylistDetail? detail) {
            if (detail == null) {
              return SafeArea(
                child: Column(
                  children: <Widget>[
                    AppBar(title: const Text('Playlist')),
                    const Expanded(
                      child: Center(
                        child: Text(
                          'Playlist not found.',
                          style: TextStyle(color: AuroraColors.mutedSlate),
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }

            final List<Track> allTracks = _tracksInStableMostPlayedOrder(
              detail,
            );
            _syncSearchIndex(allTracks);

            final PlaybackController playback = ref.read(
              playbackControllerProvider.notifier,
            );
            final PlaylistRepository repo = ref.read(
              playlistRepositoryProvider,
            );
            final int? playingTrackId = ref.watch(
              playbackControllerProvider.select((s) => s.currentTrack?.trackId),
            );
            final bool isPlaybackPlaying = ref.watch(
              playbackControllerProvider.select((s) => s.isPlaying),
            );
            final String? activeQueueContextId = ref.watch(
              playbackControllerProvider.select((s) => s.activeQueueContextId),
            );
            final String? currentTrackRemoteId = ref.watch(
              playbackControllerProvider.select(
                (s) => s.currentTrack?.remoteFileId,
              ),
            );
            final bool isThisPlaylistActive =
                activeQueueContextId == 'playlist:${widget.playlistId}' &&
                playingTrackId != null;

            final String? savedId = detail.playlist.lastPlayedTrackId;
            final int savedPosMs = detail.playlist.lastPlayedPositionMs ?? 0;
            final int resumeIndex = (savedId == null || savedId.isEmpty)
                ? -1
                : allTracks.indexWhere(
                    (Track t) =>
                        t.remoteFileId == savedId || t.id.toString() == savedId,
                  );
            final bool isPausedCurrentQueue =
                isThisPlaylistActive && !isPlaybackPlaying;
            final bool hasMeaningfulSavedResume =
                resumeIndex >= 0 && (resumeIndex > 0 || savedPosMs >= 3000);
            final String primaryButtonLabel =
                (isThisPlaylistActive && isPlaybackPlaying)
                ? 'Pause'
                : ((isPausedCurrentQueue || hasMeaningfulSavedResume)
                      ? 'Resume'
                      : 'Play');
            final double bottomSafePadding = MediaQuery.paddingOf(context)
                .bottom;
            final double bottomInset = MediaQuery.viewInsetsOf(context).bottom;
            final double listBottomPadding =
                bottomSafePadding +
                bottomInset +
                (playingTrackId != null ? 92 : 24) +
                (_selectionMode ? 78 : 0);

            final List<Track> selectedTracks = allTracks
                .where((Track t) => _selectedTrackIds.contains(t.id))
                .toList(growable: false);
            final bool allSelected =
                allTracks.isNotEmpty &&
                selectedTracks.length == allTracks.length;
            final List<String> coverUrls = allTracks
                .map((Track t) => t.artworkUrl?.trim() ?? '')
                .where((String u) => u.isNotEmpty)
                .take(4)
                .toList(growable: false);
            final String? primaryCoverUrl = coverUrls.isNotEmpty
                ? coverUrls.first
                : null;
            final Color dominantAccent =
                ref.watch(artworkAccentColorProvider(primaryCoverUrl)).value ??
                Theme.of(context).colorScheme.primary;
            final int totalMs = allTracks.fold<int>(
              0,
              (int sum, Track t) => sum + (t.durationMs ?? 0),
            );
            final String durationSummary = totalMs > 0
                ? formatTrackDuration(Duration(milliseconds: totalMs))
                : '0:00';
            final Color canvasColor = Theme.of(context).scaffoldBackgroundColor;

            return ValueListenableBuilder<bool>(
              valueListenable: _searchOpenNotifier,
              builder: (BuildContext context, bool isSearchOpen, _) {
                return Stack(
                  children: <Widget>[
                    CustomScrollView(
                      controller: _scrollController,
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                      slivers: <Widget>[
                        if (_selectionMode)
                          SliverAppBar(
                            pinned: true,
                            leading: IconButton(
                              tooltip: 'Exit selection',
                              icon: const Icon(FluteIcons.close),
                              onPressed: _exitSelectionMode,
                            ),
                            title: Text('${selectedTracks.length} selected'),
                            actions: <Widget>[
                              TextButton(
                                onPressed: allTracks.isEmpty
                                    ? null
                                    : () {
                                        setState(() {
                                          if (allSelected) {
                                            _selectedTrackIds.clear();
                                          } else {
                                            _selectedTrackIds.addAll(
                                              allTracks.map((Track t) => t.id),
                                            );
                                          }
                                        });
                                      },
                                child: Text(
                                  allSelected ? 'Clear' : 'Select All',
                                ),
                              ),
                            ],
                          )
                        else
                          ValueListenableBuilder<double>(
                            valueListenable: _headerCollapse,
                            builder: (BuildContext context, double t, _) {
                              final double barOpacity = isSearchOpen ? 1.0 : t;
                              final Color barBg =
                                  Color.lerp(
                                    Colors.transparent,
                                    canvasColor,
                                    barOpacity,
                                  ) ??
                                  canvasColor;
                              return SliverAppBar(
                                pinned: true,
                                expandedHeight: isSearchOpen ? 0 : 334,
                                elevation: 0,
                                scrolledUnderElevation: 0,
                                backgroundColor: barBg,
                                leadingWidth: 62,
                                leading: Center(
                                  child: AuroraIconCapsule(
                                    tooltip: 'Back',
                                    icon: FluteIcons.back,
                                    onPressed: () =>
                                        Navigator.of(context).pop(),
                                  ),
                                ),
                                title: Opacity(
                                  opacity: barOpacity,
                                  child: Text(
                                    detail.playlist.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: AuroraColors.studioWhite,
                                      fontWeight: FontWeight.w700,
                                      fontSize: 17,
                                    ),
                                  ),
                                ),
                                actions: <Widget>[
                                  if (!isSearchOpen && allTracks.isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.only(right: 6),
                                      child: Center(
                                        child: IgnorePointer(
                                          ignoring: barOpacity < 0.25,
                                          child: Opacity(
                                            opacity: barOpacity,
                                            child: RepaintBoundary(
                                              child: AuroraSpringPressable(
                                                pressedScale: 0.92,
                                                child: Listener(
                                                  behavior: HitTestBehavior
                                                      .translucent,
                                                  onPointerDown: (_) =>
                                                      HapticFeedback.selectionClick(),
                                                  child: Material(
                                                    color: AuroraColors
                                                        .studioWhite,
                                                    shape: const CircleBorder(),
                                                    child: InkWell(
                                                      customBorder:
                                                          const CircleBorder(),
                                                      onTap: () {
                                                        if (isThisPlaylistActive &&
                                                            isPlaybackPlaying) {
                                                          playback.pause();
                                                          return;
                                                        }
                                                        if (isPausedCurrentQueue &&
                                                            (savedId == null ||
                                                                currentTrackRemoteId ==
                                                                    savedId ||
                                                                resumeIndex <
                                                                    0)) {
                                                          playback.play();
                                                          return;
                                                        }
                                                        ref
                                                            .read(
                                                              playbackContextProvider
                                                                  .notifier,
                                                            )
                                                            .setPlaylistContext(
                                                              playlistId: widget
                                                                  .playlistId,
                                                              label: detail
                                                                  .playlist
                                                                  .name,
                                                            );
                                                        final int startIdx =
                                                            hasMeaningfulSavedResume
                                                            ? resumeIndex
                                                            : 0;
                                                        final Duration
                                                        initialPos =
                                                            (hasMeaningfulSavedResume &&
                                                                savedPosMs > 0)
                                                            ? Duration(
                                                                milliseconds:
                                                                    savedPosMs,
                                                              )
                                                            : Duration.zero;
                                                        playback.playDriftTracks(
                                                          allTracks,
                                                          startIndex: startIdx,
                                                          initialPosition:
                                                              initialPos,
                                                          queueContextId:
                                                              'playlist:${widget.playlistId}',
                                                          isUserSelectedTrack:
                                                              true,
                                                        );
                                                      },
                                                      child: SizedBox(
                                                        width: 36,
                                                        height: 36,
                                                        child: Center(
                                                          child: MorphingPlayPauseIcon(
                                                            isPlaying:
                                                                isThisPlaylistActive &&
                                                                isPlaybackPlaying,
                                                            color: AuroraColors
                                                                .studioCanvas,
                                                            size: 20,
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  if (_isReordering)
                                    Padding(
                                      padding: const EdgeInsets.only(right: 8),
                                      child: Center(
                                        child: AuroraGlassButton(
                                          compact: true,
                                          expand: false,
                                          isActive: true,
                                          label: 'Done',
                                          icon: FluteIcons.done,
                                          onPressed: () async {
                                            setState(
                                              () => _isReordering = false,
                                            );
                                            await repo
                                                .setPlaylistSortMostPlayed(
                                                  playlistId: widget.playlistId,
                                                  enabled: false,
                                                );
                                            await triggerPlaylistBackupBestEffort(
                                              ref,
                                              widget.account.cloudType,
                                            );
                                          },
                                        ),
                                      ),
                                    ),
                                  Center(
                                    child: AuroraIconCapsule(
                                      tooltip: 'Search Playlist',
                                      icon: FluteIcons.search,
                                      isActive: isSearchOpen,
                                      onPressed: () =>
                                          _setSearchOpen(!isSearchOpen),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Padding(
                                    padding: const EdgeInsets.only(right: 14),
                                    child: Center(
                                      child: AuroraIconCapsule(
                                        tooltip: 'Playlist Settings',
                                        icon: FluteIcons.more,
                                        onPressed: () =>
                                            _openPlaylistSettingsSheet(
                                              context,
                                              detail,
                                              repo,
                                            ),
                                      ),
                                    ),
                                  ),
                                ],
                                flexibleSpace: FlexibleSpaceBar(
                                  collapseMode: CollapseMode.parallax,
                                  background: Stack(
                                    fit: StackFit.expand,
                                    children: <Widget>[
                                      if (primaryCoverUrl != null)
                                        Opacity(
                                          opacity: 0.42,
                                          child: ShaderMask(
                                            shaderCallback: (Rect bounds) =>
                                                const LinearGradient(
                                                  begin: Alignment.topCenter,
                                                  end: Alignment.bottomCenter,
                                                  colors: <Color>[
                                                    Colors.white,
                                                    Colors.transparent,
                                                  ],
                                                  stops: <double>[0.25, 1.0],
                                                ).createShader(bounds),
                                            blendMode: BlendMode.dstIn,
                                            child: RepaintBoundary(
                                              child: ImageFiltered(
                                                imageFilter: ImageFilter.blur(
                                                  sigmaX: 14,
                                                  sigmaY: 14,
                                                ),
                                                child: OnlineTrackArtwork(
                                                  artworkUrl: primaryCoverUrl,
                                                  size: 380,
                                                  borderRadius: 0,
                                                  cacheSize: 48,
                                                  fallbackChild:
                                                      const SizedBox.shrink(),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      DecoratedBox(
                                        decoration: BoxDecoration(
                                          gradient: LinearGradient(
                                            begin: Alignment.topCenter,
                                            end: Alignment.bottomCenter,
                                            colors: <Color>[
                                              dominantAccent.withValues(
                                                alpha: 0.34,
                                              ),
                                              dominantAccent.withValues(
                                                alpha: 0.14,
                                              ),
                                              canvasColor,
                                            ],
                                            stops: const <double>[
                                              0.0,
                                              0.56,
                                              1.0,
                                            ],
                                          ),
                                        ),
                                      ),
                                      Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                          20,
                                          kToolbarHeight + 10,
                                          20,
                                          10,
                                        ),
                                        child: SingleChildScrollView(
                                          physics:
                                              const NeverScrollableScrollPhysics(),
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: <Widget>[
                                              GestureDetector(
                                                onTap: () =>
                                                    _pickCustomCover(repo),
                                                child: _PlaylistHeaderArtwork(
                                                  coverUrls: coverUrls,
                                                  customCoverPath: detail
                                                      .playlist
                                                      .customCoverPath,
                                                ),
                                              ),
                                              const SizedBox(height: 12),
                                              Text(
                                                detail.playlist.name,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                textAlign: TextAlign.center,
                                                style: const TextStyle(
                                                  color:
                                                      AuroraColors.studioWhite,
                                                  fontWeight: FontWeight.w700,
                                                  fontSize: 22,
                                                  letterSpacing: -0.4,
                                                ),
                                              ),
                                              const SizedBox(height: 2),
                                              Text(
                                                '${allTracks.length} ${allTracks.length == 1 ? 'song' : 'songs'} • $durationSummary',
                                                style: const TextStyle(
                                                  color: AuroraColors.coolGrey,
                                                  fontSize: 12,
                                                  fontFeatures:
                                                      tabularNumericFeatures,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),

                        // Two Symmetrical Sculpted Action Pills (Play / Resume + Shuffle) + Isolated Search Bar
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                            child: Column(
                              children: <Widget>[
                                if (!isSearchOpen) ...<Widget>[
                                  Row(
                                    children: <Widget>[
                                      Expanded(
                                        child: AuroraAccentButton(
                                          accentColor: dominantAccent,
                                          label: primaryButtonLabel,
                                          icon:
                                              isThisPlaylistActive &&
                                                  isPlaybackPlaying
                                              ? FluteIcons.pause
                                              : FluteIcons.play,
                                          onPressed: allTracks.isEmpty
                                              ? null
                                              : () {
                                                  if (isThisPlaylistActive &&
                                                      isPlaybackPlaying) {
                                                    playback.pause();
                                                    return;
                                                  }
                                                  if (isPausedCurrentQueue &&
                                                      (savedId == null ||
                                                          currentTrackRemoteId ==
                                                              savedId ||
                                                          resumeIndex < 0)) {
                                                    playback.play();
                                                    return;
                                                  }
                                                  ref
                                                      .read(
                                                        playbackContextProvider
                                                            .notifier,
                                                      )
                                                      .setPlaylistContext(
                                                        playlistId:
                                                            widget.playlistId,
                                                        label: detail
                                                            .playlist
                                                            .name,
                                                      );
                                                  final int startIdx =
                                                      hasMeaningfulSavedResume
                                                      ? resumeIndex
                                                      : 0;
                                                  final Duration initialPos =
                                                      (hasMeaningfulSavedResume &&
                                                          savedPosMs > 0)
                                                      ? Duration(
                                                          milliseconds:
                                                              savedPosMs,
                                                        )
                                                      : Duration.zero;
                                                  playback.playDriftTracks(
                                                    allTracks,
                                                    startIndex: startIdx,
                                                    initialPosition: initialPos,
                                                    queueContextId:
                                                        'playlist:${widget.playlistId}',
                                                    isUserSelectedTrack: true,
                                                  );
                                                },
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Consumer(
                                          builder: (_, WidgetRef sRef, _) {
                                            final bool shuffleOn = sRef.watch(
                                              playbackControllerProvider.select(
                                                (s) => s.shuffleEnabled,
                                              ),
                                            );
                                            return AuroraGlassButton(
                                              label: shuffleOn
                                                  ? 'Shuffled'
                                                  : 'Shuffle',
                                              icon: FluteIcons.shuffle,
                                              accentColor: dominantAccent,
                                              isActive: shuffleOn,
                                              onPressed: allTracks.isEmpty
                                                  ? null
                                                  : () => playback
                                                        .toggleShuffle(),
                                            );
                                          },
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                                AnimatedSwitcher(
                                  duration: const Duration(milliseconds: 180),
                                  switchInCurve: Curves.easeOutCubic,
                                  switchOutCurve: Curves.easeOutCubic,
                                  child: isSearchOpen
                                      ? Padding(
                                          key: const ValueKey<String>(
                                            'playlist_search_open',
                                          ),
                                          padding: const EdgeInsets.only(
                                            top: 4,
                                          ),
                                          child: Row(
                                            children: <Widget>[
                                              Expanded(
                                                child: Container(
                                                  height: 44,
                                                  decoration: BoxDecoration(
                                                    color:
                                                        canvasColor ==
                                                            AuroraColors
                                                                .pitchBlack
                                                        ? const Color(
                                                            0xFF141418,
                                                          )
                                                        : const Color(
                                                            0xFF1A1A1F,
                                                          ),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                          12,
                                                        ),
                                                    border: Border.all(
                                                      color: Colors.white
                                                          .withValues(
                                                            alpha: 0.12,
                                                          ),
                                                      width: 0.75,
                                                    ),
                                                  ),
                                                  child: ValueListenableBuilder<TextEditingValue>(
                                                    valueListenable:
                                                        _filterController,
                                                    builder: (BuildContext context, TextEditingValue value, _) {
                                                      return TextField(
                                                        controller:
                                                            _filterController,
                                                        focusNode:
                                                            _searchFocusNode,
                                                        onChanged:
                                                            _onSearchChanged,
                                                        style: const TextStyle(
                                                          color: AuroraColors
                                                              .studioWhite,
                                                          fontSize: 14,
                                                        ),
                                                        decoration: InputDecoration(
                                                          hintText: 'Search in this playlist',
                                                          hintStyle:
                                                              const TextStyle(
                                                                color:
                                                                    AuroraColors
                                                                        .coolGrey,
                                                                fontSize: 14,
                                                              ),
                                                          filled: false,
                                                          isDense: true,
                                                          border:
                                                              InputBorder.none,
                                                          enabledBorder:
                                                              InputBorder.none,
                                                          focusedBorder:
                                                              InputBorder.none,
                                                          prefixIcon: const Icon(
                                                            FluteIcons.search,
                                                            size: 18,
                                                            color: AuroraColors
                                                                .coolGrey,
                                                          ),
                                                          suffixIcon:
                                                              value.text.isEmpty
                                                              ? null
                                                              : IconButton(
                                                                  tooltip: 'Clear playlist search',
                                                                  icon: const Icon(
                                                                    FluteIcons
                                                                        .close,
                                                                    size: 18,
                                                                    color: AuroraColors
                                                                        .coolGrey,
                                                                  ),
                                                                  onPressed:
                                                                      _clearPlaylistSearchQuery,
                                                                ),
                                                          contentPadding:
                                                              const EdgeInsets.symmetric(
                                                                horizontal: 12,
                                                                vertical: 11,
                                                              ),
                                                        ),
                                                      );
                                                    },
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 6),
                                              TextButton(
                                                onPressed: () =>
                                                    _setSearchOpen(false),
                                                child: const Text(
                                                  'Cancel',
                                                  style: TextStyle(
                                                    color: AuroraColors
                                                        .studioWhite,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        )
                                      : const SizedBox.shrink(
                                          key: ValueKey<String>(
                                            'playlist_search_closed',
                                          ),
                                        ),
                                ),
                              ],
                            ),
                          ),
                        ),

                        ValueListenableBuilder<String>(
                          valueListenable: _debouncedQueryNotifier,
                          builder: (BuildContext context, String debouncedQuery, _) {
                            final bool isFiltered = debouncedQuery
                                .trim()
                                .isNotEmpty;
                            final List<Track> visibleTracks = _applyFilter(
                              allTracks,
                              debouncedQuery,
                            );

                            return SliverMainAxisGroup(
                              slivers: <Widget>[
                                if (isSearchOpen && isFiltered)
                                  SliverToBoxAdapter(
                                    child: Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        18,
                                        0,
                                        18,
                                        8,
                                      ),
                                      child: Text(
                                        '${visibleTracks.length} of ${allTracks.length} songs',
                                        style: const TextStyle(
                                          color: AuroraColors.coolGrey,
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          fontFeatures: tabularNumericFeatures,
                                        ),
                                      ),
                                    ),
                                  ),
                                if (allTracks.isEmpty)
                                  SliverPadding(
                                    padding: const EdgeInsets.all(24),
                                    sliver: SliverToBoxAdapter(
                                      child: AuroraGlassCard(
                                        padding: const EdgeInsets.all(24),
                                        child: Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: <Widget>[
                                            const Text(
                                              'This playlist is empty',
                                              style: TextStyle(
                                                color: AuroraColors.crispLight,
                                                fontWeight: FontWeight.w700,
                                                fontSize: 16,
                                              ),
                                            ),
                                            const SizedBox(height: 8),
                                            const Text(
                                              'Add songs from Online Search or your saved tracks.',
                                              style: TextStyle(
                                                color: AuroraColors.mutedSlate,
                                              ),
                                              textAlign: TextAlign.center,
                                            ),
                                            const SizedBox(height: 16),
                                            AuroraAccentButton(
                                              label: 'Add Songs',
                                              icon: FluteIcons.add,
                                              expand: false,
                                              onPressed: () =>
                                                  _openAddSongsSheet(
                                                    context,
                                                    ref,
                                                    existingTracks: allTracks,
                                                  ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  )
                                else if (visibleTracks.isEmpty)
                                  SliverPadding(
                                    padding: EdgeInsets.fromLTRB(
                                      24,
                                      16,
                                      24,
                                      listBottomPadding,
                                    ),
                                    sliver: SliverToBoxAdapter(
                                      child: AuroraGlassCard(
                                        padding: const EdgeInsets.all(22),
                                        child: Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: <Widget>[
                                            Container(
                                              width: 44,
                                              height: 44,
                                              decoration: BoxDecoration(
                                                shape: BoxShape.circle,
                                                color: Colors.white.withValues(
                                                  alpha: 0.08,
                                                ),
                                              ),
                                              child: const Icon(
                                                FluteIcons.search,
                                                size: 20,
                                                color: AuroraColors.coolGrey,
                                              ),
                                            ),
                                            const SizedBox(height: 12),
                                            const Text(
                                              'No matching songs',
                                              style: TextStyle(
                                                color: AuroraColors.studioWhite,
                                                fontWeight: FontWeight.w600,
                                                fontSize: 15,
                                              ),
                                              textAlign: TextAlign.center,
                                            ),
                                            const SizedBox(height: 14),
                                            AuroraGlassButton(
                                              compact: true,
                                              expand: false,
                                              label: 'Clear search',
                                              onPressed:
                                                  _clearPlaylistSearchQuery,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  )
                                else if (_isReordering && !isFiltered)
                                  SliverPadding(
                                    padding: EdgeInsets.fromLTRB(
                                      16,
                                      4,
                                      16,
                                      listBottomPadding,
                                    ),
                                    sliver: SliverReorderableList(
                                      itemCount: visibleTracks.length,
                                      onReorderItem: (int oldIndex, int newIndex) async {
                                        await repo.reorderPlaylistTracks(
                                          playlistId: widget.playlistId,
                                          oldIndex: oldIndex,
                                          newIndex: newIndex,
                                        );
                                        await triggerPlaylistBackupBestEffort(
                                          ref,
                                          widget.account.cloudType,
                                        );
                                      },
                                      itemBuilder:
                                          (BuildContext context, int index) {
                                            return _buildTrackRow(
                                              context: context,
                                              track: visibleTracks[index],
                                              index: index,
                                              playbackList: allTracks,
                                              playingTrackId: playingTrackId,
                                              isPlaybackPlaying:
                                                  isPlaybackPlaying,
                                              playlistName:
                                                  detail.playlist.name,
                                              resumeTrackRemoteId: detail
                                                  .playlist
                                                  .lastPlayedTrackId,
                                              playback: playback,
                                              repo: repo,
                                              allowReorder: true,
                                            );
                                          },
                                    ),
                                  )
                                else
                                  SliverPadding(
                                    padding: EdgeInsets.fromLTRB(
                                      16,
                                      4,
                                      24,
                                      listBottomPadding,
                                    ),
                                    sliver: SliverFixedExtentList(
                                      itemExtent: 84,
                                      delegate: SliverChildBuilderDelegate((
                                        BuildContext context,
                                        int index,
                                      ) {
                                        return _buildTrackRow(
                                          context: context,
                                          track: visibleTracks[index],
                                          index: index,
                                          playbackList: allTracks,
                                          playingTrackId: playingTrackId,
                                          isPlaybackPlaying: isPlaybackPlaying,
                                          playlistName: detail.playlist.name,
                                          resumeTrackRemoteId:
                                              detail.playlist.lastPlayedTrackId,
                                          playback: playback,
                                          repo: repo,
                                          allowReorder: false,
                                        );
                                      }, childCount: visibleTracks.length),
                                    ),
                                  ),
                                if (!_isReordering &&
                                    !isFiltered &&
                                    allTracks.isNotEmpty)
                                  SliverToBoxAdapter(
                                    child: Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        16,
                                        4,
                                        16,
                                        24,
                                      ),
                                      child: AuroraGlassCard(
                                        padding: const EdgeInsets.fromLTRB(
                                          12,
                                          12,
                                          12,
                                          8,
                                        ),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: <Widget>[
                                            Row(
                                              children: <Widget>[
                                                const Expanded(
                                                  child: Text(
                                                    'Recommended for this playlist',
                                                    style: TextStyle(
                                                      fontWeight:
                                                          FontWeight.w700,
                                                    ),
                                                  ),
                                                ),
                                                IconButton(
                                                  tooltip:
                                                      'Refresh recommendations',
                                                  onPressed:
                                                      _loadingRecommendations
                                                      ? null
                                                      : () {
                                                          setState(
                                                            () =>
                                                                _recommendations
                                                                    .clear(),
                                                          );
                                                          unawaited(
                                                            _refreshRecommendations(
                                                              allTracks,
                                                            ),
                                                          );
                                                        },
                                                  icon: const Icon(
                                                    FluteIcons.refresh,
                                                    size: 19,
                                                  ),
                                                ),
                                              ],
                                            ),
                                            if (_recommendations.isEmpty)
                                              Padding(
                                                padding: const EdgeInsets.all(
                                                  8,
                                                ),
                                                child: Text(
                                                  _loadingRecommendations
                                                      ? 'Finding a few good matches…'
                                                      : 'Tap refresh to find fresh matches from these artists.',
                                                  style: const TextStyle(
                                                    color:
                                                        AuroraColors.mutedSlate,
                                                    fontSize: 12,
                                                  ),
                                                ),
                                              ),
                                            for (final item in _recommendations)
                                              ListTile(
                                                contentPadding: EdgeInsets.zero,
                                                leading: ClipRRect(
                                                  borderRadius:
                                                      BorderRadius.circular(10),
                                                  child: SizedBox(
                                                    width: 48,
                                                    height: 48,
                                                    child:
                                                        item.artworkUrl == null
                                                        ? const Icon(
                                                            FluteIcons
                                                                .musicNote,
                                                          )
                                                        : OnlineTrackArtwork(
                                                            artworkUrl: item
                                                                .artworkUrl!,
                                                            size: 48,
                                                          ),
                                                  ),
                                                ),
                                                title: Text(
                                                  item.title,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                ),
                                                subtitle: Text(
                                                  item.artist ?? '',
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                ),
                                                trailing: IconButton(
                                                  tooltip: 'Add to playlist',
                                                  onPressed: () => unawaited(
                                                    _addRecommendation(item),
                                                  ),
                                                  icon: const Icon(
                                                    FluteIcons.addCircle,
                                                  ),
                                                ),
                                                onTap: () async {
                                                  final Track saved = await ref
                                                      .read(
                                                        libraryRepositoryProvider,
                                                      )
                                                      .addOnlineTrack(
                                                        cloudAccountId:
                                                            widget.account.id,
                                                        cloudType: widget
                                                            .account
                                                            .cloudType,
                                                        track: item,
                                                        inLibrary: false,
                                                      );
                                                  await playback
                                                      .playDriftTracks(<Track>[
                                                        saved,
                                                      ]);
                                                },
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            );
                          },
                        ),
                      ],
                    ),
                    if (!isSearchOpen &&
                        detail.playlist.sortMode == PlaylistSortModes.title &&
                        allTracks.length >= 12)
                      AzSideScrubber(
                        titles: allTracks
                            .map((Track t) => t.title)
                            .toList(growable: false),
                        onJumpToIndex: (int targetIndex) {
                          if (_scrollController.hasClients) {
                            final double offset = (targetIndex * 66.0 + 250.0)
                                .clamp(
                                  0.0,
                                  _scrollController.position.maxScrollExtent,
                                );
                            _scrollController.jumpTo(offset);
                          }
                        },
                      ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: bottomSafePadding + 10,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          if (_selectionMode)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
                              child: AuroraGlassCard(
                                useBackdropBlur: false,
                                highlighted: true,
                                borderRadius: 18,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 10,
                                ),
                                child: SizedBox(
                                  width: double.infinity,
                                  child: Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    alignment: WrapAlignment.center,
                                    children: <Widget>[
                                      AuroraAccentButton(
                                        label: 'Play Selected',
                                        icon: FluteIcons.play,
                                        expand: false,
                                        onPressed: selectedTracks.isEmpty
                                            ? null
                                            : () async {
                                                await playback.playDriftTracks(
                                                  selectedTracks,
                                                );
                                                if (mounted) {
                                                  _exitSelectionMode();
                                                }
                                              },
                                      ),
                                      AuroraGlassButton(
                                        label: 'Remove Selected',
                                        icon: FluteIcons.delete,
                                        accentColor: AuroraColors.errorCoral,
                                        isActive: selectedTracks.isNotEmpty,
                                        expand: false,
                                        onPressed: selectedTracks.isEmpty
                                            ? null
                                            : () async {
                                                await repo
                                                    .removeTracksFromPlaylist(
                                                      playlistId:
                                                          widget.playlistId,
                                                      trackIds: selectedTracks
                                                          .map(
                                                            (Track t) => t.id,
                                                          )
                                                          .toList(
                                                            growable: false,
                                                          ),
                                                    );
                                                await triggerPlaylistBackupBestEffort(
                                                  ref,
                                                  widget.account.cloudType,
                                                );
                                                if (mounted) {
                                                  _exitSelectionMode();
                                                }
                                              },
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          const MiniPlayerBar(),
                        ],
                      ),
                    ),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }

  Widget _buildTrackRow({
    required BuildContext context,
    required Track track,
    required int index,
    required List<Track> playbackList,
    required int? playingTrackId,
    required bool isPlaybackPlaying,
    required String playlistName,
    required String? resumeTrackRemoteId,
    required PlaybackController playback,
    required PlaylistRepository repo,
    required bool allowReorder,
  }) {
    final bool isOnline = track.sourceType == TrackSourceTypes.online;
    final bool isSelected = _selectedTrackIds.contains(track.id);
    final bool isCurrentTrack = playingTrackId == track.id;
    final bool isResumeTarget =
        resumeTrackRemoteId != null &&
        (resumeTrackRemoteId == track.remoteFileId ||
            resumeTrackRemoteId == track.id.toString());
    final String durationText = formatTrackDuration(
      track.durationMs == null
          ? null
          : Duration(milliseconds: track.durationMs!),
    );
    final String? artist = track.artist?.trim();
    final String subtitleText = artist != null && artist.isNotEmpty
        ? '$artist • $durationText'
        : durationText;

    return RepaintBoundary(
      key: ValueKey<int>(track.id),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Dismissible(
          key: ValueKey<String>('pl-dismiss-${track.id}'),
          direction: (_selectionMode || _isReordering)
              ? DismissDirection.none
              : DismissDirection.horizontal,
          confirmDismiss: (DismissDirection direction) async {
            if (direction == DismissDirection.startToEnd) {
              HapticFeedback.selectionClick();
              await playback.playNext(PlayableTrack.fromTrack(track));
              if (mounted) {
                showTopFloatingPill(
                  this.context,
                  message: 'Playing "${track.title}" next',
                  icon: FluteIcons.playlist,
                  duration: const Duration(seconds: 4),
                  actionLabel: 'Undo',
                  onAction: () {
                    final List<PlayableTrack> q = ref
                        .read(playbackControllerProvider)
                        .queue;
                    final int nextIdx =
                        ref.read(playbackControllerProvider).currentIndex + 1;
                    if (nextIdx >= 0 &&
                        nextIdx < q.length &&
                        q[nextIdx].remoteFileId == track.remoteFileId) {
                      playback.removeFromQueue(nextIdx);
                    }
                  },
                );
              }
            } else if (direction == DismissDirection.endToStart) {
              HapticFeedback.lightImpact();
              await repo.removeTrackFromPlaylist(
                playlistId: widget.playlistId,
                trackId: track.id,
              );
              await triggerPlaylistBackupBestEffort(
                ref,
                widget.account.cloudType,
              );
              if (mounted) {
                showTopFloatingPill(
                  this.context,
                  message: 'Removed "${track.title}" from playlist',
                  icon: FluteIcons.remove,
                  duration: const Duration(seconds: 4),
                  actionLabel: 'Undo',
                  onAction: () async {
                    await repo.addTrackToPlaylist(
                      playlistId: widget.playlistId,
                      trackId: track.id,
                    );
                    await triggerPlaylistBackupBestEffort(
                      ref,
                      widget.account.cloudType,
                    );
                  },
                );
              }
            }
            return false;
          },
          background: const _PlaylistSwipeBackground(
            alignment: Alignment.centerLeft,
            color: AuroraColors.electricMintCyan,
            icon: FluteIcons.playlist,
            label: 'Play Next',
          ),
          secondaryBackground: const _PlaylistSwipeBackground(
            alignment: Alignment.centerRight,
            color: AuroraColors.errorCoral,
            icon: FluteIcons.remove,
            label: 'Remove',
          ),
          child: AuroraSpringPressable(
            child: GestureDetector(
              onLongPressStart: _selectionMode || _isReordering
                  ? null
                  : (_) {
                      HapticFeedback.selectionClick();
                      ref
                          .read(audioPreviewServiceProvider)
                          .startPreviewDrift(track);
                    },
              onLongPressEnd: _selectionMode || _isReordering
                  ? null
                  : (_) {
                      ref.read(audioPreviewServiceProvider).stopPreview();
                    },
              onLongPressCancel: _selectionMode || _isReordering
                  ? null
                  : () {
                      ref.read(audioPreviewServiceProvider).stopPreview();
                    },
              child: Material(
                color:
                    ((_selectionMode && isSelected) ||
                        (!_selectionMode && isCurrentTrack))
                    ? Theme.of(context).colorScheme.primary
                          .withValues(alpha: 0.10)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(14),
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: _selectionMode
                      ? () => _toggleSelected(track.id)
                      : () {
                          HapticFeedback.selectionClick();
                          ref
                              .read(playbackContextProvider.notifier)
                              .setPlaylistContext(
                                playlistId: widget.playlistId,
                                label: playlistName,
                              );
                          final int fullIndex = playbackList.indexWhere(
                            (Track t) => t.id == track.id,
                          );
                          playback.playDriftTracks(
                            playbackList,
                            startIndex: fullIndex,
                            expectedTrackId: track.id,
                            queueContextId: 'playlist:${widget.playlistId}',
                            isUserSelectedTrack: true,
                          );
                        },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    child: Row(
                      children: <Widget>[
                        if (_selectionMode) ...<Widget>[
                          Checkbox(
                            value: isSelected,
                            activeColor: AuroraColors.studioWhite,
                            checkColor: Colors.black,
                            onChanged: (_) => _toggleSelected(track.id),
                          ),
                          const SizedBox(width: 4),
                        ],
                        OnlineTrackArtwork(
                          artworkUrl: track.artworkUrl,
                          size: 52,
                          borderRadius: 10,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Row(
                                children: <Widget>[
                                  if (isCurrentTrack &&
                                      !_selectionMode) ...<Widget>[
                                    AnimatedMiniEqualizer(
                                      isPlaying: isPlaybackPlaying,
                                      size: 13,
                                    ),
                                    const SizedBox(width: 6),
                                  ],
                                  Expanded(
                                    child: isCurrentTrack
                                        ? MarqueeText(
                                            track.title,
                                            style: const TextStyle(
                                              color: AuroraColors.statusEmerald,
                                              fontWeight: FontWeight.w700,
                                              fontSize: 14.5,
                                            ),
                                          )
                                        : Text(
                                            track.title,
                                            maxLines: 2,
                                            softWrap: true,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: AuroraColors.crispLight,
                                              fontWeight: FontWeight.w600,
                                              fontSize: 14.5,
                                            ),
                                          ),
                                  ),
                                  if (isResumeTarget && !isCurrentTrack)
                                    Container(
                                      margin: const EdgeInsets.only(left: 6),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: AuroraColors.studioWhite
                                            .withValues(alpha: 0.12),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: const Text(
                                        'Resume',
                                        style: TextStyle(
                                          color: AuroraColors.studioWhite,
                                          fontSize: 9.5,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                subtitleText,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: AuroraColors.mutedSlate,
                                  fontSize: 12,
                                  fontFeatures: tabularNumericFeatures,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (!_selectionMode) ...<Widget>[
                          PopupMenuButton<String>(
                            tooltip: 'Playlist song options',
                            icon: const Icon(
                              FluteIcons.more,
                              color: AuroraColors.mutedSlate,
                              size: 20,
                            ),
                            color: Theme.of(context).colorScheme.surface,
                            onSelected: (String action) async {
                              switch (action) {
                                case 'play_next':
                                  await playback.playNext(
                                    PlayableTrack.fromTrack(track),
                                  );
                                  if (mounted) {
                                    showTopFloatingPill(
                                      this.context,
                                      message: 'Playing "${track.title}" next',
                                      icon: FluteIcons.playlist,
                                    );
                                  }
                                  return;
                                case 'play_last':
                                  await playback.addToQueue(
                                    PlayableTrack.fromTrack(track),
                                  );
                                  if (mounted) {
                                    showTopFloatingPill(
                                      this.context,
                                      message:
                                          'Added "${track.title}" to Queue',
                                      icon: FluteIcons.playlistAdd,
                                    );
                                  }
                                  return;
                                case 'swap_stream':
                                  if (mounted) {
                                    await _openSwapStreamSheet(
                                      this.context,
                                      track,
                                    );
                                  }
                                  return;
                                case 'hide':
                                  await repo.hideTrackInPlaylist(
                                    playlistId: widget.playlistId,
                                    trackId: track.id,
                                  );
                                  await triggerPlaylistBackupBestEffort(
                                    ref,
                                    widget.account.cloudType,
                                  );
                                  if (mounted) {
                                    showTopFloatingPill(
                                      this.context,
                                      message:
                                          'Hidden "${track.title}" in playlist',
                                      icon: FluteIcons.eyeSlash,
                                    );
                                  }
                                  return;
                                case 'snooze':
                                  await ref
                                      .read(libraryRepositoryProvider)
                                      .snoozeTrack(track.id);
                                  if (mounted) {
                                    showTopFloatingPill(
                                      this.context,
                                      message:
                                          'Snoozed "${track.title}" for 30 days',
                                      icon: FluteIcons.snooze,
                                    );
                                  }
                                  return;
                                case 'share':
                                  final String shareLabel =
                                      (track.artist?.trim().isNotEmpty ?? false)
                                      ? '${track.title} — ${track.artist}'
                                      : track.title;
                                  await NativeDeviceFeatures.instance.shareText(
                                    text: 'Listen to $shareLabel on Flute',
                                    subject: track.title,
                                  );
                                  return;
                                case 'remove':
                                  await repo.removeTrackFromPlaylist(
                                    playlistId: widget.playlistId,
                                    trackId: track.id,
                                  );
                                  await triggerPlaylistBackupBestEffort(
                                    ref,
                                    widget.account.cloudType,
                                  );
                                  return;
                              }
                            },
                            itemBuilder: (_) => <PopupMenuEntry<String>>[
                              const PopupMenuItem<String>(
                                value: 'play_next',
                                child: Text('Play Next'),
                              ),
                              const PopupMenuItem<String>(
                                value: 'play_last',
                                child: Text('Play Last'),
                              ),
                              if (isOnline)
                                const PopupMenuItem<String>(
                                  value: 'swap_stream',
                                  child: Text('Find Alternate Source'),
                                ),
                              const PopupMenuItem<String>(
                                value: 'hide',
                                child: Text('Hide in Playlist'),
                              ),
                              const PopupMenuItem<String>(
                                value: 'snooze',
                                child: Text('Snooze for 30 Days'),
                              ),
                              const PopupMenuItem<String>(
                                value: 'share',
                                child: Text('Share Song'),
                              ),
                              const PopupMenuItem<String>(
                                value: 'remove',
                                child: Text('Remove from Playlist'),
                              ),
                            ],
                          ),
                          if (allowReorder)
                            ReorderableDragStartListener(
                              index: index,
                              child: const Padding(
                                padding: EdgeInsets.all(6),
                                child: Icon(
                                  FluteIcons.drag,
                                  color: AuroraColors.mutedSlate,
                                ),
                              ),
                            ),
                        ],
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

  Future<void> _openSwapStreamSheet(BuildContext context, Track track) async {
    final String currentProvider = OnlineSourceProviders.normalize(
      explicitProvider: track.sourceProvider,
      remoteFileId: track.remoteFileId,
      sourceUrl: track.sourceUrl,
    );
    final OnlineTrackResult seed = OnlineTrackResult(
      providerId: currentProvider,
      remoteId: track.remoteFileId.startsWith('online:')
          ? track.remoteFileId.split(':').skip(2).join(':')
          : track.remoteFileId,
      title: track.title,
      encryptedMediaUrl: track.sourceUrl ?? '',
      durationMs: track.durationMs,
      artist: track.artist,
      album: track.album,
      artworkUrl: track.artworkUrl,
    );

    final Future<List<OnlineTrackResult>> searchFuture = () async {
      final online = ref.read(onlineMusicProvider);
      final List<OnlineTrackResult> alternates = await online
          .findAlternateSources(seed);
      if (alternates.isNotEmpty) {
        return alternates;
      }
      final OnlineSearchPage broader = await online.searchSongs(
        track.title,
        limit: 15,
        sourceFilter: OnlineSearchSourceFilter.all,
      );
      return broader.items
          .where(
            (OnlineTrackResult r) =>
                !(r.providerId == seed.providerId &&
                    r.remoteId == seed.remoteId),
          )
          .toList(growable: false);
    }();

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.72,
          ),
          child: Material(
            color: Theme.of(sheetContext).colorScheme.surface,
            shape: const RoundedRectangleBorder(
              borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
              side: BorderSide(color: AuroraColors.glassBorder),
            ),
            clipBehavior: Clip.antiAlias,
            child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 16, 16, 10),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              const Text(
                                'Find Alternate Source',
                                style: TextStyle(
                                  color: AuroraColors.crispLight,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 16,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Swap stream for "${track.title}"',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: AuroraColors.mutedSlate,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Close',
                          icon: const Icon(FluteIcons.close),
                          onPressed: () => Navigator.of(sheetContext).pop(),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: FutureBuilder<List<OnlineTrackResult>>(
                      future: searchFuture,
                      builder:
                          (
                            BuildContext context,
                            AsyncSnapshot<List<OnlineTrackResult>> snapshot,
                          ) {
                            if (snapshot.connectionState ==
                                ConnectionState.waiting) {
                              return const Center(
                                child: CircularProgressIndicator(
                                  color: AuroraColors.studioWhite,
                                ),
                              );
                            }
                            if (snapshot.hasError) {
                              return Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(24),
                                  child: Text(
                                    'Could not search alternate sources: ${snapshot.error}',
                                    style: const TextStyle(
                                      color: AuroraColors.errorCoral,
                                    ),
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              );
                            }
                            final List<OnlineTrackResult> candidates =
                                snapshot.data ?? const <OnlineTrackResult>[];
                            if (candidates.isEmpty) {
                              return const Center(
                                child: Padding(
                                  padding: EdgeInsets.all(24),
                                  child: Text(
                                    'No alternate streams found for this song.',
                                    style: TextStyle(
                                      color: AuroraColors.mutedSlate,
                                    ),
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              );
                            }
                            return ListView.builder(
                              itemCount: candidates.length,
                              itemBuilder: (BuildContext context, int idx) {
                                final OnlineTrackResult candidate =
                                    candidates[idx];
                                final String durationLabel =
                                    formatTrackDuration(
                                      candidate.durationMs == null
                                          ? null
                                          : Duration(
                                              milliseconds:
                                                  candidate.durationMs!,
                                            ),
                                    );
                                final String subtitle =
                                    '${candidate.sourceLabel} • ${candidate.artist ?? 'Unknown'} • $durationLabel';
                                return ListTile(
                                  leading: OnlineTrackArtwork(
                                    artworkUrl: candidate.artworkUrl,
                                    size: 42,
                                    borderRadius: 10,
                                  ),
                                  title: Text(
                                    candidate.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: AuroraColors.crispLight,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  subtitle: Text(
                                    subtitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: AuroraColors.mutedSlate,
                                      fontSize: 12,
                                    ),
                                  ),
                                  trailing: const Icon(
                                    FluteIcons.arrows,
                                    color: AuroraColors.studioWhite,
                                  ),
                                  onTap: () async {
                                    await ref
                                        .read(libraryRepositoryProvider)
                                        .swapTrackStream(
                                          existingTrack: track,
                                          replacement: candidate,
                                        );
                                    await triggerPlaylistBackupBestEffort(
                                      ref,
                                      widget.account.cloudType,
                                    );
                                    if (sheetContext.mounted) {
                                      Navigator.of(sheetContext).pop();
                                    }
                                    if (mounted) {
                                      showTopFloatingPill(
                                        this.context,
                                        message:
                                            'Swapped stream to ${candidate.sourceLabel}',
                                        icon: FluteIcons.arrows,
                                      );
                                    }
                                  },
                                );
                              },
                            );
                          },
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _openAddSongsSheet(
    BuildContext context,
    WidgetRef ref, {
    required List<Track> existingTracks,
  }) async {
    final List<Track> libraryTracks = await ref
        .read(libraryRepositoryProvider)
        .getAllAccountTracks(widget.account.id);
    final Set<int> existingIds = existingTracks.map((Track t) => t.id).toSet();
    final PlaylistRepository repo = ref.read(playlistRepositoryProvider);

    if (!context.mounted) {
      return;
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return StatefulBuilder(
          builder: (BuildContext context, StateSetter setSheetState) {
            return ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(context).size.height * 0.72,
              ),
              child: Material(
                color: Theme.of(context).colorScheme.surface,
                shape: const RoundedRectangleBorder(
                  borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
                  side: BorderSide(color: AuroraColors.glassBorder),
                ),
                clipBehavior: Clip.antiAlias,
                child: SafeArea(
                  top: false,
                  child: Column(
                    children: <Widget>[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 16, 16, 10),
                        child: Row(
                          children: <Widget>[
                            const Expanded(
                              child: Text(
                                'Add Saved Songs',
                                style: TextStyle(
                                  color: AuroraColors.crispLight,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 16,
                                ),
                              ),
                            ),
                            TextButton(
                              onPressed: () => Navigator.of(sheetContext).pop(),
                              child: const Text('Done'),
                            ),
                          ],
                        ),
                      ),
                      const Divider(height: 1),
                      if (libraryTracks.isEmpty)
                        const Expanded(
                          child: Center(
                            child: Padding(
                              padding: EdgeInsets.all(24),
                              child: Text(
                                'No saved tracks yet. Search and play or favorite songs first.',
                                style: TextStyle(
                                  color: AuroraColors.mutedSlate,
                                ),
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ),
                        )
                      else
                        Expanded(
                          child: ListView.builder(
                            itemCount: libraryTracks.length,
                            itemBuilder: (BuildContext context, int index) {
                              final Track track = libraryTracks[index];
                              final bool added = existingIds.contains(track.id);
                              final bool isOnline =
                                  track.sourceType == TrackSourceTypes.online;
                              final String durationText = formatTrackDuration(
                                track.durationMs == null
                                    ? null
                                    : Duration(milliseconds: track.durationMs!),
                              );
                              final String? artist = isOnline
                                  ? track.artist?.trim()
                                  : null;
                              final String sub =
                                  artist != null && artist.isNotEmpty
                                  ? '$artist • $durationText'
                                  : durationText;

                              return ListTile(
                                leading: isOnline
                                    ? OnlineTrackArtwork(
                                        artworkUrl: track.artworkUrl,
                                        size: 40,
                                        borderRadius: 6,
                                      )
                                    : null,
                                title: Text(
                                  track.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: AuroraColors.crispLight,
                                  ),
                                ),
                                subtitle: Text(
                                  sub,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: AuroraColors.mutedSlate,
                                    fontSize: 12,
                                  ),
                                ),
                                trailing: IconButton(
                                  icon: Icon(
                                    added
                                        ? FluteIcons.checkCircle
                                        : FluteIcons.addCircle,
                                    color: added
                                        ? AuroraColors.statusEmerald
                                        : AuroraColors.crispLight,
                                  ),
                                  onPressed: () async {
                                    if (added) {
                                      await repo.removeTrackFromPlaylist(
                                        playlistId: widget.playlistId,
                                        trackId: track.id,
                                      );
                                      setSheetState(() {
                                        existingIds.remove(track.id);
                                      });
                                    } else {
                                      await repo.addTrackToPlaylist(
                                        playlistId: widget.playlistId,
                                        trackId: track.id,
                                      );
                                      setSheetState(() {
                                        existingIds.add(track.id);
                                      });
                                    }
                                    await triggerPlaylistBackupBestEffort(
                                      ref,
                                      widget.account.cloudType,
                                    );
                                  },
                                ),
                              );
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _PlaylistHeaderArtwork extends StatelessWidget {
  const _PlaylistHeaderArtwork({
    required this.coverUrls,
    this.customCoverPath,
    this.size = 208,
    this.borderRadius = 14,
    this.showShadow = true,
  });

  final List<String> coverUrls;
  final String? customCoverPath;
  final double size;
  final double borderRadius;
  final bool showShadow;

  @override
  Widget build(BuildContext context) {
    if (!showShadow) {
      return _buildArtworkBox(context);
    }
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.38),
            blurRadius: 14,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: _buildArtworkBox(context),
    );
  }

  Widget _buildArtworkBox(BuildContext context) {
    final int cachePx = (size * 2).round();
    final String? cleanCustom = customCoverPath?.trim();
    if (cleanCustom != null && cleanCustom.isNotEmpty) {
      final io.File file = io.File(cleanCustom);
      if (file.existsSync()) {
        return ClipRRect(
          borderRadius: BorderRadius.circular(borderRadius),
          child: SizedBox(
            width: size,
            height: size,
            child: Image.file(
              file,
              fit: BoxFit.cover,
              cacheWidth: cachePx,
              cacheHeight: cachePx,
              filterQuality: FilterQuality.low,
            ),
          ),
        );
      }
    }
    if (coverUrls.length >= 4) {
      final double tileSize = size / 2;
      final int tileCache = (tileSize * 1.5).round();
      return SizedBox(
        width: size,
        height: size,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(borderRadius),
          child: Column(
            children: <Widget>[
              Expanded(
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: OnlineTrackArtwork(
                        artworkUrl: coverUrls[0],
                        size: tileSize,
                        borderRadius: 0,
                        cacheSize: tileCache,
                      ),
                    ),
                    const SizedBox(width: 1),
                    Expanded(
                      child: OnlineTrackArtwork(
                        artworkUrl: coverUrls[1],
                        size: tileSize,
                        borderRadius: 0,
                        cacheSize: tileCache,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 1),
              Expanded(
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: OnlineTrackArtwork(
                        artworkUrl: coverUrls[2],
                        size: tileSize,
                        borderRadius: 0,
                        cacheSize: tileCache,
                      ),
                    ),
                    const SizedBox(width: 1),
                    Expanded(
                      child: OnlineTrackArtwork(
                        artworkUrl: coverUrls[3],
                        size: tileSize,
                        borderRadius: 0,
                        cacheSize: tileCache,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    return OnlineTrackArtwork(
      artworkUrl: coverUrls.isNotEmpty ? coverUrls.first : null,
      size: size,
      borderRadius: borderRadius,
      cacheSize: cachePx,
      fallbackChild: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(borderRadius),
          color: Theme.of(context).colorScheme.surface,
        ),
        child: Icon(
          FluteIcons.playlist,
          size: size * 0.32,
          color: AuroraColors.studioWhite,
        ),
      ),
    );
  }
}

class _PlaylistSettingsGroupLabel extends StatelessWidget {
  const _PlaylistSettingsGroupLabel(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
      child: Text(
        label,
        style: const TextStyle(
          color: Color(0xFF7D7D87),
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.1,
        ),
      ),
    );
  }
}

class _PlaylistSettingsCard extends StatelessWidget {
  const _PlaylistSettingsCard({
    required this.surfaceColor,
    required this.children,
  });

  final Color surfaceColor;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: AuroraColors.hairlineDivider,
          width: 0.75,
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: Column(mainAxisSize: MainAxisSize.min, children: children),
      ),
    );
  }
}

class _PlaylistSettingsBadge extends StatelessWidget {
  const _PlaylistSettingsBadge({required this.icon, this.isDestructive = false});

  final IconData icon;
  final bool isDestructive;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(9),
        color: isDestructive
            ? const Color(0xFFEF4444).withValues(alpha: 0.14)
            : const Color(0xFF25252C),
      ),
      child: Icon(
        icon,
        size: 18,
        color: isDestructive
            ? const Color(0xFFEF4444)
            : AuroraColors.studioWhite,
      ),
    );
  }
}

class _PlaylistSettingsRow extends StatelessWidget {
  const _PlaylistSettingsRow({
    required this.icon,
    required this.title,
    required this.onTap,
    this.subtitle,
    this.showChevron = false,
    this.isDestructive = false,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback onTap;
  final bool showChevron;
  final bool isDestructive;

  @override
  Widget build(BuildContext context) {
    final Color titleColor = isDestructive
        ? const Color(0xFFEF4444)
        : AuroraColors.studioWhite;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          child: Row(
            children: <Widget>[
              _PlaylistSettingsBadge(icon: icon, isDestructive: isDestructive),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: titleColor,
                        fontWeight: FontWeight.w600,
                        fontSize: 14.5,
                      ),
                    ),
                    if (subtitle != null &&
                        subtitle!.trim().isNotEmpty) ...<Widget>[
                      const SizedBox(height: 2),
                      Text(
                        subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFF9A9AA6),
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (showChevron) ...<Widget>[
                const SizedBox(width: 8),
                const Icon(
                  Icons.chevron_right_rounded,
                  size: 19,
                  color: Color(0xFF7D7D87),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _PlaylistSwipeBackground extends StatelessWidget {
  const _PlaylistSwipeBackground({
    required this.alignment,
    required this.color,
    required this.icon,
    required this.label,
  });

  final Alignment alignment;
  final Color color;
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      alignment: alignment,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, color: color, size: 18),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontWeight: FontWeight.w600,
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }
}
