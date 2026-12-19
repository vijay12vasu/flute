import 'dart:async';
import 'dart:collection';
import 'dart:io' as io;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

/// Extracts dominant vibrant accent colors from track cover artwork using
/// lightweight `12x12` RAM-only downsampled pixel sampling (zero disk cache).
class ArtworkAccentExtractor {
  /// Creates an [ArtworkAccentExtractor].
  ArtworkAccentExtractor({http.Client Function()? httpClientFactory})
    : _customClientFactory = httpClientFactory;

  static const int _maxCacheEntries = 50;

  final http.Client Function()? _customClientFactory;
  http.Client? _persistentClient;
  final LinkedHashMap<String, Color?> _cache = LinkedHashMap<String, Color?>();
  final LinkedHashMap<String, bool> _brightCache =
      LinkedHashMap<String, bool>();

  /// Samples average luminance across a downsampled `12x12` artwork image,
  /// returning `true` when predominantly bright/white (requiring Contrast Guard).
  static Future<bool> detectBrightBytes(Uint8List bytes) async {
    if (bytes.isEmpty) {
      return false;
    }
    ui.Codec? codec;
    ui.FrameInfo? frame;
    try {
      codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 12,
        targetHeight: 12,
      );
      frame = await codec.getNextFrame();
      final ByteData? data = await frame.image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      if (data == null) {
        return false;
      }
      final Uint8List pixels = data.buffer.asUint8List();
      double sumLum = 0;
      int count = 0;
      for (int i = 0; i + 3 < pixels.length; i += 4) {
        if (pixels[i + 3] < 128) {
          continue;
        }
        final double lum =
            (0.299 * pixels[i] +
                0.587 * pixels[i + 1] +
                0.114 * pixels[i + 2]) /
            255.0;
        sumLum += lum;
        count += 1;
      }
      return count > 0 && (sumLum / count) >= 0.65;
    } catch (_) {
      return false;
    } finally {
      frame?.image.dispose();
      codec?.dispose();
    }
  }

  /// Computes a vibrant UI tint from compressed [bytes] by downsampling to
  /// `12x12` pixels in RAM.
  static Future<Color?> extractFromBytes(Uint8List bytes) async {
    if (bytes.isEmpty) {
      return null;
    }
    ui.Codec? codec;
    ui.FrameInfo? frame;
    try {
      codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 12,
        targetHeight: 12,
      );
      frame = await codec.getNextFrame();
      final ByteData? data = await frame.image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      if (data == null) {
        return null;
      }

      double weightedR = 0;
      double weightedG = 0;
      double weightedB = 0;
      double totalWeight = 0;

      final Uint8List pixels = data.buffer.asUint8List();
      for (int i = 0; i + 3 < pixels.length; i += 4) {
        final int r = pixels[i];
        final int g = pixels[i + 1];
        final int b = pixels[i + 2];
        final int a = pixels[i + 3];
        if (a < 128) {
          continue;
        }
        final int maxChannel = r > g ? (r > b ? r : b) : (g > b ? g : b);
        final int minChannel = r < g ? (r < b ? r : b) : (g < b ? g : b);
        if (maxChannel < 28 || minChannel > 235) {
          continue;
        }
        final double saturationWeight =
            ((maxChannel - minChannel) / 255.0) + 0.15;
        weightedR += r * saturationWeight;
        weightedG += g * saturationWeight;
        weightedB += b * saturationWeight;
        totalWeight += saturationWeight;
      }

      if (totalWeight <= 0) {
        return null;
      }

      final Color rawColor = Color.fromARGB(
        255,
        (weightedR / totalWeight).round().clamp(0, 255),
        (weightedG / totalWeight).round().clamp(0, 255),
        (weightedB / totalWeight).round().clamp(0, 255),
      );
      final HSLColor hsl = HSLColor.fromColor(rawColor);
      return hsl
          .withSaturation(hsl.saturation.clamp(0.45, 0.88))
          .withLightness(hsl.lightness.clamp(0.42, 0.62))
          .toColor();
    } catch (_) {
      return null;
    } finally {
      frame?.image.dispose();
      codec?.dispose();
    }
  }

  /// Fetches artwork bytes over HTTPS and returns a sampled accent color
  /// cached in RAM. Returns `null` cleanly on errors or in headless tests.
  Future<Color?> extractAccentColor(String? artworkUrl) async {
    final String trimmed = artworkUrl?.trim() ?? '';
    if (trimmed.isEmpty) {
      return null;
    }

    if (_cache.containsKey(trimmed)) {
      return _cache[trimmed];
    }

    if (_customClientFactory == null &&
        !kIsWeb &&
        io.Platform.environment['FLUTTER_TEST'] == 'true') {
      return null;
    }

    final Uri? uri = Uri.tryParse(trimmed);
    if (uri == null ||
        !(uri.scheme == 'https' || uri.scheme == 'http') ||
        uri.host.trim().isEmpty) {
      return null;
    }

    final http.Client client = _acquireClient();
    try {
      final http.Response response = await client
          .get(uri)
          .timeout(const Duration(seconds: 6));
      if (response.statusCode != 200 || response.bodyBytes.isEmpty) {
        return null;
      }
      final Color? extracted = await extractFromBytes(response.bodyBytes);
      final bool isBright = await detectBrightBytes(response.bodyBytes);
      while (_cache.length >= _maxCacheEntries) {
        _cache.remove(_cache.keys.first);
      }
      while (_brightCache.length >= _maxCacheEntries) {
        _brightCache.remove(_brightCache.keys.first);
      }
      _cache[trimmed] = extracted;
      _brightCache[trimmed] = isBright;
      return extracted;
    } catch (_) {
      return null;
    } finally {
      _releaseClient(client);
    }
  }

  /// Returns `true` when [artworkUrl] resolves to a predominantly bright/white
  /// cover requiring adaptive contrast scrims behind white controls.
  Future<bool> isBrightCover(String? artworkUrl) async {
    final String trimmed = artworkUrl?.trim() ?? '';
    if (trimmed.isEmpty) {
      return false;
    }
    if (_brightCache.containsKey(trimmed)) {
      return _brightCache[trimmed] ?? false;
    }
    await extractAccentColor(trimmed);
    return _brightCache[trimmed] ?? false;
  }

  http.Client _acquireClient() {
    if (_customClientFactory != null) {
      return _customClientFactory();
    }
    return _persistentClient ??= http.Client();
  }

  void _releaseClient(http.Client client) {
    if (_customClientFactory != null) {
      client.close();
    }
  }

  void clearCache() {
    _cache.clear();
    _brightCache.clear();
  }

  void dispose() {
    _persistentClient?.close();
    _persistentClient = null;
    _cache.clear();
    _brightCache.clear();
  }
}

/// Provides the RAM-cached [ArtworkAccentExtractor].
final Provider<ArtworkAccentExtractor> artworkAccentExtractorProvider =
    Provider<ArtworkAccentExtractor>((Ref ref) {
      final ArtworkAccentExtractor extractor = ArtworkAccentExtractor();
      ref.onDispose(extractor.dispose);
      return extractor;
    });

/// Resolves the dynamic accent [Color] for a cover [artworkUrl].
final artworkAccentColorProvider = FutureProvider.autoDispose
    .family<Color?, String?>((Ref ref, String? artworkUrl) {
      return ref
          .read(artworkAccentExtractorProvider)
          .extractAccentColor(artworkUrl);
    });

/// Resolves whether cover [artworkUrl] is bright/white for Contrast Guard scrims.
final artworkIsBrightProvider = FutureProvider.autoDispose
    .family<bool, String?>((Ref ref, String? artworkUrl) {
      return ref.read(artworkAccentExtractorProvider).isBrightCover(artworkUrl);
    });
