import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:filebrowser_mobile/src/ui/status_screen.dart';
import 'package:provider/provider.dart';
import 'package:filebrowser_mobile/src/api/filebrowser_client.dart';
import 'package:filebrowser_mobile/src/api/models.dart';
import 'package:filebrowser_mobile/src/auth/auth_controller.dart';
import 'package:filebrowser_mobile/src/auth/secure_store.dart';
import 'package:filebrowser_mobile/src/data/preferences_store.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/l10n.dart';
import 'support/mock_adapter.dart';

class _NoBiometrics extends LocalAuthentication {
  @override
  Future<bool> isDeviceSupported() async => false;
}

String _token(String id, {bool staleClaims = false}) {
  final claims = {
    'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 7200,
    'iss': 'Quantum',
    'jti': id,
    if (staleClaims)
      'Permissions': {'create': true, 'modify': true, 'delete': true},
  };
  return 'header.${base64Url.encode(utf8.encode(jsonEncode(claims)))}.signature';
}

Map<String, dynamic> _scope(
  String source, {
  bool write = false,
  String root = '/',
}) => {
  'name': source,
  'scope': root,
  'permissions': {
    'view': true,
    'download': true,
    'create': write,
    'modify': write,
    'delete': write,
  },
};

Map<String, dynamic> _self(String name, List<Object> scopes) => {
  'username': name,
  'permissions': {'admin': true, 'modify': true},
  'scopes': scopes,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Quantum file permissions', () {
    FbPermissions parse(List<Object> scopes, {bool? readOnly = false}) =>
        FbPermissions.fromSelf(
          _self('alice', scopes),
          username: 'alice',
          source: FbSource(name: 'files', readOnly: readOnly),
        );

    test('first matching source wins, nested scope is an API root', () {
      final flags = parse([
        _scope('other'),
        _scope('files', root: '/team/alice', write: true),
        _scope('files'),
      ]);
      expect(
        flags.create && flags.modify && flags.delete && flags.copy,
        isTrue,
      );
      final inverse = parse([
        _scope('files'),
        _scope('files', root: '/sub', write: true),
      ]);
      expect(inverse.known && inverse.view, isTrue);
      expect(inverse.modify || inverse.create || inverse.delete, isFalse);
    });

    test('sharing needs an explicit grant and a non-private source', () {
      final self = _self('alice', [_scope('files')]);
      bool shared(bool? isPrivate) => FbPermissions.fromSelf(
        self,
        username: 'alice',
        source: FbSource.fromJson('files', {
          'readOnly': false,
          'private': isPrivate,
        }),
      ).share;
      expect(shared(false), isFalse);
      self['permissions'] = {'share': true};
      expect(shared(null), isFalse);
      expect(shared(true), isFalse);
      expect(shared(false), isTrue);
    });

    test('source mask stops writes without disabling downloads', () {
      final flags = parse([_scope('files', write: true)], readOnly: true);
      expect(flags.known && flags.download, isTrue);
      expect(
        flags.modify || flags.create || flags.delete || flags.copy,
        isFalse,
      );
    });

    test('no admin fallback for unverified, malformed or absent grants', () {
      for (final missing in [
        'view',
        'download',
        'modify',
        'create',
        'delete',
      ]) {
        final broken = _scope('files', write: true);
        (broken['permissions'] as Map).remove(missing);
        expect(parse([broken, _scope('files', write: true)]).known, isFalse);
      }
      for (final scopes in <List<Object>>[
        [],
        [_scope('FILES', write: true)],
        [_scope('files', root: '/../user', write: true)],
        [
          {'name': 'files', 'scope': '/'},
          _scope('files', write: true),
        ],
        [_scope('files', write: true)..['permissions'] = 'all'],
      ]) {
        final flags = parse(scopes);
        expect(
          flags.known ||
              flags.create ||
              flags.modify ||
              flags.delete ||
              flags.download,
          isFalse,
        );
      }
      expect(
        parse([_scope('files', write: true)], readOnly: null).known,
        isFalse,
      );
    });

    test('no view grant is distinct from read-only and unavailable', () {
      final scope = _scope('files', write: true);
      (scope['permissions'] as Map)['view'] = false;
      final flags = parse([scope]);
      expect(flags.known, isTrue);
      expect(
        flags.view ||
            flags.create ||
            flags.delete ||
            flags.modify ||
            flags.download,
        isFalse,
      );
    });
  });

  group('session transitions', () {
    late AuthController auth;
    late MockAdapter adapter;
    late SecureStore store;
    late PreferencesStore prefs;
    late Map<String, dynamic> profile;
    late Map<String, Object> sources;
    late int status;
    late String token;
    Completer<ResponseBody>? delayed;
    Completer<void>? started;
    late bool resourceDenied;
    late bool requireRenewal;

    Future<void> login([String username = 'alice']) => auth.beginSetup(
      baseUrl: 'https://test.invalid/fb',
      username: username,
      password: 'synthetic',
    );

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      prefs = await PreferencesStore.create();
      store = SecureStore();
      delayed = null;
      started = null;
      resourceDenied = false;
      requireRenewal = false;
      profile = _self('alice', [_scope('files', write: true), _scope('other')]);
      sources = {
        'files': {'readOnly': false},
      };
      status = 200;
      token = _token('login');
      adapter = MockAdapter((req) {
        switch (req.uri.path) {
          case '/fb/api/auth/login':
            return MockAdapter.text(token);
          case '/fb/api/auth/renew':
            return MockAdapter.text(_token('renewed'));
          case '/fb/api/settings':
            return MockAdapter.json({}, status: 403);
          case '/fb/api/settings/sources':
            return MockAdapter.json(sources);
          case '/fb/api/users':
            if (delayed != null) {
              final waiting = delayed!;
              delayed = null;
              started!.complete();
              return waiting.future;
            }
            return MockAdapter.json(profile, status: status);
          case '/fb/api/resources':
            if (requireRenewal) {
              requireRenewal = false;
              return MockAdapter.json({}, status: 401);
            }
            return MockAdapter.json({
              'path': '/',
              'name': '/',
              'isDir': true,
              'items': [],
            }, status: resourceDenied ? 403 : 200);
          default:
            throw StateError('Unexpected call');
        }
      });
      auth = AuthController(
        prefs: prefs,
        store: store,
        localAuth: _NoBiometrics(),
        clientFactory: (url) =>
            FileBrowserClient(baseUrl: url, adapter: adapter),
      );
    });
    tearDown(() => auth.dispose());

    testWidgets('Status updates on revocation, profile failure and recovery', (
      tester,
    ) async {
      await tester.runAsync(() => login());
      await tester.pumpWidget(
        ChangeNotifierProvider<AuthController>.value(
          value: auth,
          child: l10nWrap(StatusScreen(client: auth.client!)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Permissions: create, modify, delete'), findsOneWidget);
      profile = _self('alice', [_scope('files')]);
      await tester.runAsync(() => auth.refreshPermissions());
      await tester.pumpAndSettle();
      expect(find.text('Read-only'), findsOneWidget);
      status = 403;
      await tester.runAsync(() => auth.refreshPermissions());
      await tester.pumpAndSettle();
      expect(find.text('Permissions unavailable'), findsOneWidget);
      expect(find.text('Read-only'), findsNothing);
      status = 200;
      final scope = _scope('files');
      (scope['permissions'] as Map)['delete'] = true;
      profile = _self('alice', [scope]);
      await tester.runAsync(() => auth.refreshPermissions());
      await tester.pumpAndSettle();
      expect(find.text('Permissions: delete'), findsOneWidget);
    });

    test(
      'minimal login requests self with bearer and no redirect or source query',
      () async {
        await login();
        final req = adapter.requests.last;
        expect(
          req.uri.toString(),
          'https://test.invalid/fb/api/users?username=self',
        );
        expect(req.headers['Authorization'], 'Bearer $token');
        expect(req.followRedirects, isFalse);
        expect(auth.permissions.create, isTrue);
      },
    );

    test(
      'cached JWT unlock re-reads current grants rather than legacy claims',
      () async {
        await store.save(
          baseUrl: 'https://test.invalid/fb',
          username: 'alice',
          password: 'synthetic',
        );
        await store.saveJwt(_token('cache', staleClaims: true));
        profile = _self('alice', [_scope('files')]);
        await auth.bootstrap();
        expect(auth.stage, AuthStage.locked);
        expect(await auth.unlockWithBiometrics(), isTrue);
        expect(
          adapter.requests.any((r) => r.uri.path.endsWith('login')),
          isFalse,
        );
        expect(auth.permissions.known, isTrue);
        expect(auth.permissions.modify, isFalse);
      },
    );

    test(
      'no grants until selection, and refresh masks a newly read-only source',
      () async {
        sources['other'] = {'readOnly': false};
        await login();
        expect(auth.stage, AuthStage.needsSource);
        expect(auth.permissions.known, isFalse);
        await auth.selectSource('files');
        expect(auth.permissions.modify, isTrue);
        sources['files'] = {'readOnly': true};
        await auth.ensureFreshSession();
        expect(auth.permissions.known, isTrue);
        expect(auth.permissions.create, isFalse);
      },
    );

    test(
      '401 renew persists the JWT and revokes grants before replay',
      () async {
        await login();
        final client = auth.client!;
        profile = _self('alice', [_scope('files')]);
        requireRenewal = true;
        await client.listDirectory('/');
        expect(auth.permissions.known, isTrue);
        expect(auth.permissions.modify, isFalse);
        expect(client.token, isNot(token));
        expect(await store.readJwt(), client.token);
        expect(
          adapter.requests.where((r) => r.uri.path.endsWith('/users')),
          hasLength(2),
        );
      },
    );

    test(
      'self failure never renews recursively or falls back to a stale token',
      () async {
        token = _token('legacy', staleClaims: true);
        await login();
        for (status in [401, 403, 404, 500]) {
          await auth.refreshPermissions();
          expect(auth.stage, AuthStage.authenticated);
          expect(auth.permissions.known || auth.permissions.modify, isFalse);
        }
        expect(
          adapter.requests.any((r) => r.uri.path.endsWith('/renew')),
          isFalse,
        );
        status = 200;
        await auth.refreshPermissions();
        expect(auth.permissions.modify, isTrue);
      },
    );

    test(
      'denial clears cached grants immediately and discovers revocation',
      () async {
        await login();
        profile = _self('alice', [_scope('files')]);
        resourceDenied = true;
        final refreshed = Completer<void>();
        auth.addListener(() {
          if (auth.permissions.known &&
              !auth.permissions.modify &&
              !refreshed.isCompleted) {
            refreshed.complete();
          }
        });
        await expectLater(
          auth.client!.delete('/a'),
          throwsA(isA<DioException>()),
        );
        await refreshed.future.timeout(const Duration(seconds: 3));
        expect(auth.permissions.delete, isFalse);
      },
    );

    test(
      'picker resume and transfer wait for the same fresh permissions',
      () async {
        await login();
        final pending = delayed = Completer<ResponseBody>();
        started = Completer<void>();
        final resumed = auth.ensureFreshSession();
        await started!.future;
        final upload = auth.ensureFreshSession();
        expect(auth.permissions.known, isFalse);
        pending.complete(MockAdapter.json(profile));
        await Future.wait([resumed, upload]);
        expect(auth.permissions.create, isTrue);
        expect(
          adapter.requests.where((r) => r.uri.path.endsWith('/users')),
          hasLength(2),
        );
      },
    );

    test('an in-flight operation cannot follow a source switch', () async {
      await login();
      final client = auth.client!;
      sources['other'] = {'readOnly': false};
      final operations = [
        client.delete('/a'),
        client.makeDirectory('/b'),
        client.copy('/c', '/d'),
        client.move('/e', '/f'),
      ].map((op) => expectLater(op, throwsStateError)).toList();
      final switched = auth.switchSource('other');
      expect(auth.permissions.known, isFalse);
      await Future.wait([...operations, switched]);
      expect(
        adapter.requests.where((r) => r.uri.path.endsWith('/resources')),
        isEmpty,
      );
      expect(client.source, 'other');
      expect(auth.permissions.create, isFalse);
    });

    for (final change in [
      'other source',
      'same source refreshed',
      'different account',
      'lock',
    ]) {
      test('late self response cannot restore writes after $change', () async {
        await login();
        final old = profile;
        final pending = delayed = Completer<ResponseBody>();
        started = Completer<void>();
        final refresh = auth.refreshPermissions();
        await started!.future;
        expect(auth.permissions.known, isFalse);
        switch (change) {
          case 'other source':
            sources['other'] = {'readOnly': false};
            await auth.switchSource('other');
          case 'same source refreshed':
            profile = _self('alice', [_scope('files')]);
            await auth.refreshPermissions();
          case 'different account':
            profile = _self('bob', [_scope('files')]);
            await login('bob');
            expect(auth.user?.username, 'bob');
          case 'lock':
            await auth.signOut();
            expect(auth.stage, AuthStage.locked);
        }
        pending.complete(MockAdapter.json(old));
        await refresh;
        expect(auth.permissions.known, change != 'lock');
        expect(
          auth.permissions.create ||
              auth.permissions.modify ||
              auth.permissions.delete,
          isFalse,
        );
      });
    }
  });
}
