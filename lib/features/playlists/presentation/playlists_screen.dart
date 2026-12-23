import 'dart:io' as io;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/flute_icons.dart';

import '../../../audio/playback_providers.dart';
import '../../../core/database/app_database.dart';
import '../../../core/database/playlist_repository.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/theme/aurora_colors.dart';
import '../../../core/widgets/aurora_glass.dart';
import '../../../core/widgets/online_track_artwork.dart';
import '../../../core/widgets/shimmer_skeleton.dart';
import '../../../core/widgets/top_floating_pill.dart';
import '../../settings/presentation/settings_screen.dart';
import 'playlist_detail_screen.dart';
import 'playlist_providers.dart';
import 'smart_playlist_detail_screen.dart';

/// Playlists tab screen featuring Smart Auto-Playlists (`Favorites`,
/// `Recently Played`, `Most Played`), custom playlists CRUD, and
/// locked-folder `playlists.json` cloud backup sync.
class PlaylistsScreen extends ConsumerWidget {
  /// Creates a [PlaylistsScreen].
  const PlaylistsScreen({super.key, required this.account, this.onOpenDetail});

  final CloudAccount account;
  final VoidCallback? onOpenDetail;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AsyncValue<List<PlaylistSummary>> playlistsAsync = ref.watch(
      playlistsStreamProvider,
    );
    final int favCount =
        ref.watch(favoriteTracksProvider(account.id)).value?.length ?? 0;

    final bool hasMiniPlayer = ref.watch(
      playbackControllerProvider.select((s) => s.currentTrack != null),
    );
    final double bottomListPadding =
        (hasMiniPlayer ? 82 : 18) +
        MediaQuery.paddingOf(context).bottom +
        MediaQuery.viewInsetsOf(context).bottom +
        98;

