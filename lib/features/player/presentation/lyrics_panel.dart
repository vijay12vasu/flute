import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/flute_icons.dart';

import '../../../audio/audio_player_adapter.dart';
import '../../../audio/playable_track.dart';
import '../../../audio/playback_providers.dart';
import '../../../core/database/app_database.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/security/secure_storage_service.dart';
import '../../../core/services/native_device_features.dart';
import '../../../core/theme/artwork_accent_extractor.dart';
import '../../../core/theme/aurora_colors.dart';
import '../../../core/widgets/aurora_glass.dart';
import '../../../core/widgets/duration_formatter.dart';
import '../../../core/widgets/online_track_artwork.dart';
import '../../../core/widgets/top_floating_pill.dart';
import '../../../online_music/online_music.dart';

/// Builds a normalized per-song identifier (`title|artist`) for persisting
/// lyrics sync offsets cleanly across playback sessions and sources.
String lyricsSongSyncKey({required String title, String? artist}) {
  final String cleanTitle = LrclibLyricsService.sanitizeTitleForLyrics(
    title,
  ).toLowerCase();
  final String cleanArtist = LrclibLyricsService.sanitizeArtistForLyrics(
    artist,
  ).toLowerCase();
  return '$cleanTitle|$cleanArtist';
}

/// Formats a millisecond offset (e.g. `500`, `-1000`) cleanly for display.
String formatLyricsOffsetSeconds(int offsetMs) {
  if (offsetMs == 0) {
    return '0.0s';
  }
  final double seconds = offsetMs / 1000.0;
  final String sign = seconds > 0 ? '+' : '';
  return '$sign${seconds.toStringAsFixed(1)}s';
}

/// Resolves the effective duration in milliseconds for lyrics lookup so
/// missing (`<= 0`) or stale (`> 2s` diff from actual loaded audio) durations
/// trigger a clean single re-evaluation once the stream reports real duration.
int? resolveEffectiveLyricsDurationMs({
  required PlayableTrack track,
  required Duration? loadedDuration,
  required bool isCurrentTrack,
}) {
  final int? metaMs = (track.durationMs != null && track.durationMs! > 0)
      ? track.durationMs
      : null;
  final int? actualMs =
      (isCurrentTrack &&
          loadedDuration != null &&
          loadedDuration.inMilliseconds > 0)
      ? loadedDuration.inMilliseconds
      : null;
  if (actualMs == null) {
    return metaMs;
  }
  if (metaMs == null || (actualMs - metaMs).abs() > 2000) {
    return (actualMs / 1000).round() * 1000;
  }
  return metaMs;
}

/// Persists clamped per-song lyrics sync offsets (`-15.0s..+15.0s`) keyed by
/// normalized `title|artist` without requiring Drift schema changes.
class LyricsSyncOffsetController extends Notifier<Map<String, int>> {
  static const String _storageKey = 'flute_lyrics_sync_offsets_v1';
  static const int minOffsetMs = -15000;
  static const int maxOffsetMs = 15000;
  static const int _maxEntries = 200;

  @override
  Map<String, int> build() {
    final SecureStorageService storage = ref.watch(
      secureStorageServiceProvider,
    );
    Future<void>.microtask(() async {
      try {
        final String? raw = await storage.read(key: _storageKey);
        if (!ref.mounted || raw == null || raw.trim().isEmpty) {
          return;
        }
        final Object? decoded = jsonDecode(raw);
        if (decoded is! Map<String, dynamic>) {
          return;
        }
        final Map<String, int> hydrated = <String, int>{};
        for (final MapEntry<String, dynamic> entry in decoded.entries) {
          if (entry.value is num) {
            final int clamped = (entry.value as num).round().clamp(
              minOffsetMs,
              maxOffsetMs,
            );
            if (clamped != 0) {
              hydrated[entry.key] = clamped;
            }
          }
        }
        if (hydrated.isNotEmpty) {
          // Preserve any in-memory adjustments made prior to hydration.
          state = <String, int>{...hydrated, ...state};
        }
      } catch (_) {}
    });
    return <String, int>{};
  }

  /// Shifts [songKey]'s sync offset by [deltaMs], clamped to `-15.0s..+15.0s`.
  Future<void> nudge(String songKey, int deltaMs) async {
    final int current = state[songKey] ?? 0;
    final int next = (current + deltaMs).clamp(minOffsetMs, maxOffsetMs);
    if (next == current) {
      return;
    }
    await _setOffset(songKey, next);
  }

  /// Resets [songKey]'s sync offset to `0ms`.
  Future<void> reset(String songKey) => _setOffset(songKey, 0);

  Future<void> _setOffset(String songKey, int offsetMs) async {
    final Map<String, int> updated = Map<String, int>.from(state);
    updated.remove(songKey);
    if (offsetMs != 0) {
      updated[songKey] = offsetMs.clamp(minOffsetMs, maxOffsetMs);
    }
    while (updated.length > _maxEntries) {
      updated.remove(updated.keys.first);
    }
    state = Map<String, int>.unmodifiable(updated);
    try {
      await ref
          .read(secureStorageServiceProvider)
          .write(key: _storageKey, value: jsonEncode(updated));
    } catch (_) {}
  }
}

/// Provides persisted per-song lyrics sync offsets (`ms`) by song key.
final NotifierProvider<LyricsSyncOffsetController, Map<String, int>>
lyricsSyncOffsetProvider =
    NotifierProvider<LyricsSyncOffsetController, Map<String, int>>(
      LyricsSyncOffsetController.new,
    );

/// Immutable lookup key for [trackLyricsProvider].
typedef LyricsLookupKey = ({
  String title,
  String? artist,
  int? durationMs,
  String? sourceUrl,
  String? remoteId,
});

/// Fetches 5-layer synced/plain lyrics cached strictly in RAM.
final trackLyricsProvider = FutureProvider.autoDispose
    .family<TrackLyricsResult, LyricsLookupKey>((Ref ref, LyricsLookupKey key) {
      return ref
          .read(lrclibLyricsServiceProvider)
          .fetchLyrics(
            title: key.title,
            artist: key.artist,
            duration: key.durationMs == null
                ? null
                : Duration(milliseconds: key.durationMs!),
            sourceUrl: key.sourceUrl,
            remoteId: key.remoteId,
          );
    });

const List<({String code, String label})> _lyricsTranslationLanguages =
    <({String code, String label})>[
      (code: 'en', label: 'English'),
      (code: 'hi', label: 'Hindi'),
      (code: 'ta', label: 'Tamil'),
      (code: 'te', label: 'Telugu'),
      (code: 'es', label: 'Spanish'),
      (code: 'ja', label: 'Japanese'),
      (code: 'ko', label: 'Korean'),
    ];

/// Opens the true full-screen distraction-free **Cinematic Lyrics** view
/// above every dock and Mini-Player.
Future<void> openFullScreenCinematicLyrics(
  BuildContext context, {
  required PlayableTrack track,
}) {
  return Navigator.of(context, rootNavigator: true).push(
    PageRouteBuilder<void>(
      fullscreenDialog: true,
      transitionDuration: const Duration(milliseconds: 280),
      reverseTransitionDuration: const Duration(milliseconds: 220),
      pageBuilder: (_, _, _) =>
          FullScreenCinematicLyricsView(initialTrack: track),
      transitionsBuilder: (_, Animation<double> anim, _, Widget child) {
        final CurvedAnimation curved = CurvedAnimation(
          parent: anim,
          curve: Curves.easeOutCubic,
        );
        return FadeTransition(opacity: curved, child: child);
      },
    ),
  );
}

