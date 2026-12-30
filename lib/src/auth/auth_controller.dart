import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:local_auth/local_auth.dart';

import '../api/filebrowser_client.dart';
import '../api/models.dart';
import '../data/preferences_store.dart';
import 'secure_store.dart';

enum AuthStage {
  /// No stored credentials — show the setup form (server URL + credentials).
  needsSetup,

  /// Credentials exist; waiting for biometric unlock.
  locked,

  /// Logged in, but the server exposes several sources and none is remembered —
  /// the user must pick one before browsing.
  needsSource,

  /// A valid JWT is held and a source is selected; the file browser is usable.
  authenticated,

  /// A biometric/network step is in flight.
  busy,
}

/// Orchestrates: stored credentials -> biometric gate -> direct login -> source
/// selection -> authenticated session.
///
/// Login is a direct `POST /api/auth/login`, so a fresh token can always be
/// minted from the credentials in secure storage. The JWT is cached and kept
/// alive via renew; on an unrecoverable session we simply log in again.
class AuthController extends ChangeNotifier {
  AuthController({
    required this._prefs,
    SecureStore? store,
    LocalAuthentication? localAuth,
    this._onForget,
    FileBrowserClient Function(String)? clientFactory,
  })  : _store = store ?? SecureStore(),
        _localAuth = localAuth ?? LocalAuthentication(),
        _clientFactory =
            clientFactory ?? ((url) => FileBrowserClient(baseUrl: url));

  final PreferencesStore _prefs;
  final SecureStore _store;
  final LocalAuthentication _localAuth;
  final FileBrowserClient Function(String) _clientFactory;

  /// Invoked on "sign out & forget" so dependent services (e.g. the transfer
  /// service's persisted task database, which caches auth headers) can wipe
  /// any session state they hold outside secure storage.
  final Future<void> Function()? _onForget;

  AuthStage _stage = AuthStage.busy;
  AuthStage get stage => _stage;

  String? _error;
  String? get error => _error;

  /// True only when the latest login failed at the connection or TLS layer.
  bool _loginConnectionFailed = false;
  bool get loginConnectionFailed => _loginConnectionFailed;

  FileBrowserClient? _client;
  FileBrowserClient? get client => _client;

  FbUser? _user;
  FbUser? get user => _user;

  FbPermissions get permissions =>
      user?.permissions ?? const FbPermissions.unknown();

  /// Capture before displaying a dialog. Its result only applies to that
  /// session and source, even if another account has the same file names.
  ({FileBrowserClient? client, String? source, int? revision}) get target =>
      (client: client, source: client?.source, revision: client?.sourceRevision);

  Object _credentialsId = Object();
  int _session = 0;
  int _lookup = 0;
  Future<void>? _freshness;

  // A plugin write already in flight cannot be cancelled by a session
  // counter. Order it before a lock, a wipe or the next account's credentials.
  Future<void> _writes = Future<void>.value();

  Future<void> _persist(Future<void> Function() write) {
    final result = _writes.then((_) => write());
    // The caller receives the error. A failed write must not block a wipe.
    _writes = result.catchError((Object _) {});
    return result;
  }

  // Detach callbacks before any asynchronous login, lock or account switch.
  int _resetSession() {
    _session++;
    _freshness = null;
    _lookup++;
    _client?.endSession();
    _client = null;
    _user = null;
    _availableSources = const [];
    return _session;
  }

  @override
  void dispose() {
    _resetSession();
    super.dispose();
  }

  List<String> _availableSources = const [];

  /// Source names offered on the [AuthStage.needsSource] selector.
  List<String> get availableSources => _availableSources;

  Future<void> bootstrap() async {
    final session = _resetSession();
    _setStage(AuthStage.busy);
    await _writes;
    final saved = await _store.hasCredentials;
    if (session != _session) return;
    _stage = saved ? AuthStage.locked : AuthStage.needsSetup;
    notifyListeners();
  }

