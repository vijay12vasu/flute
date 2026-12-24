import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../audio/playable_track.dart';
import '../../../audio/playback_providers.dart';
import '../../../core/database/app_database.dart';
import '../../../core/database/library_repository.dart';
import '../../../core/database/playlist_repository.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/theme/aurora_colors.dart';
import '../../../core/theme/flute_icons.dart';
import '../../../core/widgets/aurora_glass.dart';
import '../../../core/widgets/online_track_artwork.dart';
import '../../../core/widgets/top_floating_pill.dart';
import '../../../online_music/online_music_models.dart';
import '../../playlists/presentation/playlist_providers.dart';

/// Opens the shared Aurora Glass Paste Link dialog accepting YouTube videos,
/// YouTube playlists, and direct `.mp3`/`.m4a`/`.aac`/`.ogg` audio URLs.
///
/// Pasted links always persist with `inLibrary = true` so they appear inside the
/// user's Library Vault immediately.
Future<void> showPasteAnyLinkDialog(
  BuildContext context, {
  required CloudAccount account,
  String initialText = '',
}) {
  return showDialog<void>(
    context: context,
    builder: (_) =>
        _PasteAnyLinkDialog(account: account, initialText: initialText),
  );
}

/// Actions available after an Android media link is resolved.
enum SharedLinkAction {
  importPlaylist,
  playNow,
  playNext,
  addToPlaylist,
  addToFavorites,
}

/// Resolves a shared link with the same provider and storage flow as Paste Link.
Future<void> performSharedLinkAction(
  BuildContext context,
  WidgetRef ref, {
  required CloudAccount account,
  required String url,
  required SharedLinkAction action,
}) async {
  try {
    final PastedLinkResolution resolution = await ref
        .read(onlineMusicProvider)
        .resolvePastedLink(url);
    if (!context.mounted) return;

    switch (resolution) {
      case PastedPlaylistLink(:final OnlinePlaylistImportResult playlist):
        if (action != SharedLinkAction.importPlaylist) {
          showTopFloatingPill(
            context,
            message: 'Choose Import Playlist for this link.',
            icon: Icons.info_outline_rounded,
          );
          return;
        }
        await _importResolvedPlaylist(context, ref, account, playlist);
        return;
      case PastedSingleTrackLink(:final OnlineTrackResult track):
        if (action == SharedLinkAction.importPlaylist) {
          showTopFloatingPill(
            context,
            message: 'This link points to a track, not a playlist.',
            icon: Icons.info_outline_rounded,
          );
          return;
        }
        final Track saved = await ref
            .read(libraryRepositoryProvider)
            .addOnlineTrack(
              cloudAccountId: account.id,
              cloudType: account.cloudType,
              track: track,
              inLibrary: false,
            );
        await triggerPlaylistBackupBestEffort(ref, account.cloudType);
        if (!context.mounted) return;
        final PlayableTrack playable = PlayableTrack.fromTrack(saved);
        switch (action) {
          case SharedLinkAction.playNow:
            await ref.read(playbackControllerProvider.notifier).playTracks(
              <PlayableTrack>[playable],
            );
            if (context.mounted) {
              showTopFloatingPill(
                context,
                message: 'Playing "${track.title}"',
                icon: FluteIcons.play,
              );
            }
            return;
          case SharedLinkAction.playNext:
            await ref
                .read(playbackControllerProvider.notifier)
                .playNext(playable);
            if (context.mounted) {
              showTopFloatingPill(
                context,
                message: 'Added "${track.title}" to play next',
                icon: FluteIcons.playlist,
              );
            }
            return;
          case SharedLinkAction.addToPlaylist:
            await showAddToPlaylistSheet(
              context,
              ref,
              tracks: <Track>[saved],
              cloudType: account.cloudType,
            );
            return;
          case SharedLinkAction.addToFavorites:
            if (!saved.isFavorite) {
              await ref
                  .read(libraryRepositoryProvider)
                  .toggleFavorite(saved.id);
            }
            await triggerPlaylistBackupBestEffort(ref, account.cloudType);
            if (context.mounted) {
              showTopFloatingPill(
                context,
                message: 'Added "${track.title}" to Favorites',
                icon: FluteIcons.heartFill,
              );
            }
            return;
          case SharedLinkAction.importPlaylist:
            break;
        }
    }
  } on OnlineMusicException catch (error) {
    if (context.mounted) {
      showTopFloatingPill(
        context,
        message: error.message,
        icon: Icons.error_outline_rounded,
        isError: true,
      );
    }
  } catch (error) {
    if (context.mounted) {
      showTopFloatingPill(
        context,
        message: 'Could not open shared link: $error',
        icon: Icons.error_outline_rounded,
        isError: true,
      );
    }
  }
}

