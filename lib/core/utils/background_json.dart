import 'dart:convert';

import 'package:flutter/foundation.dart';

/// Decodes a JSON payload on an isolate when its size can affect frame time.
Future<Object?> decodeJsonPayload(String source) {
  if (source.length < 32 * 1024) {
    return Future<Object?>.value(jsonDecode(source));
  }
  return compute<String, Object?>(_decodeJsonPayload, source);
}

Object? _decodeJsonPayload(String source) => jsonDecode(source);
