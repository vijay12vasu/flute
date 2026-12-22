import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:flute/cloud_providers/cloud_models.dart';
import 'package:flute/cloud_providers/cloud_storage_provider.dart';
import 'package:flute/cloud_providers/google_drive/google_drive_auth_client.dart';
import 'package:flute/cloud_providers/google_drive/google_drive_storage_provider.dart';
import 'package:flute/core/config/app_config.dart';
import 'package:flute/core/security/secure_storage_service.dart';

class _FakeSessionSource implements GoogleDriveSessionSource {
  _FakeSessionSource({required this.clientHandler});

  final Future<http.Response> Function(http.Request request) clientHandler;
  String? initialCachedFolderId;
  String accessToken = 'test-access-token';
  bool signedOut = false;

  @override
  Future<void> cacheRootFolderId(String folderId) async {
    initialCachedFolderId = folderId;
  }

  @override
  Future<http.Client> createAuthenticatedHttpClient() async {
    return BearerAuthHttpClient(
      inner: MockClient(clientHandler),
      tokenProvider: getAccessToken,
    );
  }

  @override
  Future<String> getAccessToken({
    bool forceRefresh = false,
    bool allowInteractive = false,
  }) async {
    if (forceRefresh) {
      accessToken = 'refreshed-access-token';
    }
    return accessToken;
  }

  @override
  Future<CloudAccountProfile?> getPersistedAccountProfile() => restoreSession();

  @override
  Future<String?> getCachedRootFolderId() async => initialCachedFolderId;

  @override
  Future<CloudAccountProfile?> restoreSession() async {
    return CloudAccountProfile(
      providerType: CloudProviderType.googleDrive,
      accountId: 'acc-1',
      email: 'listener@example.com',
      displayName: 'Listener',
      rootFolderId: initialCachedFolderId,
    );
  }

  @override
  Future<CloudAccountProfile> signIn() async {
    return const CloudAccountProfile(
      providerType: CloudProviderType.googleDrive,
      accountId: 'acc-1',
      email: 'listener@example.com',
      displayName: 'Listener',
    );
  }

  @override
  Future<void> signOut() async {
    signedOut = true;
    initialCachedFolderId = null;
  }
}