  Future<bool> hasHttpConsent(String baseUrl) async {
    final normalized = FileBrowserClient(baseUrl: baseUrl).baseUrl;
    await _writes;
    return _store.hasHttpConsent(normalized);
  }

  /// First-run: persist the server URL + credentials, then log in directly.
  Future<void> beginSetup({
    required String baseUrl,
    required String username,
    required String password,
    bool confirmHttp = false,
  }) async {
    final session = _resetSession();
    _setStage(AuthStage.busy);
    _credentialsId = Object();
    final String normalized;
    try {
      normalized = FileBrowserClient(baseUrl: baseUrl).baseUrl;
    } catch (e) {
      _fail('Invalid server URL: ${_friendly(e)}', AuthStage.needsSetup);
      return;
    }
    await _writes;
    if (session != _session) return;
    if (Uri.parse(normalized).scheme == 'http' &&
        !confirmHttp &&
        !await _store.hasHttpConsent(normalized)) {
      if (session != _session) return;
      _fail('Confirm the unencrypted connection before signing in.',
          AuthStage.needsSetup);
      return;
    }
    if (session != _session) return;
    await _persist(() async {
      // Never leave the previous JWT alongside partially updated credentials.
      await _store.clearJwt();
      if (Uri.parse(normalized).scheme == 'http') {
        await _store.setHttpConsent(normalized);
      }
      await _store.save(
          baseUrl: normalized, username: username, password: password);
    });
    if (session != _session) return;
    await _loginAndSelectSource(normalized, username, password,
        onFailure: AuthStage.needsSetup);
  }

  /// Biometric unlock -> reuse a still-valid cached JWT, else log in directly.
  Future<bool> unlockWithBiometrics() async {
    if (_stage == AuthStage.busy) return false;
    final session = _resetSession();
    _setStage(AuthStage.busy);
    try {
      final supported = await _localAuth.isDeviceSupported();
      if (session != _session) return false;
      if (supported) {
        final ok = await _localAuth.authenticate(
          localizedReason: 'Unlock File Browser',
          persistAcrossBackgrounding: true,
          biometricOnly: false, // allow device PIN/pattern fallback
        );
        if (session != _session) return false;
        if (!ok) {
          _fail('Biometric authentication was cancelled.', AuthStage.locked);
          return false;
        }
      }
      await _writes;
      if (session != _session) return false;
      final creds = await _store.read();
      if (session != _session) return false;
      if (creds == null) {
        _stage = AuthStage.needsSetup;
        notifyListeners();
        return false;
      }

      if (Uri.parse(creds.baseUrl).scheme == 'http' &&
          !await _store.hasHttpConsent(creds.baseUrl)) {
        if (session != _session) return false;
        _fail(
            'HTTP connection requires confirmation. Use a different server to set it up again.',
            AuthStage.locked);
        return false;
      }

      // Reuse a cached token while it is still valid; otherwise log in again.
      final cached = await _store.readJwt();
      if (session != _session) return false;
      if (cached != null && FileBrowserClient.isTokenValid(cached)) {
        final client = _clientFactory(creds.baseUrl)..adoptToken(cached);
        _wireClient(client);
        _user = FbUser(username: creds.username);
        // This unlock owns recovery until discovery finishes. The normal
        // expiry callback would start a competing session while still busy.
        client.onSessionExpired = null;
        try {
          await _resolveSource(client);
          if (session != _session) return false;
          client.onSessionExpired = _handleSessionExpired;
          return _unlocked;
        } on DioException catch (error) {
          if (session != _session) return false;
          if (error.response?.statusCode != 401) rethrow;
          client.endSession();
          _client = null;
          _user = null;
          await _persist(_store.clearJwt);
          if (session != _session) return false;
        }
      }

      await _loginAndSelectSource(creds.baseUrl, creds.username, creds.password,
          onFailure: AuthStage.locked);
      return session == _session && _unlocked;
    } catch (e) {
      if (session != _session) return false;
      _fail('Unlock failed: ${_friendly(e)}', AuthStage.locked);
      return false;
    }
  }

