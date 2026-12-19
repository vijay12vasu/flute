import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../audio/playable_track.dart';
import '../../../audio/playback_providers.dart';
import '../../../audio/playback_snapshot.dart';
import '../../../audio/queue_manager.dart';
import '../../../cloud_providers/cloud_models.dart';
import '../../../core/database/app_database.dart';
import '../../../core/database/playlist_repository.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/theme/aurora_colors.dart';
import '../../../core/widgets/online_track_artwork.dart';
import '../../../core/widgets/top_floating_pill.dart';

/// Holds the active playing context (playlist ID or `"smart:<type>"` + display
/// label) so Per-Playlist Smart Resume & Now Playing **"Playing From"** header
/// stay in sync.
class PlaybackContextInfo {
  const PlaybackContextInfo({
    this.playlistId,
    this.smartPlaylistKey,
    this.label,
  });

  final int? playlistId;
  final String? smartPlaylistKey;
  final String? label;
}

/// Lightweight resume coordinates stored for Smart Playlists (`smart:<type>`).
typedef SmartResumeEntry = ({String trackRemoteFileId, int positionMs});

class SmartPlaylistResumeNotifier
    extends Notifier<Map<String, SmartResumeEntry>> {
  @override
  Map<String, SmartResumeEntry> build() => const <String, SmartResumeEntry>{};

  void save(String smartContextId, String trackRemoteFileId, int positionMs) {
    final Map<String, SmartResumeEntry> next =
        Map<String, SmartResumeEntry>.from(state);
    next[smartContextId] = (
      trackRemoteFileId: trackRemoteFileId,
      positionMs: positionMs < 0 ? 0 : positionMs,
    );
    state = Map<String, SmartResumeEntry>.unmodifiable(next);
  }

  void clearKey(String smartContextId) {
    if (!state.containsKey(smartContextId)) {
      return;
    }
    final Map<String, SmartResumeEntry> next =
        Map<String, SmartResumeEntry>.from(state);
    next.remove(smartContextId);
    state = Map<String, SmartResumeEntry>.unmodifiable(next);
  }
}

final NotifierProvider<
  SmartPlaylistResumeNotifier,
  Map<String, SmartResumeEntry>
>
smartPlaylistResumeProvider =
    NotifierProvider<
      SmartPlaylistResumeNotifier,
      Map<String, SmartResumeEntry>
    >(SmartPlaylistResumeNotifier.new);

class PlaybackContextNotifier extends Notifier<PlaybackContextInfo> {
  DateTime? _lastCheckpointAt;

  static int? _parsePlaylistId(String? contextId) {
    if (contextId == null || !contextId.startsWith('playlist:')) {
      return null;
    }
    return int.tryParse(contextId.substring('playlist:'.length));
  }

  static bool _isSmartContext(String? contextId) =>
      contextId != null && contextId.startsWith('smart:');

  static bool _didFinalTrackCompleteNaturally(FlutePlaybackSnapshot s) =>
      s.processingState == FluteProcessingState.completed &&
      s.repeatMode == FluteRepeatMode.off &&
      s.queue.isNotEmpty &&
      s.currentIndex >= s.queue.length - 1;

