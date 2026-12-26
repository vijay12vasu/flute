import 'dart:async';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:flute/cloud_providers/cloud_models.dart';
import 'package:flute/cloud_providers/cloud_provider_registry.dart';
import 'package:flute/cloud_providers/cloud_storage_provider.dart';
import 'package:flute/core/config/app_config.dart';
import 'package:flute/core/database/app_database.dart';
import 'package:flute/core/providers/app_providers.dart';
import 'package:flute/core/theme/aurora_colors.dart';
import 'package:flute/core/theme/aurora_theme.dart';
import 'package:flute/core/widgets/flute_logo_mark.dart';
import 'package:flute/main.dart';

class _SilentSignedOutProvider implements CloudStorageProvider {
  @override
  CloudProviderType get providerType => CloudProviderType.googleDrive;

  @override
  Future<void> deleteFile(String remoteFileId) async {}

  @override
  Future<CloudAudioFile> renameFile(
    String remoteFileId,
    String newTitle,
  ) async => throw UnimplementedError();

  @override
  Future<CloudStorageQuota> getStorageQuota() async =>
      const CloudStorageQuota(usedBytes: 0, limitBytes: 100);

  @override
  Future<Uint8List> fetchHeaderBytes(
    String remoteFileId, {
    int maxBytes = 65536,
  }) async => Uint8List(0);

  @override
  Future<String> ensureRootFolder() async => 'folder-1';

  @override
  Future<CloudAccountProfile?> getCurrentAccount() async => null;

  @override
  Future<CloudStreamSource> getStreamSource(String remoteFileId) async =>
      throw UnimplementedError();

  @override
  Future<List<CloudAudioFile>> listAudioFiles() async =>
      const <CloudAudioFile>[];

  @override
  Future<String?> loadMetadataFile({required String fileName}) async => null;

  @override
  Future<void> saveMetadataFile({
    required String fileName,
    required String jsonContent,
  }) async {}

  @override
  Future<CloudAccountProfile> signIn() async => throw UnimplementedError();

  @override
  Future<void> signOut() async {}

  @override
  Future<CloudAudioFile> uploadAudioFile(
    CloudUploadRequest request, {
    CloudUploadProgressCallback? onProgress,
  }) async => throw UnimplementedError();
}

class _DelayedSignedOutProvider extends _SilentSignedOutProvider {
  final Completer<CloudAccountProfile?> completer =
      Completer<CloudAccountProfile?>();

  @override
  Future<CloudAccountProfile?> getCurrentAccount() => completer.future;
}

void main() {
  test('AppConfig centralizes Flute branding and isolation keys', () {
    expect(AppConfig.appName, 'Flute');
    expect(AppConfig.cloudFolderName, 'Flute Music');
    expect(AppConfig.packageId, 'com.flute.app');
    expect(AppConfig.rootFolderAppPropertyKey, 'flute_root');
    expect(AppConfig.rootFolderAppPropertyValue, 'true');
    expect(AppConfig.playlistsBackupFileName, 'playlists.json');
  });

  test('AuroraTheme matches the obsidian tonal palette', () {
    final ThemeData theme = AuroraTheme.darkTheme;
    expect(theme.brightness, Brightness.dark);
    expect(theme.scaffoldBackgroundColor, const Color(0xFF0C0C0E));
    expect(theme.colorScheme.surface, const Color(0xFF161619));
    expect(theme.colorScheme.primary, AuroraColors.studioWhite);
    expect(theme.colorScheme.secondary, AuroraColors.coolGrey);
    expect(theme.colorScheme.onSurface, const Color(0xFFFFFFFF));
    expect(AuroraColors.midnightInk, const Color(0xFF0C0C0E));
  });

  test('CloudProviderType serializes and deserializes cleanly', () {
    for (final CloudProviderType type in CloudProviderType.values) {
      expect(CloudProviderType.fromStorageKey(type.storageKey), type);
    }
  });

  testWidgets('FluteApp renders Onboarding when no cloud account is active', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final AppDatabase db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          cloudProviderRegistryProvider.overrideWithValue(
            CloudProviderRegistry(<CloudStorageProvider>[
              _SilentSignedOutProvider(),
            ]),
          ),
        ],
        child: const FluteApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(FluteLogoMark), findsOneWidget);
    expect(find.text(AppConfig.appName), findsOneWidget);
    expect(find.text('Continue as Guest'), findsOneWidget);
    expect(find.text('Continue with Google'), findsOneWidget);
    expect(
      find.text(
        'Private Google Drive Vault — sync favorites, playlists, and saved tracks across devices.',
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'FluteRootShell shows clean obsidian splash mark without spinner while loading, then crossfades into Onboarding',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final AppDatabase db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final _DelayedSignedOutProvider delayedCloud =
          _DelayedSignedOutProvider();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            cloudProviderRegistryProvider.overrideWithValue(
              CloudProviderRegistry(<CloudStorageProvider>[delayedCloud]),
            ),
          ],
          child: const FluteApp(),
        ),
      );
      await tester.pump();

      expect(find.byKey(const ValueKey<String>('root_splash')), findsOneWidget);
      expect(find.byType(FluteLogoMark), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(AnimatedSwitcher), findsOneWidget);

      delayedCloud.completer.complete(null);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey<String>('root_splash')), findsNothing);
      expect(find.text('Continue with Google'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