Future<void> _importResolvedPlaylist(
  BuildContext context,
  WidgetRef ref,
  CloudAccount account,
  OnlinePlaylistImportResult playlist,
) async {
  final LibraryRepository libraryRepo = ref.read(libraryRepositoryProvider);
  final PlaylistRepository playlistRepo = ref.read(playlistRepositoryProvider);
  final List<Track> savedTracks = <Track>[];
  for (final OnlineTrackResult item in playlist.tracks) {
    savedTracks.add(
      await libraryRepo.addOnlineTrack(
        cloudAccountId: account.id,
        cloudType: account.cloudType,
        track: item,
        inLibrary: true,
      ),
    );
  }
  await playlistRepo.createPlaylistWithTracks(
    name: playlist.playlistTitle,
    tracks: savedTracks,
    cloudType: account.cloudType,
  );
  await triggerPlaylistBackupBestEffort(ref, account.cloudType);
  if (context.mounted) {
    showTopFloatingPill(
      context,
      message:
          'Imported ${savedTracks.length} songs into "${playlist.playlistTitle}"',
      icon: Icons.playlist_add_check_rounded,
    );
  }
}

class _PasteAnyLinkDialog extends ConsumerStatefulWidget {
  const _PasteAnyLinkDialog({required this.account, required this.initialText});

  final CloudAccount account;
  final String initialText;

  @override
  ConsumerState<_PasteAnyLinkDialog> createState() =>
      _PasteAnyLinkDialogState();
}

class _PasteAnyLinkDialogState extends ConsumerState<_PasteAnyLinkDialog> {
  final TextEditingController _urlController = TextEditingController();
  bool _isBusy = false;
  String? _errorText;
  OnlineTrackResult? _resolvedTrack;

  @override
  void initState() {
    super.initState();
    _urlController.text = widget.initialText;
  }

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  Future<void> _pasteFromClipboard() async {
    final ClipboardData? clip = await Clipboard.getData(Clipboard.kTextPlain);
    final String text = clip?.text?.trim() ?? '';
    if (text.isNotEmpty) {
      setState(() {
        _urlController.text = text;
        _errorText = null;
      });
    }
  }