  @override
  PlaybackContextInfo build() {
    ref.listen<FlutePlaybackSnapshot>(playbackControllerProvider, (
      FlutePlaybackSnapshot? prev,
      FlutePlaybackSnapshot next,
    ) {
      final PlaylistRepository repo = ref.read(playlistRepositoryProvider);
      final SmartPlaylistResumeNotifier smartResume = ref.read(
        smartPlaylistResumeProvider.notifier,
      );

      final String? prevContext = prev?.activeQueueContextId;
      final String? nextContext = next.activeQueueContextId;
      final int? prevPlaylistId = _parsePlaylistId(prevContext);
      final int? nextPlaylistId =
          _parsePlaylistId(nextContext) ??
          (nextContext == null ? state.playlistId : null);

      // Flush final checkpoint when stopping or switching away from an active
      // playlist context.
      if (prev != null &&
          prev.currentTrack != null &&
          prevContext != nextContext &&
          prevPlaylistId != null) {
        if (_didFinalTrackCompleteNaturally(prev)) {
          unawaited(
            repo.savePlaylistResumeState(
              playlistId: prevPlaylistId,
              trackRemoteFileId: null,
              positionMs: 0,
            ),
          );
        } else {
          unawaited(
            repo.savePlaylistResumeState(
              playlistId: prevPlaylistId,
              trackRemoteFileId: prev.currentTrack!.remoteFileId,
              positionMs: prev.position.inMilliseconds,
            ),
          );
        }
        _lastCheckpointAt = DateTime.now();
      } else if (prev != null &&
          prev.currentTrack != null &&
          prevContext != nextContext &&
          _isSmartContext(prevContext)) {
        if (_didFinalTrackCompleteNaturally(prev)) {
          smartResume.clearKey(prevContext!);
        } else {
          smartResume.save(
            prevContext!,
            prev.currentTrack!.remoteFileId,
            prev.position.inMilliseconds,
          );
        }
      }

      final PlayableTrack? track = next.currentTrack;
      if (track == null) {
        if (prevPlaylistId != null &&
            prev?.currentTrack != null &&
            prevContext == nextContext) {
          unawaited(
            repo.savePlaylistResumeState(
              playlistId: prevPlaylistId,
              trackRemoteFileId: prev!.currentTrack!.remoteFileId,
              positionMs: prev.position.inMilliseconds,
            ),
          );
        }
        return;
      }

      if (nextPlaylistId != null) {
        if (_didFinalTrackCompleteNaturally(next)) {
          _lastCheckpointAt = DateTime.now();
          unawaited(
            repo.savePlaylistResumeState(
              playlistId: nextPlaylistId,
              trackRemoteFileId: null,
              positionMs: 0,
            ),
          );
          return;
        }
        final bool contextEntered = prevContext != nextContext;
        final bool trackChanged =
            prev?.currentTrack?.remoteFileId != track.remoteFileId;
        final bool pausedJustNow = (prev?.isPlaying == true) && !next.isPlaying;
        final DateTime now = DateTime.now();
        final bool checkpointDue =
            _lastCheckpointAt == null ||
            now.difference(_lastCheckpointAt!) >= const Duration(seconds: 15);
        if (contextEntered || trackChanged || pausedJustNow || checkpointDue) {
          _lastCheckpointAt = now;
          unawaited(
            repo.savePlaylistResumeState(
              playlistId: nextPlaylistId,
              trackRemoteFileId: track.remoteFileId,
              positionMs: next.position.inMilliseconds,
            ),
          );
        }
        return;
      }

      final String? activeSmart = _isSmartContext(nextContext)
          ? nextContext
          : state.smartPlaylistKey;
      if (activeSmart != null) {
        if (_didFinalTrackCompleteNaturally(next)) {
          smartResume.clearKey(activeSmart);
          return;
        }
        final bool contextEntered = prevContext != nextContext;
        final bool trackChanged =
            prev?.currentTrack?.remoteFileId != track.remoteFileId;
        final bool pausedJustNow = (prev?.isPlaying == true) && !next.isPlaying;
        final DateTime now = DateTime.now();
        final bool checkpointDue =
            _lastCheckpointAt == null ||
            now.difference(_lastCheckpointAt!) >= const Duration(seconds: 15);
        if (contextEntered || trackChanged || pausedJustNow || checkpointDue) {
          _lastCheckpointAt = now;
          smartResume.save(
            activeSmart,
            track.remoteFileId,
            next.position.inMilliseconds,
          );
        }
      }
    });
    return const PlaybackContextInfo();
  }

  void setPlaylistContext({required int playlistId, required String label}) {
    state = PlaybackContextInfo(playlistId: playlistId, label: label);
  }

  void setContextLabel(String label) {
    state = PlaybackContextInfo(label: label);
  }

  void clear() {
    state = const PlaybackContextInfo();
  }
}

final NotifierProvider<PlaybackContextNotifier, PlaybackContextInfo>
playbackContextProvider =
    NotifierProvider<PlaybackContextNotifier, PlaybackContextInfo>(
      PlaybackContextNotifier.new,
    );

/// Watches all Drift playlists with track counts.
final StreamProvider<List<PlaylistSummary>> playlistsStreamProvider =
    StreamProvider<List<PlaylistSummary>>(
      (Ref ref) => ref.watch(playlistRepositoryProvider).watchPlaylists(),
    );

/// Watches a single playlist and its ordered tracks.
final playlistDetailProvider = StreamProvider.family<PlaylistDetail?, int>((
  Ref ref,
  int playlistId,
) {
  return ref.watch(playlistRepositoryProvider).watchPlaylistDetail(playlistId);
});

