/// Decodes HTML named and numeric entities from online catalog strings so
/// displayed song titles stay clean without raw `&amp;` or `&#039;` tokens.
String decodeHtmlEntities(String input) {
  if (!input.contains('&')) {
    return input.trim();
  }

  String decoded = input;
  // Handle common named entities (and double-escaped `&amp;quot;` passes).
  for (int pass = 0; pass < 2; pass++) {
    decoded = decoded
        .replaceAll('&quot;', '"')
        .replaceAll('&#039;', "'")
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&');
  }

  decoded = decoded.replaceAllMapped(
    RegExp(r'&#(?:x([0-9a-fA-F]+)|([0-9]+));'),
    (Match m) {
      final String? hex = m.group(1);
      final String? dec = m.group(2);
      final int? codePoint = hex != null
          ? int.tryParse(hex, radix: 16)
          : int.tryParse(dec!);
      if (codePoint == null || codePoint <= 0 || codePoint > 0x10FFFF) {
        return m.group(0)!;
      }
      return String.fromCharCode(codePoint);
    },
  );

  return decoded.replaceAll(RegExp(r'\s+'), ' ').trim();
}