  bool get _unlocked =>
      _stage == AuthStage.authenticated || _stage == AuthStage.needsSource;

  /// Confirms the source the user picked on the [AuthStage.needsSource] selector.
  Future<void> selectSource(String name) async {
    final active = _client;
    if (active == null || !_availableSources.contains(name)) return;
    await switchSource(name);
    if (_client == active && active.source == name) {
      _availableSources = const [];
      _setStage(AuthStage.authenticated);
    }
  }

  /// Changes the browsing source without replacing the authenticated session.
  Future<void> switchSource(String name) async {
    final active = client;
    if (active == null || active.source == name) return;
    _freshness = null;
    active.setSource(name);
    // Invalidate the previous source immediately, before storage or network I/O.
    await Future.wait([
      refreshPermissions(),
      _persist(() => _prefs.setSourceName(name)),
    ]);
  }

  /// Re-read both the source mask and the current account. Discard older
  /// responses even when the user switches away and back to the same source.
  Future<void> refreshPermissions({FbSource? sourceInfo}) async {
    final active = _client;
    final name = active?.source;
    final username = _user?.username;
    if (active == null || name == null || username == null) return;
    final token = active.token;
    final request = ++_lookup;
    _user = FbUser(username: username);
    notifyListeners();
    FbPermissions grants;
    try {
      grants =
          await active.permissionsFor(username, name, sourceInfo: sourceInfo);
    } catch (_) {
      // An unavailable profile is not evidence of read-only access.
      return;
    }
    if (request != _lookup ||
        !identical(_client, active) ||
        token != active.token ||
        name != active.source) {
      return;
    }
    _user = FbUser(username: username, permissions: grants);
    notifyListeners();
  }

  Future<void> signOut({bool forget = false}) async {
    if (forget) _credentialsId = Object();
    final session = _resetSession();
    _setStage(AuthStage.busy);
    await _persist(() async {
      if (forget) {
        await _store.clear();
        await _prefs.setSourceName(null);
        await _onForget?.call();
      } else {
        await _store.clearJwt();
      }
    });
    if (session == _session) {
      _setStage(forget ? AuthStage.needsSetup : AuthStage.locked);
    }
  }

  /// On-demand session freshness check: renews the cached JWT if the server
  /// asked us to or it is nearing expiry. Call on screen resume and when a
  /// transfer is enqueued. A hard failure re-runs the direct login via
  /// [onSessionExpired] (no relock, no loop).
  Future<void> ensureFreshSession() {
    // Returning from Android's picker can trigger both resume and upload.
    // Wait for the same refresh so neither observes the other's pending state.
    final pending = _freshness;
    if (pending != null) return pending;
    final future = _refreshSession();
    _freshness = future;
    return future.whenComplete(() {
      if (identical(_freshness, future)) _freshness = null;
    });
  }

  Future<void> _refreshSession() async {
    final client = _client;
    if (client == null) return;
    try {
      final previous = client.token;
      await client.ensureFreshSession();
      if (client == _client && previous == client.token) {
        await refreshPermissions();
      }
    } on SessionExpiredException {
      // onSessionExpired already re-ran the direct login.
    } catch (_) {
      // Transient network errors keep the current session; the 401 path will
      // handle a genuinely dead token on the next authenticated request.
    }
  }

  /// Logs in directly with [username]/[password] against [baseUrl], caches the
  /// JWT, and resolves the browsing source. Failures land on [onFailure] with a
  /// human-readable error.
  Future<void> _loginAndSelectSource(
    String baseUrl,
    String username,
    String password, {
    required AuthStage onFailure,
  }) async {
    final session = _session;
    try {
      final client = _clientFactory(baseUrl);
      final FbUser user;
      try {
        user = await client.login(username, password);
      } on DioException catch (e) {
        if (session != _session) return;
        _loginConnectionFailed = e.type == DioExceptionType.connectionError ||
            e.type == DioExceptionType.connectionTimeout ||
            e.type == DioExceptionType.receiveTimeout ||
            e.type == DioExceptionType.sendTimeout ||
            e.type == DioExceptionType.badCertificate ||
            (e.type == DioExceptionType.unknown &&
                (e.error is SocketException || e.error is TlsException));
        rethrow;
      }
      if (session != _session) return;
      _wireClient(client);
      _user = user;
      final token = client.token!;
      await _persist(() => _store.saveJwt(token));
      if (session == _session) await _resolveSource(client);
    } catch (e) {
      if (session != _session) return;
      if (_client != null) {
        _resetSession();
      }
      _fail('Sign in failed: ${_friendly(e)}', onFailure);
    }
  }

