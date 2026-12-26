import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'Android manifest advertises Flute as a music and media-browser app',
    () {
      final String manifest = File('android/app/src/main/AndroidManifest.xml')
          .readAsStringSync();
      expect(manifest, contains('android:appCategory="audio"'));
      expect(manifest, contains('android.intent.category.APP_MUSIC'));
      expect(manifest, contains('android.media.browse.MediaBrowserService'));
      expect(
        manifest,
        contains('android:foregroundServiceType="mediaPlayback"'),
      );
      expect(manifest, contains('android.intent.action.MEDIA_BUTTON'));
      expect(manifest, contains('android:exported="true"'));
      expect(manifest, contains('android:stopWithTask="false"'));
      expect(manifest, contains('.FluteTaskCleanupService'));
    },
  );
}