/// Watches smart auto-playlist: Favorites.
final favoriteTracksProvider = StreamProvider.family<List<Track>, int>((
  Ref ref,
  int accountId,
) {
  return ref.watch(libraryRepositoryProvider).watchFavoriteTracks(accountId);
});

/// Watches smart auto-playlist: Recently Played.
final recentlyPlayedTracksProvider = StreamProvider.family<List<Track>, int>((
  Ref ref,
  int accountId,
) {
  return ref
      .watch(libraryRepositoryProvider)
      .watchRecentlyPlayedTracks(accountId);
});

/// Watches smart auto-playlist: Most Played.
final mostPlayedTracksProvider = StreamProvider.family<List<Track>, int>((
  Ref ref,
  int accountId,
) {
  return ref.watch(libraryRepositoryProvider).watchMostPlayedTracks(accountId);
});

/// `0ms` lookup index of tracks saved in Liked Songs or any Playlist for the
/// Search green `✓` badge.
final savedCollectionIndexProvider =
    StreamProvider.family<SavedCollectionIndex, int>((Ref ref, int accountId) {
      return ref
          .watch(playlistRepositoryProvider)
          .watchSavedCollectionIndex(accountId);
    });

/// Tracks whether a cloud `playlists.json` backup/restore sync is running.
class PlaylistBackupBusyNotifier extends Notifier<bool> {
  @override
  bool build() => false;

  void setBusy(bool busy) {
    state = busy;
  }
}

/// Provides the busy flag for manual `playlists.json` backup/restore.
final NotifierProvider<PlaylistBackupBusyNotifier, bool>
playlistBackupBusyProvider = NotifierProvider<PlaylistBackupBusyNotifier, bool>(
  PlaylistBackupBusyNotifier.new,
);

/// Attempts a best-effort `playlists.json` backup after local playlist edits
/// and cancels any redundant queued auto-backup timer.
Future<void> triggerPlaylistBackupBestEffort(
  WidgetRef ref,
  CloudProviderType cloudType,
) async {
  try {
    ref.read(autoBackupSchedulerProvider).cancel();
    await ref
        .read(playlistRepositoryProvider)
        .backupPlaylistsToCloud(cloudType);
  } catch (_) {
    // Local SQLite write already succeeded; background scheduler or Sync retries.
  }
}

/// Prompts for a playlist name (used for both creation and renaming).
Future<String?> showPlaylistNameDialog(
  BuildContext context, {
  required String title,
  required String confirmLabel,
  String initialName = '',
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _PlaylistNameDialog(
      title: title,
      confirmLabel: confirmLabel,
      initialName: initialName,
    ),
  );
}

class _PlaylistNameDialog extends StatefulWidget {
  const _PlaylistNameDialog({
    required this.title,
    required this.confirmLabel,
    required this.initialName,
  });

  final String title;
  final String confirmLabel;
  final String initialName;

  @override
  State<_PlaylistNameDialog> createState() => _PlaylistNameDialogState();
}

class _PlaylistNameDialogState extends State<_PlaylistNameDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialName,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final String trimmed = _controller.text.trim();
    if (trimmed.isNotEmpty) {
      Navigator.of(context).pop(trimmed);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: Theme.of(context).colorScheme.surface,
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textCapitalization: TextCapitalization.words,
        decoration: const InputDecoration(hintText: 'Playlist name'),
        onSubmitted: (_) => _submit(),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: Text(widget.confirmLabel)),
      ],
    );
  }
}

/// Half-height **"Feels Good"** Add-to-Playlist bottom sheet with:
/// - **Strict Keyboard Lockout** (`focusNodeToLock.canRequestFocus = false`
///   across sheet open, tap, and dismiss so Android never pops up the keyboard)
/// - **Liked Songs**, **Last Used**, and **Pinned** playlists prioritized at top
/// - **1-Tap Auto-Dismissing Row Save** with green `✓` spring feedback + 4s
///   **Undo** action inside the Top Floating Pill
/// - **Right-side Checkboxes** for multi-playlist batch saving
Future<void> showAddToPlaylistSheet(
  BuildContext context,
  WidgetRef ref, {
  required List<Track> tracks,
  required CloudProviderType cloudType,
  FocusNode? focusNodeToLock,
}) async {
  if (tracks.isEmpty) {
    return;
  }

  focusNodeToLock?.canRequestFocus = false;
  FocusManager.instance.primaryFocus?.unfocus();

  final String headerTitle = tracks.length == 1
      ? tracks.single.title
      : '${tracks.length} songs selected';

  try {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (BuildContext sheetContext) {
        return _AddToPlaylistSheetContent(
          tracks: tracks,
          headerTitle: headerTitle,
          cloudType: cloudType,
          hostContext: context,
        );
      },
    );
  } finally {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      focusNodeToLock?.canRequestFocus = true;
    });
  }
}

