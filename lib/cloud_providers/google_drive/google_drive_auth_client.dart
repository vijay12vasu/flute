import 'package:google_sign_in/google_sign_in.dart';
import 'package:googleapis/drive/v3.dart' as drive;
import 'package:http/http.dart' as http;

import '../../core/security/secure_storage_service.dart';
import '../cloud_models.dart';
import '../cloud_storage_provider.dart';

/// Narrow OAuth scope permitted by Flute for Google Drive access.
const List<String> fluteGoogleDriveScopes = <String>[
  drive.DriveApi.driveFileScope,
];

/// Public Web OAuth 2.0 Client ID (`serverClientId`) used when initializing
/// `GoogleSignIn.instance`. Never store any client secret in client code.
const String fluteGoogleDriveServerClientId = String.fromEnvironment(
  'FLUTE_GOOGLE_SERVER_CLIENT_ID',
  defaultValue: '155132134501-8a0dg4kpia9td21tfpptd7du047t20p3.apps.googleusercontent.com',
);

/// Abstraction over Google Sign-In session & token lifecycle so
/// [GoogleDriveStorageProvider] can be tested without platform channels.
abstract interface class GoogleDriveSessionSource {
  /// Authenticates interactively and ensures the `drive.file` scope is granted.
  Future<CloudAccountProfile> signIn();

  /// Attempts to silently restore a previously authenticated session.
  Future<CloudAccountProfile?> restoreSession();

  /// Signs out and clears persisted Google Drive session metadata.
  Future<void> signOut();

  /// Returns a cached locked root folder ID if stored locally, or `null`.
  Future<String?> getCachedRootFolderId();

  /// Caches the locked root folder ID in secure storage.
  Future<void> cacheRootFolderId(String folderId);

  /// Returns a valid OAuth access token for `drive.file`, refreshing silently
  /// when [forceRefresh] is `true`. Set [allowInteractive] to `true` only for
  /// explicit user-triggered sign-in/re-consent actions.
  Future<String> getAccessToken({
    bool forceRefresh = false,
    bool allowInteractive = false,
  });

  /// Returns locally persisted [CloudAccountProfile] metadata if the user did
  /// not explicitly sign out, or `null`.
  Future<CloudAccountProfile?> getPersistedAccountProfile();

  /// Creates an [http.Client] configured with bearer auth and 401 refresh.
  Future<http.Client> createAuthenticatedHttpClient();
}

/// Production [GoogleDriveSessionSource] backed by `google_sign_in` (`7.x`)
/// and [SecureStorageService].
class GoogleSignInDriveSessionSource implements GoogleDriveSessionSource {
  /// Creates a [GoogleSignInDriveSessionSource].
  GoogleSignInDriveSessionSource({
    required this._secureStorage,
    GoogleSignIn? googleSignIn,
    http.Client Function()? baseHttpClientFactory,
    this.clientId,
    this.serverClientId = fluteGoogleDriveServerClientId,
  }) : _googleSignIn = googleSignIn ?? GoogleSignIn.instance,
       _baseHttpClientFactory = baseHttpClientFactory ?? http.Client.new;

  static const String _keyAccountId = 'flute_gdrive_account_id';
  static const String _keyEmail = 'flute_gdrive_email';
  static const String _keyDisplayName = 'flute_gdrive_display_name';
  static const String _keyRootFolderId = 'flute_gdrive_root_folder_id';
  static const String _keyExplicitLogout = 'flute_gdrive_explicit_logout';

  final SecureStorageService _secureStorage;
  final GoogleSignIn _googleSignIn;
  final http.Client Function() _baseHttpClientFactory;

  /// Optional platform OAuth client ID override.
  final String? clientId;

  /// Optional server OAuth client ID override.
  final String? serverClientId;

  bool _initialized = false;
  GoogleSignInAccount? _currentAccount;
  String? _cachedAccessToken;

  Future<void> _ensureInitialized() async {
    if (_initialized) {
      return;
    }
    await _googleSignIn.initialize(
      clientId: clientId,
      serverClientId: serverClientId,
    );
    _initialized = true;
  }