/// Interactive album-tinted **Peekable Lyrics Card** placed cleanly inside the
/// scrollable Now Playing below-the-fold area, displaying active + next lyric
/// lines and tapping into [FullScreenCinematicLyricsView].
class PeekableCinematicLyricsCard extends ConsumerStatefulWidget {
  /// Creates a [PeekableCinematicLyricsCard].
  const PeekableCinematicLyricsCard({
    super.key,
    required this.track,
    required this.accentColor,
    this.onTapExpand,
  });

  final PlayableTrack track;
  final Color accentColor;
  final VoidCallback? onTapExpand;

  @override
  ConsumerState<PeekableCinematicLyricsCard> createState() =>
      _PeekableCinematicLyricsCardState();
}

class _PeekableCinematicLyricsCardState
    extends ConsumerState<PeekableCinematicLyricsCard> {
  bool _showTranslation = false;
  bool _translating = false;
  List<String>? _translatedSynced;
  String? _loadedKey;

  Future<void> _toggleCardTranslation(TrackLyricsResult? result) async {
    if (result == null || !result.hasSynced) {
      return;
    }
    HapticFeedback.selectionClick();
    if (_showTranslation) {
      setState(() => _showTranslation = false);
      return;
    }
    final String targetLang = ref
        .read(playbackPreferencesProvider)
        .lyricsTranslationLang;
    final String trackKey = '${widget.track.remoteFileId}::$targetLang';
    if (_loadedKey == trackKey && _translatedSynced != null) {
      setState(() => _showTranslation = true);
      return;
    }
    final Track? dbTrack = widget.track.trackId > 0
        ? ref.read(trackByIdProvider(widget.track.trackId)).value
        : null;
    final List<String>? driftCached = LrclibLyricsService.decodeTranslatedCache(
      dbTrack?.translatedLyricsCacheJson,
      targetLang: targetLang,
    );
    if (driftCached != null &&
        driftCached.length == result.syncedLines.length) {
      setState(() {
        _loadedKey = trackKey;
        _translatedSynced = driftCached;
        _showTranslation = true;
      });
      return;
    }
    setState(() => _translating = true);
    try {
      final List<String> lines = result.syncedLines
          .map((e) => e.text)
          .toList(growable: false);
      final List<String> translated = await ref
          .read(lrclibLyricsServiceProvider)
          .translateOrRomanizeLines(lines, targetLang: targetLang);
      if (widget.track.trackId > 0) {
        unawaited(
          ref
              .read(libraryRepositoryProvider)
              .updateTrackTranslatedLyricsCache(
                trackId: widget.track.trackId,
                cacheJson: LrclibLyricsService.encodeTranslatedCache(
                  targetLang: targetLang,
                  lines: translated,
                ),
              ),
        );
      }
      if (mounted) {
        setState(() {
          _loadedKey = trackKey;
          _translatedSynced = translated;
          _translating = false;
          _showTranslation = true;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _translating = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = ref.watch(
      playbackControllerProvider.select(
        (s) => (track: s.currentTrack, duration: s.duration),
      ),
    );
    final bool isCurrentTrack =
        current.track?.remoteFileId == widget.track.remoteFileId &&
        current.track?.trackId == widget.track.trackId;
    final int? effectiveDurationMs = resolveEffectiveLyricsDurationMs(
      track: widget.track,
      loadedDuration: current.duration,
      isCurrentTrack: isCurrentTrack,
    );
    final AsyncValue<TrackLyricsResult> lyricsAsync = ref.watch(
      trackLyricsProvider((
        title: widget.track.title,
        artist: widget.track.artist,
        durationMs: effectiveDurationMs,
        sourceUrl: widget.track.sourceUrl,
        remoteId: widget.track.remoteFileId,
      )),
    );
    final TrackLyricsResult? resolvedResult = lyricsAsync.value;
    final List<String> cardSourceLines = resolvedResult == null
        ? const <String>[]
        : (resolvedResult.hasSynced
              ? resolvedResult.syncedLines
                    .map((e) => e.text)
                    .toList(growable: false)
              : (resolvedResult.plainLyrics?.split('\n') ?? const <String>[]));
    final bool showCardTranslate =
        (resolvedResult?.hasSynced ?? false) &&
        !LrclibLyricsService.isProbablyEnglish(cardSourceLines);

    return GestureDetector(
      onTap:
          widget.onTapExpand ??
          () => openFullScreenCinematicLyrics(context, track: widget.track),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: CustomPaint(
          foregroundPainter: AuroraSpecularBorderPainter(
            borderRadius: 20,
            strokeWidth: 1.0,
            topAlpha: 0.28,
            midAlpha: 0.08,
            bottomAlpha: 0.14,
            tintColor: widget.accentColor,
          ),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: <Color>[
                  widget.accentColor.withValues(alpha: 0.34),
                  (Color.lerp(
                            widget.accentColor,
                            AuroraColors.surfaceLevel1,
                            0.74,
                          ) ??
                          AuroraColors.surfaceLevel1)
                      .withValues(alpha: 0.88),
                ],
              ),
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: widget.accentColor.withValues(alpha: 0.20),
                  blurRadius: 18,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    const Text(
                      'Lyrics',
                      style: TextStyle(
                        color: AuroraColors.crispLight,
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.2,
                      ),
                    ),
                    const Spacer(),
                    if (showCardTranslate) ...<Widget>[
                      GestureDetector(
                        onTap: () => _toggleCardTranslation(resolvedResult),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: _showTranslation
                                ? AuroraColors.studioWhite
                                : Colors.black.withValues(alpha: 0.35),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: _translating
                              ? const SizedBox(
                                  width: 12,
                                  height: 12,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 1.6,
                                    color: Colors.white,
                                  ),
                                )
                              : Text(
                                  '文A',
                                  style: TextStyle(
                                    color: _showTranslation
                                        ? AuroraColors.midnightInk
                                        : AuroraColors.crispLight,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: AuroraColors.midnightInk.withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            'Expand',
                            style: TextStyle(
                              color: AuroraColors.crispLight,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          SizedBox(width: 4),
                          Icon(
                            FluteIcons.expand,
                            size: 12,
                            color: AuroraColors.crispLight,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                lyricsAsync.when(
                  loading: () => const Text(
                    'Loading synced lyrics...',
                    style: TextStyle(
                      color: AuroraColors.crispLight,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  error: (_, _) => const Text(
                    'Lyrics not available',
                    style: TextStyle(
                      color: AuroraColors.mutedSlate,
                      fontSize: 14,
                    ),
                  ),
                  data: (TrackLyricsResult result) {
                    if (!result.hasAnyLyrics) {
                      return const Text(
                        'Lyrics not available for this track',
                        style: TextStyle(
                          color: AuroraColors.mutedSlate,
                          fontSize: 14,
                        ),
                      );
                    }
                    if (!result.hasSynced) {
                      final List<String> lines = result.plainLyrics!
                          .split('\n')
                          .where((String l) => l.trim().isNotEmpty)
                          .take(2)
                          .toList(growable: false);
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          if (result.wasSyncedDowngraded) ...<Widget>[
                            const _UnsyncedLyricsPill(),
                            const SizedBox(height: 8),
                          ],
                          Text(
                            lines.join('\n'),
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: AuroraColors.crispLight,
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              height: 1.55,
                              fontFamilyFallback: _lyricFontFallback,
                            ),
                          ),
                        ],
                      );
                    }
                    return Consumer(
                      builder: (BuildContext context, WidgetRef ref, _) {
                        final Duration pos = ref.watch(
                          playbackControllerProvider.select((s) => s.position),
                        );
                        final String syncKey = lyricsSongSyncKey(
                          title: widget.track.title,
                          artist: widget.track.artist,
                        );
                        final int offsetMs = ref.watch(
                          lyricsSyncOffsetProvider.select(
                            (Map<String, int> map) => map[syncKey] ?? 0,
                          ),
                        );
                        final int adjustedMs =
                            (pos.inMilliseconds + offsetMs).clamp(
                              0,
                              0x7fffffff,
                            );
                        final int idx = result.activeLineIndexAt(
                          Duration(milliseconds: adjustedMs),
                        );
                        final int safeIdx = idx >= 0 ? idx : 0;
                        final String currentLine =
                            result.syncedLines[safeIdx].text;
                        final String? translatedLine =
                            (_showTranslation &&
                                _translatedSynced != null &&
                                safeIdx < _translatedSynced!.length)
                            ? _translatedSynced![safeIdx]
                            : null;
                        final String? nextLine =
                            (safeIdx + 1) < result.syncedLines.length
                            ? result.syncedLines[safeIdx + 1].text
                            : null;
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              currentLine,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: idx >= 0
                                    ? Colors.white
                                    : AuroraColors.crispLight.withValues(
                                        alpha: 0.66,
                                      ),
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                                height: 1.55,
                                fontFamilyFallback: _lyricFontFallback,
                              ),
                            ),
                            if (translatedLine != null &&
                                translatedLine.trim() !=
                                    currentLine.trim()) ...<Widget>[
                              const SizedBox(height: 3),
                              Text(
                                translatedLine,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.72),
                                  fontSize: 14,
                                  fontWeight: FontWeight.w500,
                                  height: 1.55,
                                  fontFamilyFallback: _lyricFontFallback,
                                ),
                              ),
                            ],
                            if (nextLine != null &&
                                translatedLine == null) ...<Widget>[
                              const SizedBox(height: 4),
                              Text(
                                nextLine,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: AuroraColors.crispLight.withValues(
                                    alpha: 0.52,
                                  ),
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  height: 1.55,
                                  fontFamilyFallback: _lyricFontFallback,
                                ),
                              ),
                            ],
                          ],
                        );
                      },
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Full-screen **Cinematic Lyrics View** melting into the album-art color mesh
/// with top/bottom [ShaderMask] fades, `24–26px` editorial typography, manual
/// scroll auto-pause + **"Resume sync"** pill, tap-to-seek, pulsing `•••`
/// instrumental break indicator, and minimal pinned transport controls.
class FullScreenCinematicLyricsView extends ConsumerStatefulWidget {
  /// Creates a [FullScreenCinematicLyricsView].
  const FullScreenCinematicLyricsView({super.key, this.initialTrack});

  final PlayableTrack? initialTrack;

  @override
  ConsumerState<FullScreenCinematicLyricsView> createState() =>
      _FullScreenCinematicLyricsViewState();
}

class _FullScreenCinematicLyricsViewState
    extends ConsumerState<FullScreenCinematicLyricsView> {
  final ScrollController _scrollController = ScrollController();
  DateTime? _manualScrollPausedUntil;
  Timer? _resumeSyncTimer;
  int _lastScrolledIndex = -1;
  String? _syncedTrackKeyForState;
  bool _isTranslated = false;
  bool _isTranslating = false;
  List<String>? _translatedLines;
  List<String>? _translatedPlainLines;
  String? _loadedTranslationLang;
  String? _customSearchTitle;
  String? _customSearchArtist;
  bool _showSyncControls = false;

  @override
  void initState() {
    super.initState();
    hideTopFloatingPill();
    unawaited(NativeDeviceFeatures.instance.setKeepScreenOn(true));
  }

  void _syncTrackResetIfNeeded(PlayableTrack? track) {
    if (track == null) {
      _syncedTrackKeyForState = null;
      _lastScrolledIndex = -1;
      _showSyncControls = false;
      return;
    }
    final String key =
        '${track.trackId}:${track.remoteFileId}:'
        '${track.sourceUrl}:${track.title}';
    if (_syncedTrackKeyForState == key) return;
    _syncedTrackKeyForState = key;
    _lastScrolledIndex = -1;
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
    _isTranslated = false;
    _translatedLines = null;
    _translatedPlainLines = null;
    _loadedTranslationLang = null;
    _customSearchTitle = null;
    _customSearchArtist = null;
    _showSyncControls = false;
  }

  Future<void> _editTitleAndRetry(PlayableTrack track) async {
    final TextEditingController titleCtrl = TextEditingController(
      text: _customSearchTitle ?? track.title,
    );
    final TextEditingController artistCtrl = TextEditingController(
      text: _customSearchArtist ?? (track.artist ?? ''),
    );
    final ({String title, String artist})? submitted =
        await showDialog<({String title, String artist})>(
          context: context,
          builder: (BuildContext dialogContext) {
            return AlertDialog(
              backgroundColor: AuroraColors.frostedGlassElevated,
              title: const Text('Edit Title to Retry Lyrics'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  TextField(
                    controller: titleCtrl,
                    decoration: const InputDecoration(labelText: 'Song Title'),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: artistCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Artist (Optional)',
                    ),
                  ),
                ],
              ),
              actions: <Widget>[
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () {
                    final String t = titleCtrl.text.trim();
                    if (t.isNotEmpty) {
                      Navigator.of(dialogContext)
                          .pop((title: t, artist: artistCtrl.text.trim()));
                    }
                  },
                  child: const Text('Retry'),
                ),
              ],
            );
          },
        );
    titleCtrl.dispose();
    artistCtrl.dispose();
    if (submitted != null && mounted) {
      setState(() {
        _customSearchTitle = submitted.title;
        _customSearchArtist = submitted.artist.isEmpty
            ? null
            : submitted.artist;
        _isTranslated = false;
        _translatedLines = null;
        _translatedPlainLines = null;
      });
    }
  }

  Future<void> _toggleTranslate(
    PlayableTrack track,
    TrackLyricsResult? lyrics, {
    String? overrideTargetLang,
  }) async {
    if (lyrics == null || !lyrics.hasAnyLyrics) {
      return;
    }
    HapticFeedback.selectionClick();
    final String targetLang =
        overrideTargetLang ??
        ref.read(playbackPreferencesProvider).lyricsTranslationLang;
    if (overrideTargetLang == null && _isTranslated) {
      setState(() => _isTranslated = false);
      return;
    }
    if (_loadedTranslationLang == targetLang &&
        (_translatedLines != null || _translatedPlainLines != null)) {
      setState(() => _isTranslated = true);
      return;
    }

    // Check Drift track translation cache first.
    final Track? dbTrack = track.trackId > 0
        ? ref.read(trackByIdProvider(track.trackId)).value
        : null;
    final List<String>? driftCached = LrclibLyricsService.decodeTranslatedCache(
      dbTrack?.translatedLyricsCacheJson,
      targetLang: targetLang,
    );
    if (driftCached != null && driftCached.isNotEmpty) {
      setState(() {
        _loadedTranslationLang = targetLang;
        _isTranslated = true;
        if (lyrics.hasSynced &&
            driftCached.length == lyrics.syncedLines.length) {
          _translatedLines = driftCached;
        } else {
          _translatedPlainLines = driftCached;
        }
      });
      return;
    }

    setState(() => _isTranslating = true);
    try {
      final List<String> source = lyrics.hasSynced
          ? lyrics.syncedLines.map((e) => e.text).toList(growable: false)
          : lyrics.plainLyrics!
                .split('\n')
                .where((String s) => s.trim().isNotEmpty)
                .toList(growable: false);
      final List<String> translated = await ref
          .read(lrclibLyricsServiceProvider)
          .translateOrRomanizeLines(source, targetLang: targetLang);
      if (track.trackId > 0) {
        unawaited(
          ref
              .read(libraryRepositoryProvider)
              .updateTrackTranslatedLyricsCache(
                trackId: track.trackId,
                cacheJson: LrclibLyricsService.encodeTranslatedCache(
                  targetLang: targetLang,
                  lines: translated,
                ),
              ),
        );
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _isTranslating = false;
        _isTranslated = true;
        _loadedTranslationLang = targetLang;
        if (lyrics.hasSynced) {
          _translatedLines = translated;
        } else {
          _translatedPlainLines = translated;
        }
      });
    } catch (_) {
      if (mounted) {
        setState(() => _isTranslating = false);
      }
    }
  }

  @override
  void dispose() {
    unawaited(NativeDeviceFeatures.instance.setKeepScreenOn(false));
    _resumeSyncTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  bool get _isAutoScrollPaused =>
      _manualScrollPausedUntil != null &&
      DateTime.now().isBefore(_manualScrollPausedUntil!);

  void _pauseAutoScrollTemporarily() {
    _manualScrollPausedUntil = DateTime.now().add(const Duration(seconds: 4));
    _resumeSyncTimer?.cancel();
    _resumeSyncTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) {
        setState(() {
          _manualScrollPausedUntil = null;
        });
      }
    });
    if (mounted) {
      setState(() {});
    }
  }

  void _resumeAutoScrollNow() {
    _resumeSyncTimer?.cancel();
    _lastScrolledIndex = -1;
    setState(() {
      _manualScrollPausedUntil = null;
    });
  }

  void _autoScrollToIndex(int activeIndex, int totalCount) {
    if (_isAutoScrollPaused ||
        activeIndex < 0 ||
        activeIndex == _lastScrolledIndex ||
        !_scrollController.hasClients ||
        totalCount <= 1) {
      return;
    }
    _lastScrolledIndex = activeIndex;
    final double maxExtent = _scrollController.position.maxScrollExtent;
    if (maxExtent <= 0) {
      return;
    }
    final double target = ((activeIndex / (totalCount - 1)) * maxExtent).clamp(
      0.0,
      maxExtent,
    );
    _scrollController.animateTo(
      target,
      duration: const Duration(milliseconds: 340),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = ref.watch(
      playbackControllerProvider.select(
        (s) => (
          track: s.currentTrack,
          duration: s.duration,
          isPlaying: s.isPlaying,
          processingState: s.processingState,
        ),
      ),
    );
    final PlayableTrack? track = snapshot.track ?? widget.initialTrack;
    _syncTrackResetIfNeeded(track);
    final bool isCurrentTrack =
        track != null &&
        snapshot.track?.trackId == track.trackId &&
        snapshot.track?.remoteFileId == track.remoteFileId;
    final int? effectiveDurationMs = track == null
        ? null
        : resolveEffectiveLyricsDurationMs(
            track: track,
            loadedDuration: snapshot.duration,
            isCurrentTrack: isCurrentTrack,
          );
    final String songKey = track == null
        ? ''
        : lyricsSongSyncKey(
            title: _customSearchTitle ?? track.title,
            artist: _customSearchArtist ?? track.artist,
          );
    final int syncOffsetMs = track == null
        ? 0
        : ref.watch(
            lyricsSyncOffsetProvider.select(
              (Map<String, int> map) => map[songKey] ?? 0,
            ),
          );
    final TrackLyricsResult? resolvedLyrics = track == null
        ? null
        : ref
              .watch(
                trackLyricsProvider((
                  title: _customSearchTitle ?? track.title,
                  artist: _customSearchArtist ?? track.artist,
                  durationMs: effectiveDurationMs,
                  sourceUrl: track.sourceUrl,
                  remoteId: track.remoteFileId,
                )),
              )
              .value;
    final String selectedLang = ref.watch(
      playbackPreferencesProvider.select((p) => p.lyricsTranslationLang),
    );
    final Color accent =
        ref.watch(artworkAccentColorProvider(track?.artworkUrl)).value ??
        AuroraColors.studioWhite;
    final EdgeInsets safePadding = MediaQuery.paddingOf(context);
    final bool isBusy =
        snapshot.processingState == FluteProcessingState.loading ||
        snapshot.processingState == FluteProcessingState.buffering;
    final List<String> fullSourceLines = resolvedLyrics == null
        ? const <String>[]
        : (resolvedLyrics.hasSynced
              ? resolvedLyrics.syncedLines
                    .map((e) => e.text)
                    .toList(growable: false)
              : (resolvedLyrics.plainLyrics?.split('\n') ?? const <String>[]));
    final bool showTranslateButton =
        (resolvedLyrics?.hasAnyLyrics ?? false) &&
        !LrclibLyricsService.isProbablyEnglish(fullSourceLines);

    return Scaffold(
      resizeToAvoidBottomInset: false,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          // Rich Blurred Cover Art Atmosphere covering 100% of screen edge-to-edge
          if (track?.artworkUrl?.trim().isNotEmpty == true)
            Positioned.fill(
              child: RepaintBoundary(
                child: ImageFiltered(
                  imageFilter: ui.ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                  child: Opacity(
                    opacity: 0.34,
                    child: OnlineTrackArtwork(
                      artworkUrl: track!.artworkUrl,
                      size: 512,
                      borderRadius: 0,
                      cacheSize: 48,
                    ),
                  ),
                ),
              ),
            ),
          Positioned.fill(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 520),
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0, -0.25),
                  radius: 1.45,
                  colors: <Color>[
                    accent.withValues(alpha: 0.42),
                    accent.withValues(alpha: 0.14),
                    const Color(0xFF06080E).withValues(alpha: 0.94),
                  ],
                  stops: const <double>[0.0, 0.52, 1.0],
                ),
              ),
            ),
          ),

          // 100% Edge-to-Edge Lyrics Body
          Positioned.fill(
            child: track == null
                ? const Center(
                    child: Text(
                      'Play a song to view lyrics.',
                      style: TextStyle(color: AuroraColors.mutedSlate),
                    ),
                  )
                : _buildLyricsContent(
                    context,
                    track,
                    accent,
                    safePadding,
                    effectiveDurationMs,
                    songKey,
                    syncOffsetMs,
                  ),
          ),

          // Minimal Top-Left Close Button
          Positioned(
            top: safePadding.top + 8,
            left: 14,
            child: AuroraIconCapsule(
              tooltip: 'Close Lyrics',
              icon: FluteIcons.chevronDown,
              iconColor: Colors.white,
              size: 42,
              iconSize: 28,
              onPressed: () => Navigator.of(context).pop(),
            ),
          ),

          // Top-Right Monochrome Sync & Optional Translation Pills
          if (track != null &&
              ((resolvedLyrics?.hasSynced ?? false) || showTranslateButton))
            Positioned(
              top: safePadding.top + 12,
              right: 14,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.sizeOf(context).width - 76,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    if (resolvedLyrics?.hasSynced ?? false)
                      Material(
                        key: const ValueKey<String>('lyrics-sync-toggle'),
                        color: (_showSyncControls || syncOffsetMs != 0)
                            ? AuroraColors.studioWhite
                            : Colors.black.withValues(alpha: 0.35),
                        borderRadius: BorderRadius.circular(999),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(999),
                          onTap: () {
                            HapticFeedback.selectionClick();
                            setState(
                              () => _showSyncControls = !_showSyncControls,
                            );
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 7,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Icon(
                                  Icons.tune_rounded,
                                  size: 13.5,
                                  color: (_showSyncControls || syncOffsetMs != 0)
                                      ? AuroraColors.midnightInk
                                      : Colors.white,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  syncOffsetMs == 0
                                      ? 'Sync'
                                      : 'Sync ${formatLyricsOffsetSeconds(syncOffsetMs)}',
                                  style: TextStyle(
                                    color:
                                        (_showSyncControls || syncOffsetMs != 0)
                                        ? AuroraColors.midnightInk
                                        : Colors.white,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 12,
                                    fontFeatures: tabularNumericFeatures,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    if ((resolvedLyrics?.hasSynced ?? false) &&
                        showTranslateButton)
                      const SizedBox(width: 8),
                    if (showTranslateButton)
                      Material(
                        color: _isTranslated
                            ? AuroraColors.studioWhite
                            : Colors.black.withValues(alpha: 0.35),
                        borderRadius: BorderRadius.circular(999),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(999),
                          onTap: () => _toggleTranslate(track, resolvedLyrics),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 7,
                            ),
                            child: _isTranslating
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      Text(
                                        '文A',
                                        style: TextStyle(
                                          color: _isTranslated
                                              ? AuroraColors.midnightInk
                                              : Colors.white,
                                          fontWeight: FontWeight.w800,
                                          fontSize: 12.5,
                                        ),
                                      ),
                                      if (_isTranslated) ...<Widget>[
                                        const SizedBox(width: 5),
                                        PopupMenuButton<String>(
                                          tooltip: 'Translation Language',
                                          padding: EdgeInsets.zero,
                                          color:
                                              AuroraColors.frostedGlassElevated,
                                          onSelected: (String code) async {
                                            await ref
                                                .read(
                                                  playbackPreferencesProvider
                                                      .notifier,
                                                )
                                                .setLyricsTranslationLang(code);
                                            if (mounted) {
                                              await _toggleTranslate(
                                                track,
                                                resolvedLyrics,
                                                overrideTargetLang: code,
                                              );
                                            }
                                          },
                                          itemBuilder: (_) =>
                                              _lyricsTranslationLanguages
                                                  .map(
                                                    (lang) =>
                                                        PopupMenuItem<String>(
                                                          value: lang.code,
                                                          child: Row(
                                                            children: <Widget>[
                                                              Icon(
                                                                selectedLang ==
                                                                        lang
                                                                            .code
                                                                    ? FluteIcons
                                                                          .done
                                                                    : FluteIcons
                                                                          .circle,
                                                                size: 15,
                                                                color:
                                                                    selectedLang ==
                                                                        lang
                                                                            .code
                                                                    ? AuroraColors
                                                                          .statusEmerald
                                                                    : Colors
                                                                          .transparent,
                                                              ),
                                                              const SizedBox(
                                                                width: 8,
                                                              ),
                                                              Text(lang.label),
                                                            ],
                                                          ),
                                                        ),
                                                  )
                                                  .toList(growable: false),
                                          child: Text(
                                            selectedLang.toUpperCase(),
                                            style: const TextStyle(
                                              color: AuroraColors.midnightInk,
                                              fontWeight: FontWeight.w800,
                                              fontSize: 11,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),

          // Compact Floating Sync Offset Nudge Bar (`-0.5s` / `+0.5s` / `Reset`)
          if (track != null &&
              _showSyncControls &&
              (resolvedLyrics?.hasSynced ?? false))
            Positioned(
              top: safePadding.top + 56,
              left: 16,
              right: 16,
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Container(
                    key: const ValueKey<String>('lyrics-sync-nudge-bar'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.72),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.16),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        _SyncNudgeAction(
                          label: '-0.5s',
                          enabled:
                              syncOffsetMs >
                              LyricsSyncOffsetController.minOffsetMs,
                          onTap: () {
                            HapticFeedback.selectionClick();
                            unawaited(
                              ref
                                  .read(lyricsSyncOffsetProvider.notifier)
                                  .nudge(songKey, -500),
                            );
                          },
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          child: Text(
                            formatLyricsOffsetSeconds(syncOffsetMs),
                            key: const ValueKey<String>(
                              'lyrics-sync-offset-label',
                            ),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              fontFeatures: tabularNumericFeatures,
                            ),
                          ),
                        ),
                        _SyncNudgeAction(
                          label: '+0.5s',
                          enabled:
                              syncOffsetMs <
                              LyricsSyncOffsetController.maxOffsetMs,
                          onTap: () {
                            HapticFeedback.selectionClick();
                            unawaited(
                              ref
                                  .read(lyricsSyncOffsetProvider.notifier)
                                  .nudge(songKey, 500),
                            );
                          },
                        ),
                        Container(
                          width: 1,
                          height: 16,
                          margin: const EdgeInsets.symmetric(horizontal: 6),
                          color: Colors.white.withValues(alpha: 0.18),
                        ),
                        _SyncNudgeAction(
                          label: 'Reset',
                          enabled: syncOffsetMs != 0,
                          onTap: () {
                            HapticFeedback.selectionClick();
                            unawaited(
                              ref
                                  .read(lyricsSyncOffsetProvider.notifier)
                                  .reset(songKey),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),

          // Centered Bottom Translucent Play/Pause Pill + Minimal Song Progress Line
          if (track != null)
            Positioned(
              left: 24,
              right: 24,
              bottom: safePadding.bottom + 12,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Center(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: BackdropFilter(
                        filter: ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                        child: Material(
                          color: Colors.white.withValues(alpha: 0.16),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(999),
                            side: BorderSide(
                              color: Colors.white.withValues(alpha: 0.24),
                            ),
                          ),
                          child: SizedBox(
                            width: 52,
                            height: 52,
                            child: IconButton(
                              tooltip: snapshot.isPlaying ? 'Pause' : 'Play',
                              onPressed: () {
                                HapticFeedback.selectionClick();
                                ref
                                    .read(playbackControllerProvider.notifier)
                                    .togglePlayPause();
                              },
                              icon: isBusy
                                  ? const SizedBox(
                                      width: 20,
                                      height: 20,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2.2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : MorphingPlayPauseIcon(
                                      isPlaying: snapshot.isPlaying,
                                      size: 28,
                                      color: Colors.white,
                                    ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  _FullScreenLyricsProgressLine(accent: accent),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildLyricsContent(
    BuildContext context,
    PlayableTrack track,
    Color accent,
    EdgeInsets safePadding,
    int? effectiveDurationMs,
    String songKey,
    int syncOffsetMs,
  ) {
    final AsyncValue<TrackLyricsResult> lyricsAsync = ref.watch(
      trackLyricsProvider((
        title: _customSearchTitle ?? track.title,
        artist: _customSearchArtist ?? track.artist,
        durationMs: effectiveDurationMs,
        sourceUrl: track.sourceUrl,
        remoteId: track.remoteFileId,
      )),
    );
    final double topInset = safePadding.top + (_showSyncControls ? 104 : 68);
    final double bottomInset = safePadding.bottom + 124;

    return lyricsAsync.when(
      loading: () => Center(child: CircularProgressIndicator(color: accent)),
      error: (_, _) =>
          _UnavailableLyricsView(onEditTitle: () => _editTitleAndRetry(track)),
      data: (TrackLyricsResult lyrics) {
        if (!lyrics.hasAnyLyrics) {
          return _UnavailableLyricsView(
            onEditTitle: () => _editTitleAndRetry(track),
          );
        }
        if (!lyrics.hasSynced) {
          final List<String> plainSourceLines = lyrics.plainLyrics!
              .split('\n')
              .where((String s) => s.trim().isNotEmpty)
              .toList(growable: false);
          return Column(
            children: <Widget>[
              if (lyrics.wasSyncedDowngraded)
                const Padding(
                  padding: EdgeInsets.only(top: 10),
                  child: _UnsyncedLyricsPill(),
                ),
              Expanded(
                child: ShaderMask(
                  shaderCallback: (Rect bounds) {
                    return const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: <Color>[
                        Colors.transparent,
                        Colors.white,
                        Colors.white,
                        Colors.transparent,
                      ],
                      stops: <double>[0.0, 0.10, 0.86, 1.0],
                    ).createShader(bounds);
                  },
                  blendMode: BlendMode.dstIn,
                  child: ListView.builder(
                    padding: EdgeInsets.fromLTRB(24, topInset, 24, bottomInset),
                    itemCount: plainSourceLines.length,
                    itemBuilder: (_, int i) {
                      final String orig = plainSourceLines[i];
                      final String? trans =
                          (_isTranslated &&
                              _translatedPlainLines != null &&
                              i < _translatedPlainLines!.length)
                          ? _translatedPlainLines![i]
                          : null;
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              orig,
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: _isTranslated ? 21 : 22,
                                fontWeight: FontWeight.w700,
                                height: 1.55,
                                fontFamilyFallback: _lyricFontFallback,
                              ),
                            ),
                            if (trans != null &&
                                trans.trim().isNotEmpty) ...<Widget>[
                              const SizedBox(height: 4),
                              Text(
                                trans,
                                style: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.45),
                                  fontSize: 15,
                                  fontWeight: FontWeight.w500,
                                  height: 1.55,
                                  fontFamilyFallback: _lyricFontFallback,
                                ),
                              ),
                            ],
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ),
            ],
          );
        }

        return Consumer(
          builder: (BuildContext context, WidgetRef ref, _) {
            final Duration position = ref.watch(
              playbackControllerProvider.select((s) => s.position),
            );
            final int adjustedMs = (position.inMilliseconds + syncOffsetMs)
                .clamp(0, 0x7fffffff);
            final Duration adjustedPosition = Duration(
              milliseconds: adjustedMs,
            );
            final int activeIndex = lyrics.activeLineIndexAt(adjustedPosition);
            if (activeIndex >= 0 &&
                !_isAutoScrollPaused &&
                activeIndex != _lastScrolledIndex) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) {
                  _autoScrollToIndex(activeIndex, lyrics.syncedLines.length);
                }
              });
            }

            final bool showIntroDots =
                activeIndex == -1 &&
                lyrics.syncedLines.isNotEmpty &&
                lyrics.syncedLines.first.timestamp > const Duration(seconds: 3);
            final bool showMidBreakDots =
                activeIndex >= 0 &&
                activeIndex + 1 < lyrics.syncedLines.length &&
                (lyrics.syncedLines[activeIndex + 1].timestamp -
                        lyrics.syncedLines[activeIndex].timestamp) >
                    const Duration(seconds: 6) &&
                (adjustedPosition - lyrics.syncedLines[activeIndex].timestamp) >
                    const Duration(seconds: 3);

            return Stack(
              children: <Widget>[
                ShaderMask(
                  shaderCallback: (Rect bounds) {
                    return const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: <Color>[
                        Colors.transparent,
                        Colors.white,
                        Colors.white,
                        Colors.transparent,
                      ],
                      stops: <double>[0.0, 0.10, 0.86, 1.0],
                    ).createShader(bounds);
                  },
                  blendMode: BlendMode.dstIn,
                  child: NotificationListener<ScrollNotification>(
                    onNotification: (ScrollNotification notification) {
                      if (notification is ScrollStartNotification &&
                          notification.dragDetails != null) {
                        _pauseAutoScrollTemporarily();
                      }
                      return false;
                    },
                    child: ListView.builder(
                      controller: _scrollController,
                      physics: const AlwaysScrollableScrollPhysics(
                        parent: BouncingScrollPhysics(),
                      ),
                      padding: EdgeInsets.fromLTRB(
                        24,
                        topInset,
                        24,
                        bottomInset,
                      ),
                      itemCount:
                          lyrics.syncedLines.length + (showIntroDots ? 1 : 0),
                      itemBuilder: (BuildContext context, int rawIdx) {
                        if (showIntroDots && rawIdx == 0) {
                          return const Padding(
                            padding: EdgeInsets.only(bottom: 18),
                            child: _InstrumentalDotsPulse(color: Colors.white),
                          );
                        }
                        final int index = showIntroDots ? rawIdx - 1 : rawIdx;
                        final SyncedLyricLine line = lyrics.syncedLines[index];
                        final bool isActive = index == activeIndex;
                        final bool isPast =
                            activeIndex >= 0 && index < activeIndex;
                        final Color textColor = isActive
                            ? Colors.white
                            : (isPast
                                  ? Colors.white.withValues(alpha: 0.22)
                                  : Colors.white.withValues(alpha: 0.48));
                        final String? translatedLine =
                            (_isTranslated &&
                                _translatedLines != null &&
                                index < _translatedLines!.length)
                            ? _translatedLines![index]
                            : null;
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            InkWell(
                              borderRadius: BorderRadius.circular(12),
                              onTap: () {
                                HapticFeedback.selectionClick();
                                _resumeAutoScrollNow();
                                final int rawTargetMs =
                                    line.timestamp.inMilliseconds - syncOffsetMs;
                                final int maxSeekMs =
                                    (effectiveDurationMs != null &&
                                            effectiveDurationMs > 0)
                                    ? effectiveDurationMs
                                    : 0x7fffffff;
                                ref
                                    .read(playbackControllerProvider.notifier)
                                    .seek(
                                      Duration(
                                        milliseconds: rawTargetMs.clamp(
                                          0,
                                          maxSeekMs,
                                        ),
                                      ),
                                    );
                              },
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 14,
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    AnimatedDefaultTextStyle(
                                      duration: const Duration(
                                        milliseconds: 220,
                                      ),
                                      curve: Curves.easeOutCubic,
                                      style: TextStyle(
                                        color: textColor,
                                        fontSize: isActive
                                            ? (_isTranslated ? 25 : 27)
                                            : (_isTranslated ? 20 : 22),
                                        fontWeight: FontWeight.w700,
                                        height: 1.55,
                                        letterSpacing: -0.35,
                                        fontFamilyFallback: _lyricFontFallback,
                                      ),
                                      child: AnimatedScale(
                                        duration: const Duration(
                                          milliseconds: 220,
                                        ),
                                        scale: isActive ? 1.03 : 1.0,
                                        alignment: Alignment.centerLeft,
                                        child: Text(line.text),
                                      ),
                                    ),
                                    if (translatedLine != null &&
                                        translatedLine
                                            .trim()
                                            .isNotEmpty) ...<Widget>[
                                      const SizedBox(height: 4),
                                      AnimatedDefaultTextStyle(
                                        duration: const Duration(
                                          milliseconds: 220,
                                        ),
                                        curve: Curves.easeOutCubic,
                                        style: TextStyle(
                                          color: Colors.white.withValues(
                                            alpha: isActive ? 0.50 : 0.28,
                                          ),
                                          fontSize: 15,
                                          fontWeight: FontWeight.w500,
                                          height: 1.55,
                                          fontFamilyFallback:
                                              _lyricFontFallback,
                                        ),
                                        child: Text(translatedLine),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                            if (isActive && showMidBreakDots)
                              const Padding(
                                padding: EdgeInsets.only(top: 6, bottom: 14),
                                child: _InstrumentalDotsPulse(
                                  color: Colors.white,
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
                if (_isAutoScrollPaused)
                  Positioned(
                    bottom: safePadding.bottom + 114,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: AuroraGlassPill(
                        icon: FluteIcons.info,
                        label: 'Resume sync',
                        accentColor: Colors.white,
                        onTap: _resumeAutoScrollNow,
                      ),
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }
}

class _FullScreenLyricsProgressLine extends ConsumerWidget {
  const _FullScreenLyricsProgressLine({required this.accent});

  final Color accent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final slice = ref.watch(
      playbackControllerProvider.select(
        (s) => (
          position: s.position,
          duration: s.duration,
          fallbackDurationMs: s.currentTrack?.durationMs,
        ),
      ),
    );
    final Duration total =
        slice.duration ??
        (slice.fallbackDurationMs != null
            ? Duration(milliseconds: slice.fallbackDurationMs!)
            : Duration.zero);
    final int totalMs = total.inMilliseconds;
    final int posMs = slice.position.inMilliseconds.clamp(
      0,
      totalMs > 0 ? totalMs : 0x7fffffff,
    );
    final double progress = totalMs > 0
        ? (posMs / totalMs).clamp(0.0, 1.0)
        : 0.0;
    final Duration remaining = totalMs > posMs
        ? Duration(milliseconds: totalMs - posMs)
        : Duration.zero;

    return Row(
      key: const ValueKey<String>('lyrics-song-progress-line'),
      children: <Widget>[
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 2.5,
              backgroundColor: Colors.white.withValues(alpha: 0.16),
              valueColor: AlwaysStoppedAnimation<Color>(
                Color.lerp(Colors.white, accent, 0.25) ?? Colors.white,
              ),
            ),
          ),
        ),
        const SizedBox(width: 10),
        Text(
          '-${formatTrackDuration(remaining)}',
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.65),
            fontSize: 11,
            fontWeight: FontWeight.w600,
            fontFeatures: tabularNumericFeatures,
          ),
        ),
      ],
    );
  }
}

const List<String> _lyricFontFallback = <String>[
  'Noto Sans Tamil',
  'Noto Sans Devanagari',
  'Noto Sans Telugu',
  'Noto Sans Malayalam',
  'Noto Sans Kannada',
  'Noto Sans',
  'Roboto',
  'sans-serif',
];

class _InstrumentalDotsPulse extends StatefulWidget {
  const _InstrumentalDotsPulse({required this.color});

  final Color color;

  @override
  State<_InstrumentalDotsPulse> createState() => _InstrumentalDotsPulseState();
}

class _InstrumentalDotsPulseState extends State<_InstrumentalDotsPulse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (_, _) {
        final double t = _controller.value;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: List<Widget>.generate(3, (int i) {
            final double phase = (t - i * 0.18).clamp(0.0, 1.0);
            final double opacity =
                0.35 + 0.65 * (0.5 + 0.5 * ((phase * 3.14159 * 2).abs()));
            return Container(
              width: 9,
              height: 9,
              margin: const EdgeInsets.only(right: 7),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: widget.color.withValues(alpha: opacity.clamp(0.3, 1.0)),
              ),
            );
          }),
        );
      },
    );
  }
}

/// Interactive embedded synced lyrics view kept cleanly for compatibility inside
/// [NowPlayingScreen] below-the-fold expansion or tests.
class SyncedLyricsPanel extends ConsumerStatefulWidget {
  /// Creates a [SyncedLyricsPanel].
  const SyncedLyricsPanel({
    super.key,
    required this.track,
    required this.height,
    this.accentColor = AuroraColors.studioWhite,
  });

  final PlayableTrack? track;
  final double height;
  final Color accentColor;

  @override
  ConsumerState<SyncedLyricsPanel> createState() => _SyncedLyricsPanelState();
}

class _SyncedLyricsPanelState extends ConsumerState<SyncedLyricsPanel> {
  final ScrollController _scrollController = ScrollController();
  DateTime? _manualPausedUntil;
  Timer? _resumeTimer;
  int _lastScrolledIndex = -1;

  @override
  void dispose() {
    _resumeTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant SyncedLyricsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.track?.remoteFileId != widget.track?.remoteFileId ||
        oldWidget.track?.title != widget.track?.title) {
      _lastScrolledIndex = -1;
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
    }
  }

  bool get _isPaused =>
      _manualPausedUntil != null &&
      DateTime.now().isBefore(_manualPausedUntil!);

  void _pauseTemporarily() {
    _manualPausedUntil = DateTime.now().add(const Duration(seconds: 4));
    _resumeTimer?.cancel();
    _resumeTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) {
        setState(() => _manualPausedUntil = null);
      }
    });
  }

  void _autoScrollToIndex(int activeIndex, int totalCount) {
    if (_isPaused ||
        activeIndex < 0 ||
        activeIndex == _lastScrolledIndex ||
        !_scrollController.hasClients ||
        totalCount <= 1) {
      return;
    }
    _lastScrolledIndex = activeIndex;
    final double maxExtent = _scrollController.position.maxScrollExtent;
    if (maxExtent <= 0) {
      return;
    }
    final double targetOffset = ((activeIndex / (totalCount - 1)) * maxExtent)
        .clamp(0.0, maxExtent);
    _scrollController.animateTo(
      targetOffset,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final PlayableTrack? track = widget.track;
    if (track == null) {
      return _wrapContainer(
        const Center(
          child: Text(
            'Play a song to view lyrics.',
            style: TextStyle(color: AuroraColors.mutedSlate),
          ),
        ),
      );
    }

    final current = ref.watch(
      playbackControllerProvider.select(
        (s) => (track: s.currentTrack, duration: s.duration),
      ),
    );
    final bool isCurrentTrack =
        current.track?.trackId == track.trackId &&
        current.track?.remoteFileId == track.remoteFileId;
    final int? effectiveDurationMs = resolveEffectiveLyricsDurationMs(
      track: track,
      loadedDuration: current.duration,
      isCurrentTrack: isCurrentTrack,
    );
    final AsyncValue<TrackLyricsResult> lyricsAsync = ref.watch(
      trackLyricsProvider((
        title: track.title,
        artist: track.artist,
        durationMs: effectiveDurationMs,
        sourceUrl: track.sourceUrl,
        remoteId: track.remoteFileId,
      )),
    );

    return _wrapContainer(
      lyricsAsync.when(
        loading: () => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              CircularProgressIndicator(color: widget.accentColor),
              const SizedBox(height: 12),
              const Text(
                'Searching synced lyrics...',
                style: TextStyle(color: AuroraColors.mutedSlate, fontSize: 12),
              ),
            ],
          ),
        ),
        error: (_, _) => const _UnavailableLyricsView(),
        data: (TrackLyricsResult lyrics) {
          if (!lyrics.hasAnyLyrics) {
            return const _UnavailableLyricsView();
          }

          if (!lyrics.hasSynced) {
            return Column(
              children: <Widget>[
                if (lyrics.wasSyncedDowngraded)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: _UnsyncedLyricsPill(),
                  ),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                    child: Text(
                      lyrics.plainLyrics!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: AuroraColors.crispLight,
                        fontSize: 15,
                        height: 1.55,
                      ),
                    ),
                  ),
                ),
              ],
            );
          }

          return Consumer(
            builder: (BuildContext context, WidgetRef ref, _) {
              final Duration position = ref.watch(
                playbackControllerProvider.select((s) => s.position),
              );
              final String syncKey = lyricsSongSyncKey(
                title: track.title,
                artist: track.artist,
              );
              final int offsetMs = ref.watch(
                lyricsSyncOffsetProvider.select(
                  (Map<String, int> map) => map[syncKey] ?? 0,
                ),
              );
              final int adjustedMs = (position.inMilliseconds + offsetMs).clamp(
                0,
                0x7fffffff,
              );
              final int activeIndex = lyrics.activeLineIndexAt(
                Duration(milliseconds: adjustedMs),
              );
              if (activeIndex >= 0 &&
                  !_isPaused &&
                  activeIndex != _lastScrolledIndex) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) {
                    _autoScrollToIndex(activeIndex, lyrics.syncedLines.length);
                  }
                });
              }

              return ShaderMask(
                shaderCallback: (Rect bounds) {
                  return const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: <Color>[
                      Colors.transparent,
                      Colors.white,
                      Colors.white,
                      Colors.transparent,
                    ],
                    stops: <double>[0.0, 0.08, 0.90, 1.0],
                  ).createShader(bounds);
                },
                blendMode: BlendMode.dstIn,
                child: NotificationListener<ScrollNotification>(
                  onNotification: (ScrollNotification notification) {
                    if (notification is ScrollStartNotification &&
                        notification.dragDetails != null) {
                      _pauseTemporarily();
                    }
                    return false;
                  },
                  child: ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 16,
                    ),
                    itemCount: lyrics.syncedLines.length,
                    itemBuilder: (BuildContext context, int index) {
                      final SyncedLyricLine line = lyrics.syncedLines[index];
                      final bool isActive = index == activeIndex;
                      final bool isPast =
                          activeIndex >= 0 && index < activeIndex;
                      return InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () {
                          HapticFeedback.selectionClick();
                          _manualPausedUntil = null;
                          final int rawTargetMs =
                              line.timestamp.inMilliseconds - offsetMs;
                          ref
                              .read(playbackControllerProvider.notifier)
                              .seek(
                                Duration(
                                  milliseconds: rawTargetMs.clamp(0, 0x7fffffff),
                                ),
                              );
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 8,
                          ),
                          child: Row(
                            children: <Widget>[
                              Text(
                                formatTrackDuration(line.timestamp),
                                style: TextStyle(
                                  color: isActive
                                      ? Colors.white
                                      : AuroraColors.mutedSlate.withValues(
                                          alpha: 0.6,
                                        ),
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: tabularNumericFeatures,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  line.text,
                                  style: TextStyle(
                                    color: isActive
                                        ? Colors.white
                                        : (isPast
                                              ? AuroraColors.crispLight
                                                    .withValues(alpha: 0.25)
                                              : AuroraColors.crispLight
                                                    .withValues(alpha: 0.55)),
                                    fontWeight: FontWeight.w700,
                                    fontSize: isActive ? 17 : 15,
                                    height: 1.55,
                                    fontFamilyFallback: _lyricFontFallback,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget _wrapContainer(Widget child) {
    return SizedBox(
      height: widget.height,
      width: double.infinity,
      child: AuroraGlassCard(
        borderRadius: 20,
        padding: EdgeInsets.zero,
        highlighted: true,
        child: child,
      ),
    );
  }
}

class _SyncNudgeAction extends StatelessWidget {
  const _SyncNudgeAction({
    required this.label,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: enabled ? onTap : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        child: Text(
          label,
          style: TextStyle(
            color: enabled
                ? Colors.white
                : Colors.white.withValues(alpha: 0.34),
            fontSize: 12,
            fontWeight: FontWeight.w600,
            fontFeatures: tabularNumericFeatures,
          ),
        ),
      ),
    );
  }
}

class _UnsyncedLyricsPill extends StatelessWidget {
  const _UnsyncedLyricsPill();

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: Colors.white.withValues(alpha: .10),
      borderRadius: BorderRadius.circular(99),
      border: Border.all(color: Colors.white.withValues(alpha: .18)),
    ),
    child: const Padding(
      padding: EdgeInsets.symmetric(horizontal: 11, vertical: 6),
      child: Text(
        'Unsynced lyrics',
        style: TextStyle(
          color: AuroraColors.crispLight,
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: .2,
        ),
      ),
    ),
  );
}

class _UnavailableLyricsView extends StatelessWidget {
  const _UnavailableLyricsView({this.onEditTitle});

  final VoidCallback? onEditTitle;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(
              FluteIcons.lyrics,
              size: 34,
              color: AuroraColors.mutedSlate,
            ),
            const SizedBox(height: 10),
            const Text(
              'Lyrics not available',
              style: TextStyle(
                color: AuroraColors.crispLight,
                fontWeight: FontWeight.w600,
                fontSize: 15,
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              'Synced lyrics were not found for this song.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AuroraColors.mutedSlate, fontSize: 12),
            ),
            if (onEditTitle != null) ...<Widget>[
              const SizedBox(height: 14),
              AuroraGlassPill(
                icon: FluteIcons.info,
                label: 'Edit Title to Retry',
                accentColor: AuroraColors.studioWhite,
                onTap: onEditTitle,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