class _AddToPlaylistSheetContent extends ConsumerStatefulWidget {
  const _AddToPlaylistSheetContent({
    required this.tracks,
    required this.headerTitle,
    required this.cloudType,
    required this.hostContext,
  });

  final List<Track> tracks;
  final String headerTitle;
  final CloudProviderType cloudType;
  final BuildContext hostContext;

  @override
  ConsumerState<_AddToPlaylistSheetContent> createState() =>
      _AddToPlaylistSheetContentState();
}

class _AddToPlaylistSheetContentState
    extends ConsumerState<_AddToPlaylistSheetContent> {
  final Set<int> _checkedIds = <int>{};
  int? _justAddedPlaylistId;
  bool _likedJustToggled = false;
  bool _saving = false;

  Future<void> _saveToSinglePlaylist(PlaylistSummary summary) async {
    if (_saving) {
      return;
    }
    setState(() {
      _saving = true;
      _justAddedPlaylistId = summary.playlist.id;
    });
    HapticFeedback.selectionClick();
    final NavigatorState navigator = Navigator.of(context);
    final PlaylistRepository repo = ref.read(playlistRepositoryProvider);
    final PlaylistDetail? existing = await repo.getPlaylistDetail(
      summary.playlist.id,
    );
    final Set<int> alreadyIn =
        existing?.tracks.map((Track t) => t.id).toSet() ?? <int>{};
    final List<Track> newlyAdded = widget.tracks
        .where((Track t) => !alreadyIn.contains(t.id))
        .toList(growable: false);

    for (final Track t in newlyAdded) {
      await repo.addTrackToPlaylist(
        playlistId: summary.playlist.id,
        trackId: t.id,
      );
    }
    unawaited(
      ref
          .read(playbackPreferencesProvider.notifier)
          .setLastUsedPlaylistId(summary.playlist.id),
    );
    unawaited(triggerPlaylistBackupBestEffort(ref, widget.cloudType));

    await Future<void>.delayed(const Duration(milliseconds: 180));
    if (mounted && navigator.canPop()) {
      navigator.pop();
    }
    if (widget.hostContext.mounted) {
      showTopFloatingPill(
        widget.hostContext,
        message: 'Added to "${summary.playlist.name}"',
        icon: Icons.check_circle_rounded,
        duration: const Duration(seconds: 4),
        actionLabel: newlyAdded.isNotEmpty ? 'Undo' : null,
        onAction: newlyAdded.isEmpty
            ? null
            : () {
                unawaited(
                  repo.removeTracksFromPlaylist(
                    playlistId: summary.playlist.id,
                    trackIds: newlyAdded
                        .map((Track t) => t.id)
                        .toList(growable: false),
                  ),
                );
              },
      );
    }
  }

  Future<void> _saveToLikedSongs() async {
    if (_saving) {
      return;
    }
    setState(() {
      _saving = true;
      _likedJustToggled = true;
    });
    HapticFeedback.selectionClick();
    final libRepo = ref.read(libraryRepositoryProvider);
    final List<Track> newlyFavorited = widget.tracks
        .where((Track t) => !t.isFavorite)
        .toList(growable: false);
    final NavigatorState navigator = Navigator.of(context);
    for (final Track t in newlyFavorited) {
      await libRepo.toggleFavorite(t.id);
    }
    unawaited(triggerPlaylistBackupBestEffort(ref, widget.cloudType));
    await Future<void>.delayed(const Duration(milliseconds: 180));
    if (mounted && navigator.canPop()) {
      navigator.pop();
    }
    if (widget.hostContext.mounted) {
      showTopFloatingPill(
        widget.hostContext,
        message: 'Saved to Liked Songs',
        icon: Icons.favorite_rounded,
        duration: const Duration(seconds: 4),
        actionLabel: newlyFavorited.isNotEmpty ? 'Undo' : null,
        onAction: newlyFavorited.isEmpty
            ? null
            : () {
                for (final Track t in newlyFavorited) {
                  unawaited(libRepo.toggleFavorite(t.id));
                }
              },
      );
    }
  }

  Future<void> _saveCheckedBatch(List<PlaylistSummary> summaries) async {
    if (_saving || _checkedIds.isEmpty) {
      return;
    }
    setState(() => _saving = true);
    HapticFeedback.selectionClick();
    final PlaylistRepository repo = ref.read(playlistRepositoryProvider);
    final List<int> targets = _checkedIds.toList(growable: false);
    final NavigatorState navigator = Navigator.of(context);
    for (final int pid in targets) {
      for (final Track t in widget.tracks) {
        await repo.addTrackToPlaylist(playlistId: pid, trackId: t.id);
      }
    }
    unawaited(
      ref
          .read(playbackPreferencesProvider.notifier)
          .setLastUsedPlaylistId(targets.last),
    );
    unawaited(triggerPlaylistBackupBestEffort(ref, widget.cloudType));
    if (mounted && navigator.canPop()) {
      navigator.pop();
    }
    if (widget.hostContext.mounted) {
      showTopFloatingPill(
        widget.hostContext,
        message:
            'Added to ${targets.length} ${targets.length == 1 ? 'playlist' : 'playlists'}',
        icon: Icons.playlist_add_check_rounded,
        duration: const Duration(seconds: 4),
        actionLabel: 'Undo',
        onAction: () {
          final List<int> ids = widget.tracks
              .map((Track t) => t.id)
              .toList(growable: false);
          for (final int pid in targets) {
            unawaited(
              repo.removeTracksFromPlaylist(playlistId: pid, trackIds: ids),
            );
          }
        },
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final AsyncValue<List<PlaylistSummary>> playlistsAsync = ref.watch(
      playlistsStreamProvider,
    );
    final PlaylistRepository repo = ref.read(playlistRepositoryProvider);
    final int? lastUsedId = ref.watch(
      playbackPreferencesProvider.select((p) => p.lastUsedPlaylistId),
    );
    final double maxHeight = (MediaQuery.sizeOf(context).height * 0.56).clamp(
      320.0,
      520.0,
    );
    final Track? previewTrack = widget.tracks.length == 1
        ? widget.tracks.single
        : null;

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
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
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 12, 10),
                child: Row(
                  children: <Widget>[
                    if (previewTrack != null) ...<Widget>[
                      OnlineTrackArtwork(
                        artworkUrl: previewTrack.artworkUrl,
                        size: 42,
                        borderRadius: 10,
                      ),
                      const SizedBox(width: 12),
                    ],
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            widget.headerTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: AuroraColors.crispLight,
                              fontWeight: FontWeight.w700,
                              fontSize: 15,
                            ),
                          ),
                          Text(
                            previewTrack?.artist?.trim().isNotEmpty == true
                                ? previewTrack!.artist!
                                : 'Tap playlist to save immediately',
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
                    TextButton.icon(
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('New'),
                      onPressed: () async {
                        final NavigatorState navigator = Navigator.of(context);
                        final String? name = await showPlaylistNameDialog(
                          context,
                          title: 'New Playlist',
                          confirmLabel: 'Create',
                        );
                        if (name == null) {
                          return;
                        }
                        final Playlist created = await repo.createPlaylist(
                          name: name,
                        );
                        for (final Track t in widget.tracks) {
                          await repo.addTrackToPlaylist(
                            playlistId: created.id,
                            trackId: t.id,
                          );
                        }
                        if (mounted && navigator.canPop()) {
                          navigator.pop();
                        }
                        unawaited(
                          ref
                              .read(playbackPreferencesProvider.notifier)
                              .setLastUsedPlaylistId(created.id),
                        );
                        unawaited(
                          triggerPlaylistBackupBestEffort(
                            ref,
                            widget.cloudType,
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              // Liked Songs Top Shortcut
              ListTile(
                dense: true,
                leading: Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    gradient: AuroraColors.auroraAccentGradient,
                  ),
                  child: const Icon(
                    Icons.favorite_rounded,
                    size: 19,
                    color: AuroraColors.midnightInk,
                  ),
                ),
                title: const Text(
                  'Liked Songs',
                  style: TextStyle(
                    color: AuroraColors.crispLight,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                subtitle: const Text(
                  'Instant favorite collection',
                  style: TextStyle(
                    color: AuroraColors.mutedSlate,
                    fontSize: 11.5,
                  ),
                ),
                trailing: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  child: _likedJustToggled
                      ? const Icon(
                          Icons.check_circle_rounded,
                          key: ValueKey<String>('liked-ok'),
                          color: AuroraColors.electricMintCyan,
                        )
                      : const Icon(
                          Icons.favorite_border_rounded,
                          key: ValueKey<String>('liked-idle'),
                          color: AuroraColors.mutedSlate,
                        ),
                ),
                onTap: _saveToLikedSongs,
              ),
              const Divider(height: 1),
              Expanded(
                child: playlistsAsync.when(
                  loading: () =>
                      const Center(child: CircularProgressIndicator()),
                  error: (Object err, _) => Center(child: Text(err.toString())),
                  data: (List<PlaylistSummary> rawSummaries) {
                    if (rawSummaries.isEmpty) {
                      return const Center(
                        child: Padding(
                          padding: EdgeInsets.all(20),
                          child: Text(
                            'No custom playlists yet. Tap "New" to create one.',
                            style: TextStyle(color: AuroraColors.mutedSlate),
                          ),
                        ),
                      );
                    }
                    // Prioritize Last Used -> Pinned -> Remaining
                    final List<PlaylistSummary> sorted =
                        List<PlaylistSummary>.from(rawSummaries)..sort((a, b) {
                          final int aRank = a.playlist.id == lastUsedId
                              ? 0
                              : (a.playlist.isPinned ? 1 : 2);
                          final int bRank = b.playlist.id == lastUsedId
                              ? 0
                              : (b.playlist.isPinned ? 1 : 2);
                          return aRank.compareTo(bRank);
                        });

                    return ListView.builder(
                      itemCount: sorted.length,
                      itemBuilder: (BuildContext context, int index) {
                        final PlaylistSummary summary = sorted[index];
                        final int pid = summary.playlist.id;
                        final bool isJustAdded = _justAddedPlaylistId == pid;
                        final bool checked = _checkedIds.contains(pid);
                        final String badge = pid == lastUsedId
                            ? ' • Last Used'
                            : (summary.playlist.isPinned ? ' • Pinned' : '');

                        return ListTile(
                          leading: OnlineTrackArtwork(
                            artworkUrl: summary.previewArtworkUrls.isNotEmpty
                                ? summary.previewArtworkUrls.first
                                : null,
                            size: 40,
                            borderRadius: 9,
                          ),
                          title: Text(
                            summary.playlist.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: AuroraColors.crispLight,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          subtitle: Text(
                            '${summary.trackCount} ${summary.trackCount == 1 ? 'song' : 'songs'}$badge',
                            style: const TextStyle(
                              color: AuroraColors.mutedSlate,
                              fontSize: 11.5,
                            ),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              if (isJustAdded)
                                const Padding(
                                  padding: EdgeInsets.only(right: 6),
                                  child: Icon(
                                    Icons.check_circle_rounded,
                                    color: AuroraColors.electricMintCyan,
                                  ),
                                ),
                              Checkbox(
                                value: checked,
                                activeColor: AuroraColors.electricMintCyan,
                                checkColor: AuroraColors.midnightInk,
                                onChanged: (bool? v) {
                                  HapticFeedback.selectionClick();
                                  setState(() {
                                    if (v == true) {
                                      _checkedIds.add(pid);
                                    } else {
                                      _checkedIds.remove(pid);
                                    }
                                  });
                                },
                              ),
                            ],
                          ),
                          onTap: () => _saveToSinglePlaylist(summary),
                        );
                      },
                    );
                  },
                ),
              ),
              if (_checkedIds.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(44),
                      backgroundColor: AuroraColors.electricMintCyan,
                      foregroundColor: AuroraColors.midnightInk,
                    ),
                    icon: const Icon(Icons.playlist_add_check_rounded),
                    label: Text(
                      'Add to ${_checkedIds.length} ${_checkedIds.length == 1 ? 'Playlist' : 'Playlists'}',
                    ),
                    onPressed: () => _saveCheckedBatch(
                      playlistsAsync.value ?? const <PlaylistSummary>[],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
