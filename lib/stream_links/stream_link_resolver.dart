import 'stream_link_models.dart';

/// Platform-agnostic interface for resolving audio-only online streams from
/// shareable media links without downloading or caching audio bytes locally.
abstract interface class StreamLinkResolver {
  /// Stable source type key (e.g. [TrackSourceTypes.youtube]).
  String get sourceType;

  /// Returns `true` if this resolver supports [uri].
  bool canHandle(Uri uri);

  /// Fetches lightweight song title and duration metadata for [uri].
  Future<StreamLinkMetadata> fetchMetadata(Uri uri);

  /// Resolves a fresh, temporary direct audio-only stream URL string for
  /// [sourceUrl].
  Future<String> resolveAudioStreamUrl(
    String sourceUrl, {
    AudioQualityMode? quality,
    bool forceRefresh = false,
  });

  /// Resolves a fresh [ResolvedAudioStream] (URI + optional HTTP headers or
  /// in-memory byte stream) for [sourceUrl].
  Future<ResolvedAudioStream> resolveAudioStream(
    String sourceUrl, {
    AudioQualityMode? quality,
    bool forceRefresh = false,
  });

  /// Clears any in-memory stream URL cache held by this resolver.
  void clearCache();
}

/// Registry routing external media URLs and `sourceType` keys to registered
/// [StreamLinkResolver] instances.
class StreamLinkResolverRegistry {
  /// Creates a [StreamLinkResolverRegistry].
  StreamLinkResolverRegistry(List<StreamLinkResolver> resolvers)
    : _byType = <String, StreamLinkResolver>{
        for (final StreamLinkResolver r in resolvers) r.sourceType: r,
      };

  final Map<String, StreamLinkResolver> _byType;

  /// Parses [rawUrl] safely and returns the matching [StreamLinkResolver],
  /// throwing a descriptive [StreamLinkException] if invalid or unsupported.
  ({Uri uri, StreamLinkResolver resolver}) resolveForUrl(String rawUrl) {
    final String trimmed = rawUrl.trim();
    if (trimmed.isEmpty) {
      throw const StreamLinkException(
        'Please paste a valid YouTube link.',
        code: 'empty_url',
      );
    }

    final Uri? parsed = Uri.tryParse(trimmed);
    if (parsed == null ||
        !(parsed.scheme == 'https' || parsed.scheme == 'http') ||
        parsed.host.trim().isEmpty) {
      throw const StreamLinkException(
        'Please enter a complete http/https link.',
        code: 'invalid_url',
      );
    }

    for (final StreamLinkResolver resolver in _byType.values) {
      if (resolver.canHandle(parsed)) {
        return (uri: parsed, resolver: resolver);
      }
    }

    throw const StreamLinkException(
      'Unsupported link. Paste a YouTube or YouTube Music share URL.',
      code: 'unsupported_link',
    );
  }

  /// Resolves a registered [StreamLinkResolver] by [sourceType].
  StreamLinkResolver resolveByType(String sourceType) {
    final StreamLinkResolver? resolver = _byType[sourceType];
    if (resolver == null) {
      throw StreamLinkException(
        'No stream link resolver registered for "$sourceType".',
        code: 'unregistered_source_type',
      );
    }
    return resolver;
  }

  /// Convenience helper fetching metadata for [rawUrl] via the matching resolver.
  Future<StreamLinkMetadata> fetchMetadataForUrl(String rawUrl) {
    final ({Uri uri, StreamLinkResolver resolver}) match = resolveForUrl(
      rawUrl,
    );
    return match.resolver.fetchMetadata(match.uri);
  }

  /// Convenience helper resolving a fresh [ResolvedAudioStream] by [sourceType]
  /// and [sourceUrl].
  Future<ResolvedAudioStream> resolveAudioStream({
    required String sourceType,
    required String sourceUrl,
    AudioQualityMode? quality,
    bool forceRefresh = false,
  }) {
    return resolveByType(sourceType).resolveAudioStream(
      sourceUrl,
      quality: quality,
      forceRefresh: forceRefresh,
    );
  }

  /// Clears all in-memory stream caches across every registered resolver.
  void clearAllCaches() {
    for (final StreamLinkResolver resolver in _byType.values) {
      resolver.clearCache();
    }
  }
}