  Future<void> _resolveLink() async {
    final String rawUrl = _urlController.text.trim();
    if (rawUrl.isEmpty) {
      setState(() {
        _errorText = 'Please enter a YouTube or direct audio URL.';
      });
      return;
    }

    setState(() {
      _isBusy = true;
      _errorText = null;
      _resolvedTrack = null;
    });

    try {
      final PastedLinkResolution resolution = await ref
          .read(onlineMusicProvider)
          .resolvePastedLink(rawUrl);

      if (!mounted) {
        return;
      }

      switch (resolution) {
        case PastedSingleTrackLink(:final OnlineTrackResult track):
          setState(() {
            _isBusy = false;
            _resolvedTrack = track;
          });
          return;

        case PastedPlaylistLink(:final OnlinePlaylistImportResult playlist):
          final LibraryRepository libraryRepo = ref.read(
            libraryRepositoryProvider,
          );
          final PlaylistRepository playlistRepo = ref.read(
            playlistRepositoryProvider,
          );
          final List<Track> savedTracks = <Track>[];
          for (final OnlineTrackResult item in playlist.tracks) {
            final Track saved = await libraryRepo.addOnlineTrack(
              cloudAccountId: widget.account.id,
              cloudType: widget.account.cloudType,
              track: item,
              inLibrary: true,
            );
            savedTracks.add(saved);
          }
          await playlistRepo.createPlaylistWithTracks(
            name: playlist.playlistTitle,
            tracks: savedTracks,
            cloudType: widget.account.cloudType,
          );
          await triggerPlaylistBackupBestEffort(ref, widget.account.cloudType);
          if (!mounted) {
            return;
          }
          Navigator.of(context).pop();
          showTopFloatingPill(
            context,
            message:
                'Imported ${savedTracks.length} songs into "${playlist.playlistTitle}"',
            icon: Icons.playlist_add_check_rounded,
          );
          return;
      }
    } on OnlineMusicException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _isBusy = false;
        _errorText = error.message;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _isBusy = false;
        _errorText = 'Could not resolve link: $error';
      });
    }
  }

  Future<void> _playResolvedTrack() async {
    final OnlineTrackResult? track = _resolvedTrack;
    if (track == null) {
      return;
    }
    final Track saved = await ref
        .read(libraryRepositoryProvider)
        .addOnlineTrack(
          cloudAccountId: widget.account.id,
          cloudType: widget.account.cloudType,
          track: track,
          inLibrary: true,
        );
    await triggerPlaylistBackupBestEffort(ref, widget.account.cloudType);
    final PlayableTrack playable = PlayableTrack.fromTrack(saved);
    await ref.read(playbackControllerProvider.notifier).playTracks(
      <PlayableTrack>[playable],
    );
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _favoriteResolvedTrack() async {
    final OnlineTrackResult? track = _resolvedTrack;
    if (track == null) {
      return;
    }
    final LibraryRepository libraryRepo = ref.read(libraryRepositoryProvider);
    final Track saved = await libraryRepo.addOnlineTrack(
      cloudAccountId: widget.account.id,
      cloudType: widget.account.cloudType,
      track: track,
      inLibrary: true,
    );
    if (!saved.isFavorite) {
      await libraryRepo.toggleFavorite(saved.id);
    }
    await triggerPlaylistBackupBestEffort(ref, widget.account.cloudType);
    if (!mounted) {
      return;
    }
    Navigator.of(context).pop();
    showTopFloatingPill(
      context,
      message: 'Added "${track.title}" to Favorites',
      icon: FluteIcons.heartFill,
    );
  }

  Future<void> _addResolvedTrackToPlaylist() async {
    final OnlineTrackResult? track = _resolvedTrack;
    if (track == null) {
      return;
    }
    final Track saved = await ref
        .read(libraryRepositoryProvider)
        .addOnlineTrack(
          cloudAccountId: widget.account.id,
          cloudType: widget.account.cloudType,
          track: track,
          inLibrary: true,
        );
    await triggerPlaylistBackupBestEffort(ref, widget.account.cloudType);
    if (!mounted) {
      return;
    }
    final NavigatorState navigator = Navigator.of(context);
    navigator.pop();
    await showAddToPlaylistSheet(
      navigator.context,
      ref,
      tracks: <Track>[saved],
      cloudType: widget.account.cloudType,
    );
  }

  @override
  Widget build(BuildContext context) {
    final OnlineTrackResult? preview = _resolvedTrack;
    return AlertDialog(
      backgroundColor: AuroraColors.frostedGlass,
      title: const Text('Paste Link'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Text(
            'Supports YouTube videos, YouTube playlists, and direct audio URLs (.mp3, .m4a, .aac, .ogg).',
            style: TextStyle(color: AuroraColors.mutedSlate, fontSize: 12),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _urlController,
            enabled: !_isBusy,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              hintText: 'https://...',
              suffixIcon: IconButton(
                tooltip: 'Paste from clipboard',
                icon: const Icon(Icons.content_paste_rounded, size: 18),
                onPressed: _isBusy ? null : _pasteFromClipboard,
              ),
            ),
          ),
          if (_isBusy) ...<Widget>[
            const SizedBox(height: 12),
            const LinearProgressIndicator(
              minHeight: 3,
              backgroundColor: AuroraColors.midnightInk,
              valueColor: AlwaysStoppedAnimation<Color>(
                AuroraColors.electricMintCyan,
              ),
            ),
          ],
          if (_errorText != null) ...<Widget>[
            const SizedBox(height: 10),
            Text(
              _errorText!,
              style: const TextStyle(
                color: AuroraColors.errorCoral,
                fontSize: 12,
              ),
            ),
          ],
          if (preview != null) ...<Widget>[
            const SizedBox(height: 12),
            AuroraGlassCard(
              borderRadius: 12,
              padding: const EdgeInsets.all(10),
              child: Row(
                children: <Widget>[
                  OnlineTrackArtwork(
                    artworkUrl: preview.artworkUrl,
                    size: 40,
                    borderRadius: 8,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          preview.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: AuroraColors.crispLight,
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          preview.searchSubtitle ?? preview.sourceLabel,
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
                ],
              ),
            ),
          ],
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _isBusy ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        if (preview == null)
          FilledButton(
            onPressed: _isBusy ? null : _resolveLink,
            child: const Text('Open Link'),
          )
        else ...<Widget>[
          TextButton(
            onPressed: _favoriteResolvedTrack,
            child: const Text('Favorite'),
          ),
          TextButton(
            onPressed: _addResolvedTrackToPlaylist,
            child: const Text('Add to Playlist'),
          ),
          FilledButton(
            onPressed: _playResolvedTrack,
            child: const Text('Play Now'),
          ),
        ],
      ],
    );
  }
}
