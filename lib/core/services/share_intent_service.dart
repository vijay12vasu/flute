import 'dart:async';

import 'package:flutter/services.dart';

/// Type of text received from an Android `ACTION_SEND` intent.
enum SharedContentKind { playlistUrl, trackUrl, searchText }

/// Parsed, actionable content received from another app.
class SharedContent {
  const SharedContent({required this.kind, required this.value});

  final SharedContentKind kind;
  final String value;
}

/// Pure parser for Android text shares from media and browser apps.
abstract final class ShareIntentParser {
  static final RegExp _urlPattern = RegExp(
    r'https?://[^\s<>\x22\x27]+',
    caseSensitive: false,
  );
  static const Set<String> _audioExtensions = <String>{
    '.mp3',
    '.m4a',
    '.aac',
    '.ogg',
    '.opus',
    '.wav',
    '.flac',
    '.mp4',
  };

  /// Extracts the first URL, removing trailing punctuation, or returns clean
  /// search text when the share contains no URL.
  static SharedContent? parse(String rawText) {
    final String text = rawText.trim();
    if (text.isEmpty) return null;

    final RegExpMatch? match = _urlPattern.firstMatch(text);
    if (match == null) {
      return SharedContent(kind: SharedContentKind.searchText, value: text);
    }

    String url = match.group(0)!.replaceFirst(RegExp(r'[),.;!?\]}]+$'), '');
    while (url.endsWith(')') || url.endsWith(']')) {
      url = url.substring(0, url.length - 1);
    }
    final Uri? uri = Uri.tryParse(url);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return SharedContent(kind: SharedContentKind.searchText, value: text);
    }

    final String host = uri.host.toLowerCase().replaceFirst(
      RegExp(r'^www\.'),
      '',
    );
    final List<String> segments = uri.pathSegments
        .map((String segment) => segment.toLowerCase())
        .toList(growable: false);
    final bool spotify = host == 'spotify.com' || host.endsWith('.spotify.com');
    final bool youtube =
        host == 'youtube.com' ||
        host.endsWith('.youtube.com') ||
        host == 'youtu.be';
    final bool playlist =
        (spotify && segments.contains('playlist')) ||
        (youtube &&
            (segments.contains('playlist') ||
                (segments.isEmpty && uri.queryParameters.containsKey('list'))));
    if (playlist) {
      return SharedContent(kind: SharedContentKind.playlistUrl, value: url);
    }

    final String path = uri.path.toLowerCase();
    final bool audioUrl = _audioExtensions.any(path.endsWith);
    final bool spotifyTrack = spotify && segments.contains('track');
    final bool youtubeTrack =
        youtube &&
        (host == 'youtu.be' ||
            segments.contains('watch') ||
            segments.contains('shorts') ||
            uri.queryParameters.containsKey('v'));
    if (audioUrl || spotifyTrack || youtubeTrack) {
      return SharedContent(kind: SharedContentKind.trackUrl, value: url);
    }

    return SharedContent(kind: SharedContentKind.searchText, value: text);
  }
}

/// Minimal Android MethodChannel bridge for cold- and warm-start shares.
class ShareIntentService {
  ShareIntentService._();

  static final ShareIntentService instance = ShareIntentService._();
  static const MethodChannel _channel = MethodChannel(
    'com.flute.app/share_intent',
  );

  final StreamController<String> _sharedTexts =
      StreamController<String>.broadcast();
  bool _started = false;
  String? _lastText;
  DateTime? _lastDelivery;

  Stream<String> get sharedTexts => _sharedTexts.stream;

  /// Starts receiving warm shares, then consumes a pending cold-start share.
  void start() {
    if (_started) return;
    _started = true;
    _channel.setMethodCallHandler((MethodCall call) async {
      if (call.method == 'onSharedText' && call.arguments is String) {
        _emit(call.arguments! as String);
      }
    });
    unawaited(_consumeInitial());
  }

  Future<void> _consumeInitial() async {
    try {
      final String? value = await _channel.invokeMethod<String>(
        'getInitialSharedText',
      );
      if (value != null) _emit(value);
    } on MissingPluginException {
      // Shares are available on Android; widget tests and other platforms omit it.
    } on PlatformException {
      // An unavailable native bridge must not affect app startup.
    }
  }

  void _emit(String rawText) {
    final String text = rawText.trim();
    if (text.isEmpty) return;
    final DateTime now = DateTime.now();
    if (_lastText == text &&
        _lastDelivery != null &&
        now.difference(_lastDelivery!) < const Duration(seconds: 2)) {
      return;
    }
    _lastText = text;
    _lastDelivery = now;
    _sharedTexts.add(text);
  }
}