    return SafeArea(
      bottom: false,
      child: Column(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
            child: Column(
              children: <Widget>[
                Row(
                  children: <Widget>[
                    const Expanded(
                      child: Text(
                        'Playlists',
                        style: TextStyle(
                          color: AuroraColors.studioWhite,
                          fontSize: 28,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.7,
                        ),
                      ),
                    ),
                    AuroraGlassButton(
                      compact: true,
                      expand: false,
                      icon: FluteIcons.add,
                      label: 'New',
                      accentColor: AuroraColors.electricCoralRose,
                      onPressed: () => _createPlaylist(context, ref),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: <Widget>[
                    AuroraIconCapsule(
                      tooltip: 'Import Playlist (Spotify / YouTube / Text)',
                      icon: FluteIcons.fileDownload,
                      iconColor: AuroraColors.crispLight,
                      size: 38,
                      iconSize: 20,
                      onPressed: () => _importPlaylistDialog(context, ref),
                    ),
                    const SizedBox(width: 8),
                    AuroraIconCapsule(
                      tooltip: 'Account & Settings',
                      icon: FluteIcons.user,
                      iconColor: AuroraColors.crispLight,
                      size: 38,
                      iconSize: 20,
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => SettingsScreen(account: account),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: EdgeInsets.fromLTRB(16, 4, 16, bottomListPadding),
              children: <Widget>[
                Text(
                  'Collection',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                    color: AuroraColors.crispLight,
                  ),
                ),
                const SizedBox(height: 10),
                _SmartPlaylistTile(
                  type: SmartPlaylistType.favorites,
                  count: favCount,
                  accent: AuroraColors.studioWhite,
                  onTap: () =>
                      _openSmartPlaylist(context, SmartPlaylistType.favorites),
                ),
                const SizedBox(height: 20),
                Text(
                  'Your playlists',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                    color: AuroraColors.crispLight,
                  ),
                ),
                const SizedBox(height: 10),
                playlistsAsync.when(
                  loading: () => const Padding(
                    padding: EdgeInsets.symmetric(vertical: 16),
                    child: Column(
                      children: <Widget>[
                        ShimmerBox(
                          width: double.infinity,
                          height: 58,
                          borderRadius: 16,
                        ),
                        SizedBox(height: 10),
                        ShimmerBox(
                          width: double.infinity,
                          height: 58,
                          borderRadius: 16,
                        ),
                      ],
                    ),
                  ),
                  error: (Object error, _) => Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      'Could not load playlists: $error',
                      style: const TextStyle(color: AuroraColors.errorCoral),
                    ),
                  ),
                  data: (List<PlaylistSummary> playlists) {
                    if (playlists.isEmpty) {
                      return AuroraGlassCard(
                        padding: const EdgeInsets.all(22),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            const Icon(
                              FluteIcons.playlist,
                              size: 40,
                              color: AuroraColors.coolGrey,
                            ),
                            const SizedBox(height: 10),
                            Text(
                              'No custom playlists yet',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Create playlists and back them up to playlists.json inside your cloud folder.',
                              style: Theme.of(context).textTheme.bodyMedium,
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 14),
                            AuroraAccentButton(
                              label: 'Create Playlist',
                              icon: FluteIcons.add,
                              expand: false,
                              onPressed: () => _createPlaylist(context, ref),
                            ),
                          ],
                        ),
                      );
                    }

                    final List<PlaylistSummary> pinned = playlists
                        .where((PlaylistSummary s) => s.playlist.isPinned)
                        .toList(growable: false);

                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        if (pinned.isNotEmpty) ...<Widget>[
                          Text(
                            'Pinned playlists',
                            style: Theme.of(context).textTheme.titleMedium
                                ?.copyWith(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: -0.2,
                                  color: AuroraColors.crispLight,
                                ),
                          ),
                          const SizedBox(height: 8),
                          SizedBox(
                            height: 108,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              itemCount: pinned.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(width: 10),
                              itemBuilder: (BuildContext context, int i) {
                                final PlaylistSummary summary = pinned[i];
                                return _PinnedPlaylistStripCard(
                                  summary: summary,
                                  onTap: () {
                                    onOpenDetail?.call();
                                    Navigator.of(context).push(
                                      MaterialPageRoute<void>(
                                        builder: (_) => PlaylistDetailScreen(
                                          playlistId: summary.playlist.id,
                                          account: account,
                                        ),
                                      ),
                                    );
                                  },
                                  onPlay: summary.previewTracks.isEmpty
                                      ? null
                                      : () {
                                          ref
                                              .read(
                                                playbackControllerProvider
                                                    .notifier,
                                              )
                                              .playDriftTracks(
                                                summary.previewTracks,
                                                queueContextId:
                                                    'playlist:${summary.playlist.id}',
                                              );
                                        },
                                );
                              },
                            ),
                          ),
                          const SizedBox(height: 16),
                        ],
                        LayoutBuilder(
                          builder:
                              (
                                BuildContext context,
                                BoxConstraints constraints,
                              ) {
                                final int columns = constraints.maxWidth >= 560
                                    ? 3
                                    : 2;
                                return GridView.builder(
                                  shrinkWrap: true,
                                  physics: const NeverScrollableScrollPhysics(),
                                  gridDelegate:
                                      SliverGridDelegateWithFixedCrossAxisCount(
                                        crossAxisCount: columns,
                                        crossAxisSpacing: 12,
                                        mainAxisSpacing: 16,
                                        childAspectRatio: 0.71,
                                      ),
                                  itemCount: playlists.length,
                                  itemBuilder: (BuildContext context, int index) {
                                    final PlaylistSummary summary =
                                        playlists[index];
                                    return RepaintBoundary(
                                      key: ValueKey<int>(summary.playlist.id),
                                      child: _PlaylistCard(
                                        summary: summary,
                                        onTap: () {
                                          onOpenDetail?.call();
                                          Navigator.of(context).push(
                                            MaterialPageRoute<void>(
                                              builder: (_) =>
                                                  PlaylistDetailScreen(
                                                    playlistId:
                                                        summary.playlist.id,
                                                    account: account,
                                                  ),
                                            ),
                                          );
                                        },
                                        onPlay: summary.previewTracks.isEmpty
                                            ? null
                                            : () {
                                                ref
                                                    .read(
                                                      playbackControllerProvider
                                                          .notifier,
                                                    )
                                                    .playDriftTracks(
                                                      summary.previewTracks,
                                                      queueContextId:
                                                          'playlist:${summary.playlist.id}',
                                                    );
                                              },
                                        onTogglePin: () => _togglePinPlaylist(
                                          context,
                                          ref,
                                          summary.playlist,
                                        ),
                                        onRename: () => _renamePlaylist(
                                          context,
                                          ref,
                                          summary.playlist,
                                        ),
                                        onDelete: () => _deletePlaylist(
                                          context,
                                          ref,
                                          summary.playlist,
                                        ),
                                      ),
                                    );
                                  },
                                );
                              },
                        ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _openSmartPlaylist(BuildContext context, SmartPlaylistType type) {
    onOpenDetail?.call();
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SmartPlaylistDetailScreen(type: type, account: account),
      ),
    );
  }

  Future<void> _importPlaylistDialog(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final TextEditingController nameCtrl = TextEditingController();
    final TextEditingController inputCtrl = TextEditingController();
    bool importing = false;
    String? progressLabel;
    String? errorMsg;

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext dialogContext) {
        return StatefulBuilder(
          builder: (BuildContext ctx, StateSetter setDialogState) {
            return AlertDialog(
              backgroundColor: Theme.of(dialogContext).colorScheme.surface,
              title: const Text('1-Tap Playlist Import'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    const Text(
                      'Paste a public Spotify playlist URL, YouTube playlist URL, or multi-line "Song - Artist" list.',
                      style: TextStyle(
                        color: AuroraColors.mutedSlate,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: nameCtrl,
                      enabled: !importing,
                      decoration: const InputDecoration(
                        hintText: 'Playlist name (optional)',
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: inputCtrl,
                      enabled: !importing,
                      minLines: 3,
                      maxLines: 5,
                      decoration: const InputDecoration(
                        hintText: 'https://open.spotify.com/playlist/...\nOR 1 song per line',
                      ),
                    ),
                    if (importing && progressLabel != null) ...<Widget>[
                      const SizedBox(height: 12),
                      Row(
                        children: <Widget>[
                          const ShimmerBox(
                            width: 28,
                            height: 14,
                            borderRadius: 7,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              progressLabel!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: AuroraColors.crispLight,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (errorMsg != null) ...<Widget>[
                      const SizedBox(height: 8),
                      Text(
                        errorMsg!,
                        style: const TextStyle(
                          color: AuroraColors.errorCoral,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              actions: <Widget>[
                TextButton(
                  onPressed: importing
                      ? null
                      : () => Navigator.of(dialogContext).pop(),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: importing
                      ? null
                      : () async {
                          setDialogState(() {
                            importing = true;
                            errorMsg = null;
                            progressLabel = 'Reading playlist...';
                          });
                          try {
                            final BatchPlaylistImportResult result = await ref
                                .read(playlistImportServiceProvider)
                                .importFromInput(
                                  cloudAccountId: account.id,
                                  cloudType: account.cloudType,
                                  rawInput: inputCtrl.text,
                                  customPlaylistName: nameCtrl.text,
                                  onProgress: (int done, int total, String _) {
                                    if (ctx.mounted) {
                                      setDialogState(() {
                                        progressLabel =
                                            'Importing $done / $total songs';
                                      });
                                    }
                                  },
                                );
                            await triggerPlaylistBackupBestEffort(
                              ref,
                              account.cloudType,
                            );
                            if (dialogContext.mounted) {
                              Navigator.of(dialogContext).pop();
                            }
                            if (context.mounted) {
                              showTopFloatingPill(
                                context,
                                message:
                                    'Imported ${result.importedCount} songs into "${result.playlist.name}"',
                                icon: FluteIcons.checklist,
                              );
                            }
                          } catch (err) {
                            if (ctx.mounted) {
                              setDialogState(() {
                                importing = false;
                                errorMsg = err.toString();
                              });
                            }
                          }
                        },
                  child: const Text('Import'),
                ),
              ],
            );
          },
        );
      },
    );
    nameCtrl.dispose();
    inputCtrl.dispose();
  }

  Future<void> _createPlaylist(BuildContext context, WidgetRef ref) async {
    final String? name = await showPlaylistNameDialog(
      context,
      title: 'New Playlist',
      confirmLabel: 'Create',
    );
    if (name == null) {
      return;
    }
    await ref.read(playlistRepositoryProvider).createPlaylist(name: name);
    await triggerPlaylistBackupBestEffort(ref, account.cloudType);
  }

  Future<void> _renamePlaylist(
    BuildContext context,
    WidgetRef ref,
    Playlist playlist,
  ) async {
    final String? name = await showPlaylistNameDialog(
      context,
      title: 'Rename Playlist',
      confirmLabel: 'Save',
      initialName: playlist.name,
    );
    if (name == null) {
      return;
    }
    await ref
        .read(playlistRepositoryProvider)
        .renamePlaylist(playlistId: playlist.id, name: name);
    await triggerPlaylistBackupBestEffort(ref, account.cloudType);
  }

  Future<void> _togglePinPlaylist(
    BuildContext context,
    WidgetRef ref,
    Playlist playlist,
  ) async {
    try {
      final bool pinned = await ref
          .read(playlistRepositoryProvider)
          .togglePinPlaylist(playlist.id);
      await triggerPlaylistBackupBestEffort(ref, account.cloudType);
      if (context.mounted) {
        showTopFloatingPill(
          context,
          message: pinned
              ? 'Pinned "${playlist.name}" to top'
              : 'Unpinned "${playlist.name}"',
          icon: pinned ? FluteIcons.pin : FluteIcons.pin,
        );
      }
    } on StateError catch (err) {
      if (context.mounted) {
        showTopFloatingPill(context, message: err.message, isError: true);
      }
    }
  }

  Future<void> _deletePlaylist(
    BuildContext context,
    WidgetRef ref,
    Playlist playlist,
  ) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        backgroundColor: Theme.of(dialogContext).colorScheme.surface,
        title: Text("Delete '${playlist.name}'?"),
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
    await ref.read(playlistRepositoryProvider).deletePlaylist(playlist.id);
    await triggerPlaylistBackupBestEffort(ref, account.cloudType);
    if (context.mounted) {
      showTopFloatingPill(
        context,
        message: 'Deleted "${playlist.name}"',
        icon: FluteIcons.delete,
      );
    }
  }
}

class _SmartPlaylistTile extends StatelessWidget {
  const _SmartPlaylistTile({
    required this.type,
    required this.count,
    required this.accent,
    required this.onTap,
  });

  final SmartPlaylistType type;
  final int count;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final Color surface = Theme.of(context).colorScheme.surface;
    final Color primary = Theme.of(context).colorScheme.primary;
    final Color secondary = Theme.of(context).colorScheme.secondary;
    return AuroraSpringPressable(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: CustomPaint(
          foregroundPainter: const AuroraSpecularBorderPainter(
            borderRadius: 18,
            strokeWidth: 1.0,
            topAlpha: 0.28,
            midAlpha: 0.08,
            bottomAlpha: 0.14,
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: <Color>[
                  Color.lerp(surface, primary, 0.42)!,
                  Color.lerp(surface, secondary, 0.32)!,
                ],
              ),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: primary.withValues(alpha: 0.24),
                  blurRadius: 10,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                borderRadius: BorderRadius.circular(18),
                onTap: onTap,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  child: Row(
                    children: <Widget>[
                      Container(
                        width: 46,
                        height: 46,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(13),
                          color: Colors.white.withValues(alpha: 0.16),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.24),
                            width: 0.85,
                          ),
                        ),
                        child: Icon(type.icon, color: Colors.white, size: 23),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              type.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: AuroraColors.studioWhite,
                                fontWeight: FontWeight.w800,
                                fontSize: 16,
                                letterSpacing: -0.2,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '$count ${count == 1 ? 'song' : 'songs'}',
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.78),
                                fontSize: 12.5,
                                fontFeatures: const <FontFeature>[
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Icon(
                        FluteIcons.chevronRight,
                        color: Colors.white,
                        size: 22,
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
  }
}

class _PlaylistCard extends StatelessWidget {
  const _PlaylistCard({
    required this.summary,
    required this.onTap,
    required this.onPlay,
    required this.onTogglePin,
    required this.onRename,
    required this.onDelete,
  });

  final PlaylistSummary summary;
  final VoidCallback onTap;
  final VoidCallback? onPlay;
  final VoidCallback onTogglePin;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return AuroraSpringPressable(
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            AspectRatio(
              aspectRatio: 1.0,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.36),
                      blurRadius: 10,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: _PlaylistCollageArt(
                  artworkUrls: summary.previewArtworkUrls,
                  customCoverPath: summary.playlist.customCoverPath,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        summary.playlist.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AuroraColors.crispLight,
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${summary.trackCount} ${summary.trackCount == 1 ? 'song' : 'songs'}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AuroraColors.coolGrey,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 30,
                    height: 32,
                  ),
                  icon: const Icon(
                    FluteIcons.more,
                    color: AuroraColors.coolGrey,
                    size: 18,
                  ),
                  color: Theme.of(context).colorScheme.surface,
                  onSelected: (String value) {
                    if (value == 'play') {
                      onPlay?.call();
                    } else if (value == 'pin') {
                      onTogglePin();
                    } else if (value == 'rename') {
                      onRename();
                    } else if (value == 'delete') {
                      onDelete();
                    }
                  },
                  itemBuilder: (_) => <PopupMenuEntry<String>>[
                    if (onPlay != null)
                      const PopupMenuItem<String>(
                        value: 'play',
                        child: Text('Play'),
                      ),
                    PopupMenuItem<String>(
                      value: 'pin',
                      child: Text(
                        summary.playlist.isPinned ? 'Unpin' : 'Pin to Top',
                      ),
                    ),
                    const PopupMenuItem<String>(
                      value: 'rename',
                      child: Text('Rename'),
                    ),
                    const PopupMenuItem<String>(
                      value: 'delete',
                      child: Text('Delete'),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _PinnedPlaylistStripCard extends StatelessWidget {
  const _PinnedPlaylistStripCard({
    required this.summary,
    required this.onTap,
    this.onPlay,
  });

  final PlaylistSummary summary;
  final VoidCallback onTap;
  final VoidCallback? onPlay;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 196,
      child: AuroraGlassCard(
        borderRadius: 12,
        padding: const EdgeInsets.all(10),
        onTap: onTap,
        child: Row(
          children: <Widget>[
            SizedBox(
              width: 58,
              height: 58,
              child: _PlaylistCollageArt(
                artworkUrls: summary.previewArtworkUrls,
                customCoverPath: summary.playlist.customCoverPath,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      const Icon(
                        FluteIcons.pin,
                        size: 12,
                        color: AuroraColors.coolGrey,
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          summary.playlist.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: AuroraColors.crispLight,
                            fontWeight: FontWeight.w700,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${summary.trackCount} ${summary.trackCount == 1 ? 'song' : 'songs'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: AuroraColors.mutedSlate,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
            if (onPlay != null)
              IconButton(
                tooltip: 'Play pinned playlist',
                visualDensity: VisualDensity.compact,
                icon: const Icon(
                  FluteIcons.play,
                  color: AuroraColors.studioWhite,
                  size: 24,
                ),
                onPressed: onPlay,
              ),
          ],
        ),
      ),
    );
  }
}

class _PlaylistCollageArt extends StatelessWidget {
  const _PlaylistCollageArt({required this.artworkUrls, this.customCoverPath});

  final List<String> artworkUrls;
  final String? customCoverPath;

  @override
  Widget build(BuildContext context) {
    final BorderRadius radius = BorderRadius.circular(16);
    final String? cleanCustom = customCoverPath?.trim();
    if (cleanCustom != null && cleanCustom.isNotEmpty) {
      final io.File file = io.File(cleanCustom);
      if (file.existsSync()) {
        return ClipRRect(
          borderRadius: radius,
          child: Image.file(
            file,
            fit: BoxFit.cover,
            cacheWidth: 160,
            cacheHeight: 160,
            filterQuality: FilterQuality.low,
          ),
        );
      }
    }

    if (artworkUrls.isEmpty) {
      return Container(
        decoration: BoxDecoration(
          borderRadius: radius,
          color: Theme.of(context).colorScheme.surface,
        ),
        child: const Center(
          child: Icon(
            FluteIcons.musicNotes,
            color: AuroraColors.coolGrey,
            size: 32,
          ),
        ),
      );
    }

    if (artworkUrls.length == 1) {
      return ClipRRect(
        borderRadius: radius,
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints box) {
            return OnlineTrackArtwork(
              artworkUrl: artworkUrls.first,
              size: box.maxWidth,
              borderRadius: 8,
              cacheSize: 192,
            );
          },
        ),
      );
    }

    Widget cell(String? url) {
      return Expanded(
        child: url == null
            ? DecoratedBox(
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surface,
                ),
                child: Center(
                  child: Icon(
                    FluteIcons.musicNote,
                    color: AuroraColors.mutedSlate,
                    size: 18,
                  ),
                ),
              )
            : LayoutBuilder(
                builder: (BuildContext context, BoxConstraints box) {
                  return OnlineTrackArtwork(
                    artworkUrl: url,
                    size: box.maxWidth,
                    borderRadius: 0,
                    cacheSize: 128,
                  );
                },
              ),
      );
    }

    return ClipRRect(
      borderRadius: radius,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(color: AuroraColors.hairlineBorder, width: 0.5),
          borderRadius: radius,
        ),
        child: Column(
          children: <Widget>[
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  cell(artworkUrls[0]),
                  const SizedBox(width: 1.5),
                  cell(artworkUrls.length > 1 ? artworkUrls[1] : null),
                ],
              ),
            ),
            const SizedBox(height: 1.5),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  cell(artworkUrls.length > 2 ? artworkUrls[2] : null),
                  const SizedBox(width: 1.5),
                  cell(artworkUrls.length > 3 ? artworkUrls[3] : null),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