  @override
  Future<CloudAccountProfile> signIn() async {
    await _ensureInitialized();
    try {
      final GoogleSignInAccount account = await _googleSignIn.authenticate(
        scopeHint: fluteGoogleDriveScopes,
      );
      _currentAccount = account;

      final GoogleSignInClientAuthorization authz =
          await account.authorizationClient.authorizationForScopes(
            fluteGoogleDriveScopes,
          ) ??
          await account.authorizationClient.authorizeScopes(
            fluteGoogleDriveScopes,
          );
      _cachedAccessToken = authz.accessToken;

      await _secureStorage.delete(key: _keyExplicitLogout);
      await _persistAccountMetadata(account);
      final String? cachedFolderId = await getCachedRootFolderId();

      return _toProfile(account, rootFolderId: cachedFolderId);
    } on GoogleSignInException catch (error) {
      throw CloudStorageException(
        error.description ?? 'Google Sign-In failed (${error.code.name}).',
        code: 'google_sign_in_${error.code.name}',
        cause: error,
      );
    } catch (error) {
      if (error is CloudStorageException) {
        rethrow;
      }
      throw CloudStorageException(
        'Unexpected error during Google Sign-In.',
        code: 'google_sign_in_failed',
        cause: error,
      );
    }
  }

  @override
  Future<CloudAccountProfile?> restoreSession() async {
    await _ensureInitialized();
    try {
      final String? loggedOut = await _secureStorage.read(
        key: _keyExplicitLogout,
      );
      if (loggedOut == 'true') {
        return null;
      }

      final GoogleSignInAccount? account = _currentAccount;
      if (account != null) {
        final GoogleSignInClientAuthorization? authz = await account
            .authorizationClient
            .authorizationForScopes(fluteGoogleDriveScopes);
        if (authz != null) {
          _cachedAccessToken = authz.accessToken;
        }
        await _persistAccountMetadata(account);
        final String? cachedFolderId = await getCachedRootFolderId();
        return _toProfile(account, rootFolderId: cachedFolderId);
      }

      // Cold launch / background restore: never invoke
      // `_googleSignIn.attemptLightweightAuthentication()`, which triggers Android's
      // Credential Manager account chooser UI on startup. Return persisted
      // metadata directly and refresh OAuth tokens silently on demand.
      return await getPersistedAccountProfile();
    } on GoogleSignInException {
      return await getPersistedAccountProfile();
    }
  }

  @override
  Future<void> signOut() async {
    await _ensureInitialized();
    _currentAccount = null;
    _cachedAccessToken = null;
    try {
      await _googleSignIn.signOut();
    } catch (_) {
      // Ignore SDK sign-out errors if no active session exists.
    }
    try {
      await _googleSignIn.disconnect();
    } catch (_) {
      // Best-effort disconnect clears cached Credential Manager chooser hint.
    }
    await _secureStorage.delete(key: _keyAccountId);
    await _secureStorage.delete(key: _keyEmail);
    await _secureStorage.delete(key: _keyDisplayName);
    await _secureStorage.delete(key: _keyRootFolderId);
    await _secureStorage.write(key: _keyExplicitLogout, value: 'true');
  }

  @override
  Future<String?> getCachedRootFolderId() {
    return _secureStorage.read(key: _keyRootFolderId);
  }

  @override
  Future<void> cacheRootFolderId(String folderId) {
    return _secureStorage.write(key: _keyRootFolderId, value: folderId);
  }

  @override
  Future<CloudAccountProfile?> getPersistedAccountProfile() async {
    final String? loggedOut = await _secureStorage.read(
      key: _keyExplicitLogout,
    );
    if (loggedOut == 'true') {
      return null;
    }
    final String? accountId = await _secureStorage.read(key: _keyAccountId);
    final String? email = await _secureStorage.read(key: _keyEmail);
    if (accountId == null ||
        accountId.isEmpty ||
        email == null ||
        email.isEmpty) {
      return null;
    }
    final String? displayName = await _secureStorage.read(key: _keyDisplayName);
    final String? folderId = await _secureStorage.read(key: _keyRootFolderId);
    return CloudAccountProfile(
      providerType: CloudProviderType.googleDrive,
      accountId: accountId,
      email: email,
      displayName: displayName,
      rootFolderId: folderId,
    );
  }

