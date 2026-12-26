import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../online_music/search_query_analyzer.dart';
import '../../online_music/strict_query_relevance_filter.dart';
import '../providers/core_providers.dart';
import '../security/secure_storage_service.dart';

/// Persists bounded LRU query -> canonical-track click-through learning
/// strictly after a song clears the 5-second engaged playback threshold.
class SearchClickLearningService {
  /// Creates a [SearchClickLearningService].
  SearchClickLearningService(this._storage);

  static const String _storageKey = 'flute_search_learned_clicks_v1';
  static const int maxEntries = 60;

  final SecureStorageService _storage;
  final LinkedHashMap<String, String> _learned =
      LinkedHashMap<String, String>();
  final Map<String, ({String normQuery, String canonicalTrackKey})>
  _pendingByRemoteId =
      <String, ({String normQuery, String canonicalTrackKey})>{};
  final Set<VoidCallback> _listeners = <VoidCallback>{};

  Future<void>? _loadFuture;
  bool _loaded = false;

  /// Immutable snapshot of learned `normalizedQuery -> canonicalTrackKey`.
  Map<String, String> get snapshot => Map<String, String>.unmodifiable(_learned);

  void addListener(VoidCallback listener) => _listeners.add(listener);

  void removeListener(VoidCallback listener) => _listeners.remove(listener);

  void _notifyListeners() {
    for (final VoidCallback listener in List<VoidCallback>.from(_listeners)) {
      listener();
    }
  }

  /// Lazily loads persisted click-learning entries into memory once.
  Future<void> ensureLoaded() {
    if (_loaded) {
      return Future<void>.value();
    }
    return _loadFuture ??= _hydrateFromStorage();
  }

  Future<void> _hydrateFromStorage() async {
    try {
      final String? raw = await _storage.read(key: _storageKey);
      if (raw != null && raw.trim().isNotEmpty) {
        final Object? decoded = jsonDecode(raw);
        if (decoded is Map) {
          for (final MapEntry<Object?, Object?> entry in decoded.entries) {
            final String k = entry.key?.toString().trim() ?? '';
            final String v = entry.value?.toString().trim() ?? '';
            if (k.isNotEmpty && v.isNotEmpty) {
              _learned.remove(k);
              _learned[k] = v;
              while (_learned.length > maxEntries) {
                _learned.remove(_learned.keys.first);
              }
            }
          }
          _notifyListeners();
        }
      }
    } catch (_) {
      // Fall back safely to in-memory click learning if secure storage fails.
    } finally {
      _loaded = true;
    }
  }

  /// Records a search result tap as *pending* until active playback reaches the
  /// 5-second engaged listening threshold.
  void notePendingTap({
    required String query,
    required String remoteFileId,
    required String title,
    String? artist,
  }) {
    final String normQuery = SearchQueryAnalyzer.normalizeRich(query);
    final String trackKey = SearchQueryAnalyzer.canonicalTrackKey(
      title,
      artist,
    );
    if (normQuery.length < 2 || trackKey.isEmpty || remoteFileId.isEmpty) {
      return;
    }
    _pendingByRemoteId[remoteFileId] = (
      normQuery: normQuery,
      canonicalTrackKey: trackKey,
    );
    while (_pendingByRemoteId.length > 24) {
      _pendingByRemoteId.remove(_pendingByRemoteId.keys.first);
    }
  }

  /// Commits a pending search tap to the bounded 60-entry LRU store when the
  /// user listens past the 5-second threshold (`onTrackStarted`).
  Future<void> confirmEngagedPlay(String remoteFileId) async {
    final ({String normQuery, String canonicalTrackKey})? pending =
        _pendingByRemoteId.remove(remoteFileId);
    if (pending == null) {
      return;
    }
    await ensureLoaded();
    _learned.remove(pending.normQuery);
    _learned[pending.normQuery] = pending.canonicalTrackKey;
    while (_learned.length > maxEntries) {
      _learned.remove(_learned.keys.first);
    }
    _notifyListeners();
    try {
      await _storage.write(key: _storageKey, value: jsonEncode(_learned));
    } catch (_) {}
  }

  /// Returns the strongest previously engaged canonical track key matching
  /// [rawQuery], or `null` if none matches.
  String? bestLearnedKeyForQuery(String rawQuery) {
    return StrictQueryRelevanceFilter.matchLearnedTrackKey(rawQuery, _learned);
  }
}

/// Shared singleton [SearchClickLearningService] across Search & Audio layers.
final Provider<SearchClickLearningService> searchClickLearningServiceProvider =
    Provider<SearchClickLearningService>((Ref ref) {
      return SearchClickLearningService(
        ref.watch(secureStorageServiceProvider),
      );
    });