  /// Picks the source [client] will browse: restore a remembered choice, else
  /// auto-select when there is exactly one, else route to the selector.
  Future<void> _resolveSource(FileBrowserClient client) async {
    final saved = _prefs.sourceName;
    Map<String, FbSource> sources;
    try {
      sources = await client.listSources();
    } catch (error) {
      if (_client != client) return;
      if (error is DioException && error.response?.statusCode == 401) rethrow;
      // Can't enumerate sources (e.g. permissions): fall back to a remembered
      // choice if any, then browse — a missing source just yields empty calls.
      if (saved != null) client.setSource(saved);
      _setStage(AuthStage.authenticated);
      return;
    }
    if (_client != client) return;
    final selected =
        sources[saved] ?? (sources.length == 1 ? sources.values.single : null);
    if (selected != null) {
      client.setSource(selected.name);
      if (selected.name != saved) {
        await _persist(() => _prefs.setSourceName(selected.name));
      }
      if (_client != client) return;
      await refreshPermissions(sourceInfo: selected);
    } else if (sources.isNotEmpty) {
      _availableSources = sources.keys.toList();
      _setStage(AuthStage.needsSource);
      return;
    }
    if (_client == client) _setStage(AuthStage.authenticated);
  }

  void _wireClient(FileBrowserClient client) {
    _client = client;
    client.uploadOwner = _credentialsId;
    client.pendingSessionRefresh = () => _freshness;
    client.canUpload = (overwrite) =>
        _client == client && permissions.canUpload(overwrite: overwrite);
    client.canReplace = () => _client == client && permissions.modify;
    client.onTokenChanged = (token) async {
      if (_client != client) return;
      await Future.wait([
        _persist(() => _store.saveJwt(token)),
        refreshPermissions(),
      ]);
    };
    client.onAccessDenied = () => unawaited(refreshPermissions());
    client.onSessionExpired = _handleSessionExpired;
  }

  /// Re-run the direct login from stored credentials, without looping if
  /// source discovery itself gets another 401.
  Future<void> _handleSessionExpired() async {
    final resolving = _stage == AuthStage.busy;
    final session = _resetSession();
    _setStage(AuthStage.busy);
    await _persist(_store.clearJwt);
    if (session != _session) return;
    if (resolving) {
      _setStage(AuthStage.locked);
      return;
    }
    final creds = await _store.read();
    if (session != _session) return;
    if (creds == null) {
      _stage = AuthStage.needsSetup;
      notifyListeners();
      return;
    }
    if (Uri.parse(creds.baseUrl).scheme == 'http' &&
        !await _store.hasHttpConsent(creds.baseUrl)) {
      if (session != _session) return;
      _fail('HTTP connection requires confirmation.', AuthStage.locked);
      return;
    }
    if (session != _session) return;
    await _loginAndSelectSource(creds.baseUrl, creds.username, creds.password,
        onFailure: AuthStage.locked);
  }

  void _setStage(AuthStage s) {
    _stage = s;
    _error = null;
    _loginConnectionFailed = false;
    notifyListeners();
  }

  void _fail(String message, AuthStage fallback) {
    _error = message;
    _stage = _client != null ? AuthStage.authenticated : fallback;
    notifyListeners();
  }

  String _friendly(Object e) {
    final s = e.toString();
    return s.length > 160 ? '${s.substring(0, 160)}…' : s;
  }
}