void main() {
  group('GoogleDriveStorageProvider', () {
    test(
      'configures public Web OAuth serverClientId and drive.file scope only',
      () {
        const SecureStorageService storage = SecureStorageService();
        final GoogleSignInDriveSessionSource session =
            GoogleSignInDriveSessionSource(secureStorage: storage);

        expect(
          session.serverClientId,
          '155132134501-8a0dg4kpia9td21tfpptd7du047t20p3.apps.googleusercontent.com',
        );
        expect(fluteGoogleDriveScopes, <String>[
          'https://www.googleapis.com/auth/drive.file',
        ]);
      },
    );

    test('reuses existing folder tagged with flute_root=true', () async {
      String? capturedQuery;
      bool createCalled = false;

      final _FakeSessionSource session = _FakeSessionSource(
        clientHandler: (http.Request request) async {
          expect(request.headers['Authorization'], 'Bearer test-access-token');
          if (request.method == 'GET' && request.url.path.endsWith('/files')) {
            capturedQuery = request.url.queryParameters['q'];
            return http.Response(
              jsonEncode(<String, Object?>{
                'files': <Map<String, Object?>>[
                  <String, Object?>{
                    'id': 'locked-folder-1',
                    'name': AppConfig.cloudFolderName,
                    'trashed': false,
                    'appProperties': <String, String>{
                      AppConfig.rootFolderAppPropertyKey:
                          AppConfig.rootFolderAppPropertyValue,
                    },
                  },
                ],
              }),
              200,
              headers: <String, String>{'content-type': 'application/json'},
            );
          }
          createCalled = true;
          return http.Response('{}', 500);
        },
      );

      final GoogleDriveStorageProvider provider = GoogleDriveStorageProvider(
        sessionSource: session,
      );

      final String folderId = await provider.ensureRootFolder();

      expect(folderId, 'locked-folder-1');
      expect(await session.getCachedRootFolderId(), 'locked-folder-1');
      expect(createCalled, isFalse);
      expect(capturedQuery, contains("key='flute_root'"));
      expect(capturedQuery, contains("value='true'"));
      expect(capturedQuery, contains('trashed = false'));
    });

    test(
      'creates Flute Music folder with flute_root=true when missing',
      () async {
        Map<String, Object?>? createdBody;

        final _FakeSessionSource session = _FakeSessionSource(
          clientHandler: (http.Request request) async {
            if (request.method == 'GET') {
              return http.Response(
                jsonEncode(<String, Object?>{'files': <Object>[]}),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }
            if (request.method == 'POST' &&
                request.url.path.endsWith('/files')) {
              createdBody = jsonDecode(request.body) as Map<String, Object?>;
              return http.Response(
                jsonEncode(<String, Object?>{
                  'id': 'created-folder-99',
                  'name': AppConfig.cloudFolderName,
                  'mimeType': 'application/vnd.google-apps.folder',
                  'appProperties': <String, String>{
                    AppConfig.rootFolderAppPropertyKey:
                        AppConfig.rootFolderAppPropertyValue,
                  },
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }
            return http.Response('Unexpected', 400);
          },
        );

        final GoogleDriveStorageProvider provider = GoogleDriveStorageProvider(
          sessionSource: session,
        );

        final String folderId = await provider.ensureRootFolder();

        expect(folderId, 'created-folder-99');
        expect(await session.getCachedRootFolderId(), 'created-folder-99');
        expect(createdBody?['name'], AppConfig.cloudFolderName);
        expect(createdBody?['mimeType'], 'application/vnd.google-apps.folder');
        expect(createdBody?['appProperties'], <String, Object?>{
          AppConfig.rootFolderAppPropertyKey:
              AppConfig.rootFolderAppPropertyValue,
        });
      },
    );

    test(
      'listAudioFiles paginates across nextPageToken within locked folder',
      () async {
        final List<String?> seenPageTokens = <String?>[];
        final List<String?> seenQueries = <String?>[];

        final _FakeSessionSource session = _FakeSessionSource(
          clientHandler: (http.Request request) async {
            final String q = request.url.queryParameters['q'] ?? '';
            if (q.contains('application/vnd.google-apps.folder')) {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'files': <Map<String, Object?>>[
                    <String, Object?>{
                      'id': 'locked-folder-1',
                      'trashed': false,
                    },
                  ],
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            seenQueries.add(q);
            final String? pageToken = request.url.queryParameters['pageToken'];
            seenPageTokens.add(pageToken);

            if (pageToken == null) {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'nextPageToken': 'page-2',
                  'files': <Map<String, Object?>>[
                    <String, Object?>{
                      'id': 'track-1',
                      'name': '01 - Midnight Aurora.mp3',
                      'mimeType': 'audio/mpeg',
                      'size': '2048',
                      'trashed': false,
                      'parents': <String>['locked-folder-1'],
                      'appProperties': <String, String>{
                        'flute_title': 'Midnight Aurora',
                        'flute_artist': 'Solaris',
                      },
                    },
                    <String, Object?>{
                      'id': 'outside-sneaky',
                      'name': 'Sneaky.mp3',
                      'mimeType': 'audio/mpeg',
                      'trashed': false,
                      'parents': <String>['other-folder'],
                    },
                  ],
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            return http.Response(
              jsonEncode(<String, Object?>{
                'files': <Map<String, Object?>>[
                  <String, Object?>{
                    'id': 'track-2',
                    'name': 'Glass Horizon.flac',
                    'mimeType': 'audio/flac',
                    'size': '4096',
                    'trashed': false,
                    'parents': <String>['locked-folder-1'],
                  },
                ],
              }),
              200,
              headers: <String, String>{'content-type': 'application/json'},
            );
          },
        );

        final GoogleDriveStorageProvider provider = GoogleDriveStorageProvider(
          sessionSource: session,
        );

        final List<CloudAudioFile> files = await provider.listAudioFiles();

        expect(seenPageTokens, <String?>[null, 'page-2']);
        for (final String? query in seenQueries) {
          expect(query, contains("'locked-folder-1' in parents"));
          expect(query, contains('trashed = false'));
          expect(query, contains("mimeType contains 'audio/'"));
        }
        expect(files.length, 2);
        expect(files[0].remoteFileId, 'track-1');
        expect(files[0].title, 'Midnight Aurora');
        expect(files[0].artist, 'Solaris');
        expect(files[1].remoteFileId, 'track-2');
        expect(files[1].title, 'Glass Horizon');
        expect(files[1].fileSizeBytes, 4096);
      },
    );

    test(
      'getStreamSource enforces folder isolation and rejects trashed files',
      () async {
        final _FakeSessionSource session = _FakeSessionSource(
          clientHandler: (http.Request request) async {
            final String q = request.url.queryParameters['q'] ?? '';
            if (q.contains('application/vnd.google-apps.folder')) {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'files': <Map<String, Object?>>[
                    <String, Object?>{
                      'id': 'locked-folder-1',
                      'trashed': false,
                    },
                  ],
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            if (request.url.path.endsWith('/files/valid-track')) {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'id': 'valid-track',
                  'name': 'valid.mp3',
                  'mimeType': 'audio/mpeg',
                  'trashed': false,
                  'parents': <String>['locked-folder-1'],
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            if (request.url.path.endsWith('/files/outside-track')) {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'id': 'outside-track',
                  'name': 'secret.mp3',
                  'mimeType': 'audio/mpeg',
                  'trashed': false,
                  'parents': <String>['root'],
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            return http.Response(
              jsonEncode(<String, Object?>{
                'id': 'trashed-track',
                'name': 'deleted.mp3',
                'mimeType': 'audio/mpeg',
                'trashed': true,
                'parents': <String>['locked-folder-1'],
              }),
              200,
              headers: <String, String>{'content-type': 'application/json'},
            );
          },
        );

        final GoogleDriveStorageProvider provider = GoogleDriveStorageProvider(
          sessionSource: session,
        );

        final CloudStreamSource source = await provider.getStreamSource(
          'valid-track',
        );
        expect(
          source.streamUri.toString(),
          'https://www.googleapis.com/drive/v3/files/valid-track?alt=media',
        );
        expect(source.headers['Authorization'], 'Bearer test-access-token');

        await expectLater(
          provider.getStreamSource('outside-track'),
          throwsA(
            isA<CloudStorageException>().having(
              (CloudStorageException e) => e.code,
              'code',
              'folder_isolation_violation',
            ),
          ),
        );

        await expectLater(
          provider.getStreamSource('trashed-track'),
          throwsA(
            isA<CloudStorageException>().having(
              (CloudStorageException e) => e.code,
              'code',
              'file_trashed',
            ),
          ),
        );
      },
    );

    test(
      'uploadAudioFile performs resumable upload with progress callbacks',
      () async {
        final Directory tempDir = await Directory.systemTemp.createTemp(
          'flute_upload_test_',
        );
        addTearDown(() => tempDir.delete(recursive: true));

        final File sampleAudio = File('${tempDir.path}/sample_song.flac');
        final List<int> payload = List<int>.generate(1024, (int i) => i % 256);
        await sampleAudio.writeAsBytes(payload);

        Map<String, Object?>? initBody;
        final List<int> uploadedBytes = <int>[];
        final List<(int, int)> progressEvents = <(int, int)>[];

        final _FakeSessionSource session = _FakeSessionSource(
          clientHandler: (http.Request request) async {
            final String q = request.url.queryParameters['q'] ?? '';
            if (request.method == 'GET' &&
                q.contains('application/vnd.google-apps.folder')) {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'files': <Map<String, Object?>>[
                    <String, Object?>{
                      'id': 'locked-folder-1',
                      'trashed': false,
                    },
                  ],
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            if (request.method == 'POST' &&
                request.url.path.contains('/resumable/upload/drive/v3/files')) {
              initBody = jsonDecode(request.body) as Map<String, Object?>;
              return http.Response(
                '',
                200,
                headers: <String, String>{
                  'location': 'https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&upload_id=session-1',
                },
              );
            }

            if (request.method == 'PUT' &&
                request.url.queryParameters['upload_id'] == 'session-1') {
              uploadedBytes.addAll(request.bodyBytes);
              return http.Response(
                jsonEncode(<String, Object?>{
                  'id': 'uploaded-track-77',
                  'name': 'sample_song.flac',
                  'mimeType': 'audio/flac',
                  'size': '${payload.length}',
                  'parents': <String>['locked-folder-1'],
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            return http.Response(
              'Unexpected: ${request.method} ${request.url}',
              400,
            );
          },
        );

        final GoogleDriveStorageProvider provider = GoogleDriveStorageProvider(
          sessionSource: session,
        );

        final CloudAudioFile uploaded = await provider.uploadAudioFile(
          CloudUploadRequest(
            sourceFilePath: sampleAudio.path,
            fileName: 'sample_song.flac',
            title: 'Sample Song',
            artist: 'Flute Artist',
          ),
          onProgress: (int sent, int total) {
            progressEvents.add((sent, total));
          },
        );

        expect(initBody?['name'], 'sample_song.flac');
        expect(initBody?['mimeType'], 'audio/flac');
        expect(initBody?['parents'], <String>['locked-folder-1']);
        expect(uploadedBytes, payload);
        expect(progressEvents, isNotEmpty);
        expect(progressEvents.last, (payload.length, payload.length));
        expect(uploaded.remoteFileId, 'uploaded-track-77');
        expect(uploaded.title, 'Sample Song');
        expect(uploaded.artist, 'Flute Artist');
        expect(uploaded.mimeType, 'audio/flac');
      },
    );

    test(
      'saveMetadataFile and loadMetadataFile stay locked inside Flute folder',
      () async {
        String? storedJson;
        String? existingFileId;

        final _FakeSessionSource session = _FakeSessionSource(
          clientHandler: (http.Request request) async {
            final String q = request.url.queryParameters['q'] ?? '';
            if (request.method == 'GET' &&
                q.contains('application/vnd.google-apps.folder')) {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'files': <Map<String, Object?>>[
                    <String, Object?>{
                      'id': 'locked-folder-1',
                      'trashed': false,
                    },
                  ],
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            if (request.method == 'GET' &&
                q.contains("name = 'playlists.json'")) {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'files': existingFileId == null
                      ? <Object>[]
                      : <Map<String, Object?>>[
                          <String, Object?>{
                            'id': existingFileId,
                            'name': 'playlists.json',
                            'trashed': false,
                            'parents': <String>['locked-folder-1'],
                          },
                        ],
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            if (request.method == 'POST' &&
                request.url.path.contains('/upload/drive/v3/files')) {
              storedJson = _extractMultipartBase64Body(request.body);
              existingFileId = 'playlists-meta-1';
              return http.Response(
                jsonEncode(<String, Object?>{
                  'id': existingFileId,
                  'name': 'playlists.json',
                  'parents': <String>['locked-folder-1'],
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            if (request.method == 'PATCH' &&
                request.url.path.contains('/files/$existingFileId')) {
              storedJson = _extractMultipartBase64Body(request.body);
              return http.Response(
                jsonEncode(<String, Object?>{
                  'id': existingFileId,
                  'name': 'playlists.json',
                  'parents': <String>['locked-folder-1'],
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            if (request.method == 'GET' &&
                request.url.path.endsWith('/files/$existingFileId') &&
                request.url.queryParameters['alt'] == 'media') {
              return http.Response(
                storedJson ?? '',
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            return http.Response(
              'Unexpected: ${request.method} ${request.url}',
              400,
            );
          },
        );

        final GoogleDriveStorageProvider provider = GoogleDriveStorageProvider(
          sessionSource: session,
        );

        expect(
          await provider.loadMetadataFile(fileName: 'playlists.json'),
          isNull,
        );

        const String v1Json =
            '{"schemaVersion":1,"playlists":[{"name":"Chill"}]}';
        await provider.saveMetadataFile(
          fileName: 'playlists.json',
          jsonContent: v1Json,
        );
        expect(existingFileId, 'playlists-meta-1');

        const String v2Json =
            '{"schemaVersion":1,"playlists":[{"name":"Focus"}]}';
        await provider.saveMetadataFile(
          fileName: 'playlists.json',
          jsonContent: v2Json,
        );

        final String? loaded = await provider.loadMetadataFile(
          fileName: 'playlists.json',
        );
        expect(loaded, v2Json);
      },
    );

    test(
      'fetchHeaderBytes uses 64KB Range request and enforces folder isolation',
      () async {
        String? capturedRangeHeader;

        final _FakeSessionSource session = _FakeSessionSource(
          clientHandler: (http.Request request) async {
            final String q = request.url.queryParameters['q'] ?? '';
            if (request.method == 'GET' &&
                q.contains('application/vnd.google-apps.folder')) {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'files': <Map<String, Object?>>[
                    <String, Object?>{
                      'id': 'locked-folder-1',
                      'trashed': false,
                    },
                  ],
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            if (request.url.path.endsWith('/files/valid-mp3') &&
                request.url.queryParameters['alt'] == 'media') {
              capturedRangeHeader = request.headers['Range'];
              return http.Response.bytes(<int>[
                0x49,
                0x44,
                0x33,
                0x03,
                0x00,
              ], 206);
            }

            if (request.url.path.endsWith('/files/valid-mp3')) {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'id': 'valid-mp3',
                  'trashed': false,
                  'parents': <String>['locked-folder-1'],
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            if (request.url.path.endsWith('/files/outside-mp3')) {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'id': 'outside-mp3',
                  'trashed': false,
                  'parents': <String>['root'],
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            if (request.url.path.endsWith('/files/rate-limited-mp3') &&
                request.url.queryParameters['alt'] == 'media') {
              return http.Response('Too Many Requests', 429);
            }

            if (request.url.path.endsWith('/files/rate-limited-mp3')) {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'id': 'rate-limited-mp3',
                  'trashed': false,
                  'parents': <String>['locked-folder-1'],
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            return http.Response('Not found', 404);
          },
        );

        final GoogleDriveStorageProvider provider = GoogleDriveStorageProvider(
          sessionSource: session,
        );

        // Clamp > 64KB safely to 65536
        final Uint8List bytes = await provider.fetchHeaderBytes(
          'valid-mp3',
          maxBytes: 256000,
        );
        expect(capturedRangeHeader, 'bytes=0-65535');
        expect(bytes, <int>[0x49, 0x44, 0x33, 0x03, 0x00]);

        await expectLater(
          provider.fetchHeaderBytes('outside-mp3'),
          throwsA(
            isA<CloudStorageException>().having(
              (CloudStorageException e) => e.code,
              'code',
              'folder_isolation_violation',
            ),
          ),
        );

        await expectLater(
          provider.fetchHeaderBytes('rate-limited-mp3'),
          throwsA(
            isA<CloudStorageException>().having(
              (CloudStorageException e) => e.code,
              'code',
              'gdrive_api_429',
            ),
          ),
        );
      },
    );

    test(
      'deleteFile, renameFile, and getStorageQuota enforce Drive isolation',
      () async {
        bool deleteCalled = false;
        Map<String, Object?>? renamePatchBody;

        final _FakeSessionSource session = _FakeSessionSource(
          clientHandler: (http.Request request) async {
            final String q = request.url.queryParameters['q'] ?? '';
            if (request.method == 'GET' &&
                q.contains('application/vnd.google-apps.folder')) {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'files': <Map<String, Object?>>[
                    <String, Object?>{
                      'id': 'locked-folder-1',
                      'trashed': false,
                    },
                  ],
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            if (request.method == 'GET' &&
                request.url.path.endsWith('/about')) {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'storageQuota': <String, String>{
                    'usage': '1610612736',
                    'limit': '16106127360',
                    'usageInDrive': '536870912',
                  },
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            if (request.method == 'GET' &&
                request.url.path.endsWith('/files/track-1')) {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'id': 'track-1',
                  'name': 'song.mp3',
                  'mimeType': 'audio/mpeg',
                  'trashed': false,
                  'parents': <String>['locked-folder-1'],
                  'appProperties': <String, String>{
                    'flute_title': 'Old Name',
                  },
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            if (request.method == 'GET' &&
                request.url.path.endsWith('/files/outside-1')) {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'id': 'outside-1',
                  'name': 'other.mp3',
                  'trashed': false,
                  'parents': <String>['root'],
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            if (request.method == 'PATCH' &&
                request.url.path.endsWith('/files/track-1')) {
              renamePatchBody =
                  jsonDecode(request.body) as Map<String, Object?>;
              return http.Response(
                jsonEncode(<String, Object?>{
                  'id': 'track-1',
                  'name': 'song.mp3',
                  'mimeType': 'audio/mpeg',
                  'parents': <String>['locked-folder-1'],
                  'appProperties': <String, String>{
                    'flute_title': 'Renamed Song',
                  },
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            if (request.method == 'DELETE' &&
                request.url.path.endsWith('/files/track-1')) {
              deleteCalled = true;
              return http.Response('', 204);
            }

            return http.Response(
              'Unexpected ${request.method} ${request.url}',
              400,
            );
          },
        );

        final GoogleDriveStorageProvider provider = GoogleDriveStorageProvider(
          sessionSource: session,
        );

        final CloudStorageQuota quota = await provider.getStorageQuota();
        expect(quota.usedBytes, 1610612736);
        expect(quota.limitBytes, 16106127360);
        expect(quota.driveUsedBytes, 536870912);
        expect(quota.usageRatio, closeTo(0.1, 0.001));

        final CloudAudioFile renamed = await provider.renameFile(
          'track-1',
          'Renamed Song',
        );
        expect(renamed.title, 'Renamed Song');
        expect(
          (renamePatchBody?['appProperties']
              as Map<String, dynamic>)['flute_title'],
          'Renamed Song',
        );

        await provider.deleteFile('track-1');
        expect(deleteCalled, isTrue);

        await expectLater(
          provider.deleteFile('outside-1'),
          throwsA(
            isA<CloudStorageException>().having(
              (CloudStorageException e) => e.code,
              'code',
              'folder_isolation_violation',
            ),
          ),
        );
      },
    );

    test('GoogleSignInDriveSessionSource.signOut calls signOut & disconnect and blocks silent restoreSession until interactive signIn', () async {
      final _MemorySecureStorage storage = _MemorySecureStorage();
      final _FakeGoogleSignInSdk fakeSdk = _FakeGoogleSignInSdk();
      final GoogleSignInDriveSessionSource session =
          GoogleSignInDriveSessionSource(
            secureStorage: storage,
            googleSignIn: fakeSdk,
          );

      // Simulate logged-out state blocking attemptLightweightAuthentication.
      await session.signOut();
      expect(fakeSdk.signOutCalls, 1);
      expect(fakeSdk.disconnectCalls, 1);

      final CloudAccountProfile? restored = await session.restoreSession();
      expect(restored, isNull);
      expect(fakeSdk.lightweightCalls, 0);

      // Next interactive signIn triggers Google account chooser (authenticate).
      final CloudAccountProfile profile = await session.signIn();
      expect(fakeSdk.authenticateCalls, 1);
      expect(profile.email, 'picked@gmail.com');

      // Re-instantiating session on cold launch skips attemptLightweightAuthentication
      // completely and returns the persisted account profile silently.
      final GoogleSignInDriveSessionSource coldRestart =
          GoogleSignInDriveSessionSource(
            secureStorage: storage,
            googleSignIn: fakeSdk,
          );
      final int lightweightBefore = fakeSdk.lightweightCalls;
      final int authBefore = fakeSdk.authenticateCalls;
      final CloudAccountProfile? persisted = await coldRestart.restoreSession();
      expect(persisted?.email, 'picked@gmail.com');
      expect(fakeSdk.lightweightCalls, lightweightBefore);
      expect(fakeSdk.authenticateCalls, authBefore);
    });

    test('ensureRootFolder falls back to non-trashed Flute Music folder by name and patches flute_root=true', () async {
      final List<String> queries = <String>[];
      Map<String, Object?>? patchedBody;

      final _FakeSessionSource session = _FakeSessionSource(
        clientHandler: (http.Request request) async {
          if (request.method == 'GET') {
            final String q = request.url.queryParameters['q'] ?? '';
            queries.add(q);
            if (q.contains("key='flute_root'")) {
              return http.Response(
                jsonEncode(<String, Object?>{'files': <Object>[]}),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }
            if (q.contains("name = '${AppConfig.cloudFolderName}'")) {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'files': <Map<String, Object?>>[
                    <String, Object?>{
                      'id': 'reinstall-folder-99',
                      'name': AppConfig.cloudFolderName,
                      'trashed': false,
                    },
                  ],
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }
          }
          if (request.method == 'PATCH' &&
              request.url.path.endsWith('/files/reinstall-folder-99')) {
            patchedBody = jsonDecode(request.body) as Map<String, Object?>;
            return http.Response(
              jsonEncode(<String, Object?>{
                'id': 'reinstall-folder-99',
                'name': AppConfig.cloudFolderName,
                'appProperties': <String, String>{
                  AppConfig.rootFolderAppPropertyKey:
                      AppConfig.rootFolderAppPropertyValue,
                },
              }),
              200,
              headers: <String, String>{'content-type': 'application/json'},
            );
          }
          return http.Response('Unexpected: ${request.method}', 400);
        },
      );

      final GoogleDriveStorageProvider provider = GoogleDriveStorageProvider(
        sessionSource: session,
      );

      final String folderId = await provider.ensureRootFolder();
      expect(folderId, 'reinstall-folder-99');
      expect(queries.length, 2);
      expect(patchedBody?['appProperties'], <String, String>{
        AppConfig.rootFolderAppPropertyKey:
            AppConfig.rootFolderAppPropertyValue,
      });
    });

    test('listAudioFiles discovers .aac, .webm, .opus, and .ogg audio inside Flute Music', () async {
      final _FakeSessionSource session = _FakeSessionSource(
        clientHandler: (http.Request request) async {
          final String q = request.url.queryParameters['q'] ?? '';
          if (q.contains('application/vnd.google-apps.folder')) {
            return http.Response(
              jsonEncode(<String, Object?>{
                'files': <Map<String, Object?>>[
                  <String, Object?>{'id': 'locked-folder-1', 'trashed': false},
                ],
              }),
              200,
              headers: <String, String>{'content-type': 'application/json'},
            );
          }
          return http.Response(
            jsonEncode(<String, Object?>{
              'files': <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'f-aac',
                  'name': 'Vault Track.aac',
                  'mimeType': 'audio/aac',
                  'trashed': false,
                  'parents': <String>['locked-folder-1'],
                },
                <String, Object?>{
                  'id': 'f-webm',
                  'name': 'Stream Rip.webm',
                  'mimeType': 'video/webm',
                  'trashed': false,
                  'parents': <String>['locked-folder-1'],
                  'appProperties': <String, String>{
                    'flute_yt_id': 'dQw4w9WgXcQ',
                  },
                },
                <String, Object?>{
                  'id': 'f-opus',
                  'name': 'LoFi Beat.opus',
                  'mimeType': 'application/octet-stream',
                  'trashed': false,
                  'parents': <String>['locked-folder-1'],
                },
                <String, Object?>{
                  'id': 'f-ogg',
                  'name': 'Indie Groove.ogg',
                  'mimeType': 'application/ogg',
                  'trashed': false,
                  'parents': <String>['locked-folder-1'],
                },
                <String, Object?>{
                  'id': 'f-ignore',
                  'name': 'notes.txt',
                  'mimeType': 'text/plain',
                  'trashed': false,
                  'parents': <String>['locked-folder-1'],
                },
              ],
            }),
            200,
            headers: <String, String>{'content-type': 'application/json'},
          );
        },
      );

      final GoogleDriveStorageProvider provider = GoogleDriveStorageProvider(
        sessionSource: session,
      );

      final List<CloudAudioFile> files = await provider.listAudioFiles();
      expect(files.map((CloudAudioFile f) => f.remoteFileId).toList(), <String>[
        'f-aac',
        'f-webm',
        'f-opus',
        'f-ogg',
      ]);
      expect(files[1].sourceUrl, 'https://www.youtube.com/watch?v=dQw4w9WgXcQ');
    });

    test('uploadAudioFile streams CloudUploadRequest.streamFactory into Flute Music with flute_yt_id', () async {
      final List<int> payload = List<int>.generate(512, (int i) => i % 251);
      final List<int> uploadedBytes = <int>[];
      Map<String, Object?>? initBody;

      final _FakeSessionSource session = _FakeSessionSource(
        clientHandler: (http.Request request) async {
          final String q = request.url.queryParameters['q'] ?? '';
          if (request.method == 'GET' &&
              q.contains('application/vnd.google-apps.folder')) {
            return http.Response(
              jsonEncode(<String, Object?>{
                'files': <Map<String, Object?>>[
                  <String, Object?>{'id': 'locked-folder-1', 'trashed': false},
                ],
              }),
              200,
              headers: <String, String>{'content-type': 'application/json'},
            );
          }

          if (request.method == 'POST' &&
              request.url.path.contains('/resumable/upload/drive/v3/files')) {
            initBody = jsonDecode(request.body) as Map<String, Object?>;
            return http.Response(
              '',
              200,
              headers: <String, String>{
                'location': 'https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&upload_id=yt-session',
              },
            );
          }

          if (request.method == 'PUT' &&
              request.url.queryParameters['upload_id'] == 'yt-session') {
            uploadedBytes.addAll(request.bodyBytes);
            return http.Response(
              jsonEncode(<String, Object?>{
                'id': 'drive-yt-1',
                'name': 'Midnight Neon.m4a',
                'mimeType': 'audio/mp4',
                'size': '${payload.length}',
                'parents': <String>['locked-folder-1'],
                'appProperties': <String, String>{
                  'flute_title': 'Midnight Neon',
                  'flute_duration_ms': '195000',
                  'flute_yt_id': 'dQw4w9WgXcQ',
                },
              }),
              200,
              headers: <String, String>{'content-type': 'application/json'},
            );
          }

          return http.Response('Unexpected: ${request.method}', 400);
        },
      );

      final GoogleDriveStorageProvider provider = GoogleDriveStorageProvider(
        sessionSource: session,
      );

      final CloudAudioFile created = await provider.uploadAudioFile(
        CloudUploadRequest(
          fileName: 'Midnight Neon.m4a',
          mimeType: 'audio/mp4',
          fileSizeBytes: payload.length,
          title: 'Midnight Neon',
          durationMs: 195000,
          externalSourceUrl: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
          streamFactory: () => Stream<List<int>>.value(payload),
        ),
      );

      expect(uploadedBytes, payload);
      expect(
        (initBody?['appProperties'] as Map<String, Object?>?)?['flute_yt_id'],
        'dQw4w9WgXcQ',
      );
      expect(created.remoteFileId, 'drive-yt-1');
      expect(created.title, 'Midnight Neon');
      expect(created.sourceUrl, 'https://www.youtube.com/watch?v=dQw4w9WgXcQ');
    });

    test(
      'ensureRootFolder adopts populated legacy AirLoop Music folder, trashes empty Flute Music duplicate, reads airloop_* appProperties, and restores airloop_backup.json',
      () async {
        Map<String, Object?>? adoptedPatchBody;
        Map<String, Object?>? trashedDuplicateBody;
        bool emptyFluteFolderTrashed = false;

        final _FakeSessionSource session = _FakeSessionSource(
          clientHandler: (http.Request request) async {
            final String q = request.url.queryParameters['q'] ?? '';
            if (request.method == 'GET' &&
                q.contains('application/vnd.google-apps.folder')) {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'files': <Map<String, Object?>>[
                    <String, Object?>{
                      'id': 'empty-flute-folder',
                      'name': AppConfig.cloudFolderName,
                      'trashed': false,
                      'appProperties': <String, String>{
                        AppConfig.rootFolderAppPropertyKey:
                            AppConfig.rootFolderAppPropertyValue,
                      },
                    },
                    <String, Object?>{
                      'id': 'legacy-airloop-folder',
                      'name': 'AirLoop Music',
                      'trashed': false,
                      'appProperties': <String, String>{
                        'airloop_root': 'true',
                      },
                    },
                  ],
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            if (request.method == 'GET' &&
                q.contains("'empty-flute-folder' in parents") &&
                !q.contains("mimeType contains 'audio/'") &&
                !q.contains('airloop_backup.json')) {
              return http.Response(
                jsonEncode(<String, Object?>{'files': <Object>[]}),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            if (request.method == 'GET' &&
                q.contains("'legacy-airloop-folder' in parents") &&
                !q.contains("mimeType contains 'audio/'") &&
                !q.contains('airloop_backup.json')) {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'files': <Map<String, Object?>>[
                    <String, Object?>{'id': 'legacy-track-1'},
                  ],
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            if (request.method == 'PATCH' &&
                request.url.path.endsWith('/files/legacy-airloop-folder')) {
              adoptedPatchBody =
                  jsonDecode(request.body) as Map<String, Object?>;
              return http.Response(
                jsonEncode(<String, Object?>{
                  'id': 'legacy-airloop-folder',
                  'name': AppConfig.cloudFolderName,
                  'appProperties': adoptedPatchBody?['appProperties'],
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            if (request.method == 'PATCH' &&
                request.url.path.endsWith('/files/empty-flute-folder')) {
              trashedDuplicateBody =
                  jsonDecode(request.body) as Map<String, Object?>;
              emptyFluteFolderTrashed =
                  trashedDuplicateBody?['trashed'] == true;
              return http.Response(
                jsonEncode(<String, Object?>{
                  'id': 'empty-flute-folder',
                  'trashed': true,
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            if (request.method == 'GET' &&
                q.contains("'legacy-airloop-folder' in parents") &&
                q.contains("mimeType contains 'audio/'")) {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'files': <Map<String, Object?>>[
                    <String, Object?>{
                      'id': 'legacy-track-1',
                      'name': '01_raw_song.mp3',
                      'mimeType': 'audio/mpeg',
                      'size': '4096',
                      'trashed': false,
                      'parents': <String>['legacy-airloop-folder'],
                      'appProperties': <String, String>{
                        'airloop_title': 'Legacy Aurora Song',
                        'airloop_artist': 'Legacy Artist',
                        'airloop_album': 'AirLoop Tape',
                        'airloop_duration_ms': '212000',
                        'airloop_yt_id': 'dQw4w9WgXcQ',
                      },
                    },
                  ],
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            if (request.method == 'GET' &&
                q.contains("'legacy-airloop-folder' in parents") &&
                q.contains("name = 'airloop_backup.json'")) {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'files': <Map<String, Object?>>[
                    <String, Object?>{
                      'id': 'legacy-backup-1',
                      'name': 'airloop_backup.json',
                      'trashed': false,
                      'parents': <String>['legacy-airloop-folder'],
                    },
                  ],
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            if (request.method == 'GET' &&
                request.url.path.endsWith('/files/legacy-backup-1') &&
                request.url.queryParameters['alt'] == 'media') {
              return http.Response(
                '{"schemaVersion":5,"playlists":[{"name":"AirLoop Mix","tracks":[]}]}',
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            return http.Response(
              'Unexpected: ${request.method} ${request.url}',
              400,
            );
          },
        )..initialCachedFolderId = 'empty-flute-folder';

        final GoogleDriveStorageProvider provider = GoogleDriveStorageProvider(
          sessionSource: session,
        );

        // Even if cold launch reads cached empty folder ID first, ensureRootFolder
        // must verify against Drive and recover the populated AirLoop Music folder.
        final CloudAccountProfile? current = await provider.getCurrentAccount();
        expect(current?.rootFolderId, 'empty-flute-folder');

        final String folderId = await provider.ensureRootFolder();
        expect(folderId, 'legacy-airloop-folder');
        expect(await session.getCachedRootFolderId(), 'legacy-airloop-folder');
        expect(adoptedPatchBody?['name'], AppConfig.cloudFolderName);
        expect(adoptedPatchBody?['appProperties'], <String, String>{
          'airloop_root': 'true',
          AppConfig.rootFolderAppPropertyKey:
              AppConfig.rootFolderAppPropertyValue,
        });
        expect(emptyFluteFolderTrashed, isTrue);

        final List<CloudAudioFile> audioFiles = await provider.listAudioFiles();
        expect(audioFiles, hasLength(1));
        expect(audioFiles.single.title, 'Legacy Aurora Song');
        expect(audioFiles.single.artist, 'Legacy Artist');
        expect(audioFiles.single.album, 'AirLoop Tape');
        expect(audioFiles.single.durationMs, 212000);
        expect(
          audioFiles.single.sourceUrl,
          'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
        );

        final String? restoredJson = await provider.loadMetadataFile(
          fileName: AppConfig.playlistsBackupFileName,
        );
        expect(restoredJson, contains('AirLoop Mix'));
      },
    );

    test(
      'ensureRootFolder adopts lone legacy AirLoop Music folder and renames to Flute Music',
      () async {
        Map<String, Object?>? adoptedPatchBody;

        final _FakeSessionSource session = _FakeSessionSource(
          clientHandler: (http.Request request) async {
            final String q = request.url.queryParameters['q'] ?? '';
            if (request.method == 'GET' &&
                q.contains('application/vnd.google-apps.folder')) {
              return http.Response(
                jsonEncode(<String, Object?>{
                  'files': <Map<String, Object?>>[
                    <String, Object?>{
                      'id': 'only-airloop-folder',
                      'name': 'AirLoop Music',
                      'trashed': false,
                      'appProperties': <String, String>{
                        'airloop_root': 'true',
                      },
                    },
                  ],
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            if (request.method == 'PATCH' &&
                request.url.path.endsWith('/files/only-airloop-folder')) {
              adoptedPatchBody =
                  jsonDecode(request.body) as Map<String, Object?>;
              return http.Response(
                jsonEncode(<String, Object?>{
                  'id': 'only-airloop-folder',
                  'name': AppConfig.cloudFolderName,
                  'appProperties': adoptedPatchBody?['appProperties'],
                }),
                200,
                headers: <String, String>{'content-type': 'application/json'},
              );
            }

            return http.Response(
              'Unexpected: ${request.method} ${request.url}',
              400,
            );
          },
        );

        final GoogleDriveStorageProvider provider = GoogleDriveStorageProvider(
          sessionSource: session,
        );

        final String folderId = await provider.ensureRootFolder();
        expect(folderId, 'only-airloop-folder');
        expect(adoptedPatchBody?['name'], AppConfig.cloudFolderName);
        expect(adoptedPatchBody?['appProperties'], <String, String>{
          'airloop_root': 'true',
          AppConfig.rootFolderAppPropertyKey:
              AppConfig.rootFolderAppPropertyValue,
        });
      },
    );
  });
}

class _MemorySecureStorage implements SecureStorageService {
  final Map<String, String> _values = <String, String>{};

  @override
  Future<void> clearAll() async => _values.clear();

  @override
  Future<void> delete({required String key}) async => _values.remove(key);

  @override
  Future<String?> read({required String key}) async => _values[key];

  @override
  Future<void> write({required String key, required String value}) async {
    _values[key] = value;
  }
}

class _FakeGoogleSignInAccount implements GoogleSignInAccount {
  @override
  String get id => 'gmail-user-42';

  @override
  String get email => 'picked@gmail.com';

  @override
  String? get displayName => 'Picked User';

  @override
  String? get photoUrl => null;

  @override
  GoogleSignInAuthentication get authentication =>
      const GoogleSignInAuthentication(idToken: null);

  @override
  GoogleSignInAuthorizationClient get authorizationClient =>
      _FakeAuthorizationClient();
}

class _FakeAuthorizationClient implements GoogleSignInAuthorizationClient {
  @override
  Future<GoogleSignInClientAuthorization?> authorizationForScopes(
    List<String> scopes,
  ) async =>
      const GoogleSignInClientAuthorization(accessToken: 'picker-access-token');

  @override
  Future<GoogleSignInClientAuthorization> authorizeScopes(
    List<String> scopes,
  ) async =>
      const GoogleSignInClientAuthorization(accessToken: 'picker-access-token');

  @override
  Future<GoogleSignInServerAuthorization?> authorizeServer(
    List<String> scopes,
  ) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeGoogleSignInSdk implements GoogleSignIn {
  int initializeCalls = 0;
  int authenticateCalls = 0;
  int lightweightCalls = 0;
  int signOutCalls = 0;
  int disconnectCalls = 0;

  @override
  Future<void> initialize({
    String? clientId,
    String? serverClientId,
    String? nonce,
    String? hostedDomain,
  }) async {
    initializeCalls += 1;
  }

  @override
  Future<GoogleSignInAccount> authenticate({
    List<String> scopeHint = const <String>[],
  }) async {
    authenticateCalls += 1;
    return _FakeGoogleSignInAccount();
  }

  @override
  Future<GoogleSignInAccount?>? attemptLightweightAuthentication({
    bool reportAllExceptions = false,
  }) {
    lightweightCalls += 1;
    return Future<GoogleSignInAccount?>.value(_FakeGoogleSignInAccount());
  }

  @override
  Future<void> signOut() async {
    signOutCalls += 1;
  }

  @override
  Future<void> disconnect() async {
    disconnectCalls += 1;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

String _extractMultipartBase64Body(String rawBody) {
  final RegExpMatch? match = RegExp(
    r'Content-Transfer-Encoding:\s*base64\r?\n\r?\n([A-Za-z0-9+/=\r\n]+?)\r?\n--',
  ).firstMatch(rawBody);
  if (match == null) {
    return rawBody;
  }
  final String cleaned = match.group(1)!.replaceAll(RegExp(r'\s+'), '');
  return utf8.decode(base64.decode(cleaned));
}
