import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/providers/audio_quality_provider.dart';
import 'stream_link_resolver.dart';
import 'youtube/youtube_stream_resolver.dart';

/// Provides the modular [StreamLinkResolverRegistry] configured with all
/// registered external media link resolvers (starting with YouTube).
final Provider<StreamLinkResolverRegistry> streamLinkResolverRegistryProvider =
    Provider<StreamLinkResolverRegistry>(
      (Ref ref) => StreamLinkResolverRegistry(<StreamLinkResolver>[
        YouTubeStreamResolver(
          qualityProvider: () => ref.read(audioQualityModeProvider),
        ),
      ]),
    );