  @override
  Future<String> getAccessToken({
    bool forceRefresh = false,
    bool allowInteractive = false,
  }) async {
    await _ensureInitialized();
    final String? loggedOut = await _secureStorage.read(
      key: _keyExplicitLogout,
    );
    if (loggedOut == 'true') {
      throw const CloudStorageException(
        'No authenticated Google Drive session. Please sign in first.',
        code: 'not_authenticated',
      );
    }

    GoogleSignInAccount? account = _currentAccount;
    if (account == null) {
      final CloudAccountProfile? persisted = await getPersistedAccountProfile();
      if (persisted == null) {
        throw const CloudStorageException(
          'No authenticated Google Drive session. Please sign in first.',
          code: 'not_authenticated',
        );
      }
    }

    final GoogleSignInAuthorizationClient authClient =
        account?.authorizationClient ?? _googleSignIn.authorizationClient;

    if (forceRefresh && _cachedAccessToken != null) {
      await authClient.clearAuthorizationToken(
        accessToken: _cachedAccessToken!,
      );
      _cachedAccessToken = null;
    }

    if (!forceRefresh && _cachedAccessToken != null) {
      return _cachedAccessToken!;
    }

    try {
      final GoogleSignInClientAuthorization? silentAuth = await authClient
          .authorizationForScopes(fluteGoogleDriveScopes);
      if (silentAuth != null) {
        _cachedAccessToken = silentAuth.accessToken;
        return silentAuth.accessToken;
      }
    } on GoogleSignInException {
      // Fall through to allowInteractive handling.
    }

    if (!allowInteractive) {
      throw const CloudStorageException(
        'Google Drive token needs sign-in refresh.',
        code: 'token_refresh_failed',
      );
    }

    try {
      if (account == null) {
        final CloudAccountProfile profile = await signIn();
        if (_cachedAccessToken != null) {
          return _cachedAccessToken!;
        }
        account = _currentAccount;
        if (account == null) {
          throw CloudStorageException(
            'Could not refresh token for ${profile.email}.',
            code: 'token_refresh_failed',
          );
        }
      }
      final GoogleSignInClientAuthorization interactiveAuth = await account
          .authorizationClient
          .authorizeScopes(fluteGoogleDriveScopes);
      _cachedAccessToken = interactiveAuth.accessToken;
      return interactiveAuth.accessToken;
    } on GoogleSignInException catch (error) {
      throw CloudStorageException(
        error.description ?? 'Failed to refresh Google Drive access token.',
        code: 'token_refresh_failed',
        cause: error,
      );
    }
  }

  @override
  Future<http.Client> createAuthenticatedHttpClient() async {
    // Ensure a valid token exists before returning the client.
    await getAccessToken();
    return BearerAuthHttpClient(
      inner: _baseHttpClientFactory(),
      tokenProvider: getAccessToken,
    );
  }

  Future<void> _persistAccountMetadata(GoogleSignInAccount account) async {
    await _secureStorage.write(key: _keyAccountId, value: account.id);
    await _secureStorage.write(key: _keyEmail, value: account.email);
    if (account.displayName != null) {
      await _secureStorage.write(
        key: _keyDisplayName,
        value: account.displayName!,
      );
    } else {
      await _secureStorage.delete(key: _keyDisplayName);
    }
  }

  CloudAccountProfile _toProfile(
    GoogleSignInAccount account, {
    String? rootFolderId,
  }) {
    return CloudAccountProfile(
      providerType: CloudProviderType.googleDrive,
      accountId: account.id,
      email: account.email,
      displayName: account.displayName,
      rootFolderId: rootFolderId,
    );
  }
}

/// HTTP client wrapper injecting `Authorization: Bearer <token>` and retrying
/// once on HTTP 401 after forcing a silent token refresh.
class BearerAuthHttpClient extends http.BaseClient {
  /// Creates a [BearerAuthHttpClient].
  BearerAuthHttpClient({required this._inner, required this._tokenProvider});

  final http.Client _inner;
  final Future<String> Function({bool forceRefresh}) _tokenProvider;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final String token = await _tokenProvider();
    request.headers['Authorization'] = 'Bearer $token';

    final http.StreamedResponse response = await _inner.send(request);
    if (response.statusCode != 401 || request is! http.Request) {
      return response;
    }

    await response.stream.drain<void>();
    final String refreshedToken = await _tokenProvider(forceRefresh: true);
    final http.Request retry = http.Request(request.method, request.url)
      ..headers.addAll(request.headers)
      ..headers['Authorization'] = 'Bearer $refreshedToken'
      ..bodyBytes = request.bodyBytes
      ..followRedirects = request.followRedirects
      ..maxRedirects = request.maxRedirects
      ..persistentConnection = request.persistentConnection;

    return _inner.send(retry);
  }

  @override
  void close() {
    _inner.close();
    super.close();
  }
}
