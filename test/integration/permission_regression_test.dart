@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:filebrowser_mobile/src/api/filebrowser_client.dart';
import 'package:filebrowser_mobile/src/auth/auth_controller.dart';
import 'package:filebrowser_mobile/src/ui/batch_ops.dart';
import 'package:filebrowser_mobile/src/data/preferences_store.dart';
import 'package:filebrowser_mobile/src/transfers/chunked_upload_task.dart';
import 'package:filebrowser_mobile/src/transfers/transfer_record.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _base = Platform.environment['FB_TEST_URL'] ?? 'http://localhost:8080';

// Keep one login per synthetic account within Quantum's normal IP rate limit.
final _sessions = <String, AuthController>{};

Future<AuthController> _login(String username) async {
  final previous = _sessions[username];
  if (previous != null) {
    await previous.switchSource('files');
    return previous;
  }
  SharedPreferences.setMockInitialValues({});
  FlutterSecureStorage.setMockInitialValues({});
  final auth = AuthController(prefs: await PreferencesStore.create());
  _sessions[username] = auth;
  await auth.beginSetup(
    baseUrl: _base,
    username: username,
    password: 'admin12345',
    confirmHttp: true,
  );
  if (auth.stage == AuthStage.needsSource) await auth.selectSource('files');
  expect(auth.stage, AuthStage.authenticated);
  return auth;
}

Matcher _http(int status) => throwsA(
  isA<DioException>().having(
    (e) => e.response?.statusCode,
    'HTTP status',
    status,
  ),
);

Future<void> _post(
  FileBrowserClient client,
  String path,
  String data, {
  bool override = false,
}) async {
  final bytes = utf8.encode(data);
  await Dio().postUri<void>(
    client.uploadUri(path, override: override),
    data: Stream.value(bytes),
    options: Options(
      followRedirects: false,
      headers: {
        ...client.authHeaders,
        Headers.contentLengthHeader: bytes.length,
      },
      contentType: 'application/octet-stream',
    ),
  );
}

void main() {
  tearDownAll(() {
    for (final auth in _sessions.values) {
      auth.dispose();
    }
  });
  final stamp = DateTime.now().microsecondsSinceEpoch;
  test(
    'a real minimal JWT and writable source do not show read-only',
    () async {
      final auth = await _login('admin');
      final client = auth.client!;
      final claims = jsonDecode(
        utf8.decode(
          base64Url.decode(base64Url.normalize(client.token!.split('.')[1])),
        ),
      ) as Map;
      expect(
        claims.containsKey('permissions') || claims.containsKey('Permissions'),
        isFalse,
      );
      final path = '/perm_probe_$stamp';
      await client.makeDirectory(path);
      await client.delete(path);
      expect(auth.permissions.create, isTrue);
      expect(auth.permissions.modify, isTrue);
      expect(auth.permissions.delete, isTrue);
    },
  );

  // Only tool/permission_fixture.py supplies these disposable test accounts.
  if (Platform.environment['FB_TEST_PERMISSIONS'] != '1' ||
      Uri.parse(_base).host != '127.0.0.1') {
    return;
  }

  test('admin grants cannot override a read-only source', () async {
    final auth = await _login('admin');
    await auth.switchSource('frozen');
    final access = auth.permissions;
    expect(access.known && access.download, isTrue);
    expect(access.create || access.modify || access.delete, isFalse);
    await expectLater(auth.client!.makeDirectory('/denied'), _http(403));
  });

  test('nested scope paths are relative, and switching drops writes', () async {
    final auth = await _login('writer');
    final client = auth.client!;
    final names = (await client.listDirectory('/')).items.map((e) => e.name);
    expect(names, contains('alpha.txt'));
    expect(names, isNot(contains('Photos')));
    expect(
      auth.permissions.create &&
          auth.permissions.modify &&
          auth.permissions.delete,
      isTrue,
    );
    final path = '/writer-$stamp';
    await client.makeDirectory(path);
    final admin = await _login('admin');
    expect(await admin.client!.resourceExists('/Documents$path'), isTrue);
    expect(await admin.client!.resourceExists(path), isFalse);
    await auth.switchSource('vault');
    expect(auth.permissions.known, isTrue);
    expect(
      auth.permissions.create ||
          auth.permissions.modify ||
          auth.permissions.delete,
      isFalse,
    );
    await expectLater(client.makeDirectory(path), _http(403));
    await auth.switchSource('files');
    expect(auth.permissions.delete, isTrue);
    await client.delete(path);
  });

  test(
    'actual read-only user can read but the server refuses changes',
    () async {
      final auth = await _login('reader');
      final client = auth.client!;
      expect(auth.permissions.known && auth.permissions.download, isTrue);
      expect(
        auth.permissions.create ||
            auth.permissions.modify ||
            auth.permissions.delete,
        isFalse,
      );
      expect(await client.downloadBytes('/alpha.txt'), utf8.encode('alpha\n'));
      await expectLater(client.makeDirectory('/forbidden'), _http(403));
      await expectLater(client.delete('/alpha.txt'), _http(403));
      expect(await client.resourceExists('/alpha.txt'), isTrue);
    },
  );

  test(
    'active session loses writes after a real revocation and renewal',
    () async {
      final auth = await _login('reader');
      final admin = (await _login('admin')).client!;
      final client = auth.client!;
      await auth.switchSource('vault');
      expect(auth.permissions.create, isFalse);
      final api = Dio(
        BaseOptions(followRedirects: false, headers: admin.authHeaders),
      );
      final user = '$_base/api/users?username=reader';
      final data = (await api.get<Map<String, dynamic>>(user)).data!;
      final scopes = (data['scopes'] as List).cast<Map<String, dynamic>>();
      final vault = scopes.firstWhere((s) => s['name'] == 'vault');
      Future<void> allowCreation(bool grant) async {
        (vault['permissions'] as Map<String, dynamic>)['create'] = grant;
        await api.patch<void>(
          user,
          data: {
            'which': ['scopes'],
            'data': {'scopes': scopes},
          },
          options: Options(headers: {'X-Password': 'admin12345'}),
        );
      }

      await allowCreation(true);
      try {
        await auth.refreshPermissions();
        expect(auth.permissions.create, isTrue);
        await client.makeDirectory('/granted-$stamp');
      } finally {
        await allowCreation(false);
      }
      await client.ensureFreshSession(margin: const Duration(days: 365));
      expect(auth.client, same(client));
      expect(auth.permissions.known, isTrue);
      expect(auth.permissions.create, isFalse);
      await expectLater(client.makeDirectory('/revoked-$stamp'), _http(403));
      await auth.switchSource('files');
    },
  );

  test('create, download, move/rename and delete are independent', () async {
    final creator = await _login('creator');
    final renamer = await _login('renamer');
    final eraser = await _login('eraser');
    final restricted = await _login('nodownload');
    expect(creator.permissions.copy, isTrue);
    expect(creator.permissions.modify || creator.permissions.delete, isFalse);
    expect(renamer.permissions.modify, isTrue);
    expect(renamer.permissions.delete || renamer.permissions.create, isFalse);
    expect(eraser.permissions.delete, isTrue);
    expect(eraser.permissions.modify || eraser.permissions.create, isFalse);
    expect(restricted.permissions.create, isTrue);
    expect(
      restricted.permissions.download || restricted.permissions.copy,
      isFalse,
    );
    final path = '/independent-$stamp.txt';
    await creator.client!.copy('/alpha.txt', path);
    await expectLater(creator.client!.delete(path), _http(403));
    // Quantum reports an all-failed PATCH as 500 with per-item errors.
    final refused = throwsA(
      isA<DioException>().having(
        (e) => e.response?.data.toString().contains('not allowed') ?? false,
        'operation denied',
        true,
      ),
    );
    await expectLater(creator.client!.rename(path, '/denied.txt'), refused);
    await expectLater(restricted.client!.copy(path, '/denied.txt'), refused);
    expect(await creator.client!.resourceExists('/denied.txt'), isFalse);
    await renamer.client!.rename(path, '/renamed-$stamp.txt');
    await renamer.client!.move('/renamed-$stamp.txt', '/Reports$path');
    await expectLater(renamer.client!.delete('/Reports$path'), _http(403));
    await eraser.client!.delete('/Reports$path');
    expect(await creator.client!.resourceExists('/Reports$path'), isFalse);
  });

  test('rename never silently replaces a different file', () async {
    final creator = (await _login('creator')).client!;
    final renamer = (await _login('renamer')).client!;
    final incoming = '/incoming-$stamp.txt';
    final existing = '/existing-$stamp.txt';
    await _post(creator, incoming, 'incoming');
    await _post(creator, existing, 'original');
    await renamer.rename(incoming, existing);
    expect(await creator.resourceExists(incoming), isFalse);
    expect(await creator.downloadBytes(existing), utf8.encode('original'));
    expect(
      await creator.downloadBytes('/existing-$stamp(1).txt'),
      utf8.encode('incoming'),
    );
  });

  test(
    'copy and move version a conflict and require modify to replace',
    () async {
      final creator = await _login('creator');
      final writer = await _login('writer');
      final mover = await _login('renamer');
      final client = writer.client!;
      final name = 'collision-$stamp.txt';
      final path = '/$name';
      final dest = '/Reports$path';
      await _post(client, path, 'incoming');
      await _post(client, dest, 'existing');
      final item = (await client.listDirectory('/')).items
          .firstWhere((i) => i.name == name);
      Future<BatchResult> transfer(
        AuthController auth,
        TransferOp op,
        ConflictChoice choice,
      ) => runTransferBatch(
        client: auth.client!,
        op: op,
        items: [item],
        destDir: '/Reports',
        allowed: () => op == TransferOp.copy
            ? auth.permissions.copy
            : auth.permissions.modify,
        canReplace: () => auth.permissions.modify,
        onConflict: (_, target) async {
          expect(target, dest);
          return choice;
        },
      );
      final blocked = await transfer(
        creator,
        TransferOp.copy,
        ConflictChoice.overwrite,
      );
      expect(blocked.aborted, isTrue);
      final copy = await transfer(
        creator,
        TransferOp.copy,
        ConflictChoice.keepBoth,
      );
      expect(copy.succeeded, 1);
      final versioned = '/Reports/collision-$stamp(1).txt';
      expect(await client.downloadBytes(versioned), utf8.encode('incoming'));
      expect(await client.downloadBytes(dest), utf8.encode('existing'));
      final moved = await transfer(
        mover,
        TransferOp.move,
        ConflictChoice.overwrite,
      );
      expect(moved.succeeded, 1);
      expect(await client.resourceExists(path), isFalse);
      expect(await client.downloadBytes(dest), utf8.encode('incoming'));
      await client.delete(versioned);
      await client.delete(dest);
    },
  );

  test(
    'binary POST denies create-only replacement and preserves original bytes',
    () async {
      final creator = (await _login('creator')).client!;
      final writer = (await _login('writer')).client!;
      final path = '/post-$stamp.txt';
      await _post(creator, path, 'original');
      await expectLater(_post(creator, path, 'unexpected'), _http(409));
      await expectLater(
        _post(creator, path, 'unexpected', override: true),
        _http(403),
      );
      expect(await writer.downloadBytes(path), utf8.encode('original'));
      await _post(writer, path, 'replaced', override: true);
      expect(await creator.downloadBytes(path), utf8.encode('replaced'));
      await writer.delete(path);
    },
  );

  test('real two-chunk upload preserves conflicts and honors modify', () async {
    final creator = (await _login('creator')).client!;
    final writer = (await _login('writer')).client!;
    final path = '/large-$stamp.bin';
    final dir = await Directory.systemTemp.createTemp('upload-scope-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/fixture.bin');
    final bytes = Uint8List(defaultUploadChunkSize + 137);
    Future<void> run(
      FileBrowserClient client,
      bool overwrite,
      String? expectedError,
    ) async {
      final task = ChunkedUploadTask(
        client: client,
        remotePath: path,
        localFilePath: file.path,
        id: 'test-${DateTime.now().microsecondsSinceEpoch}',
        override: overwrite,
        // On a rejected offset-zero POST, Go may close the socket before
        // consuming a 10 MiB request. Send a short first chunk to observe
        // the precise HTTP denial. Successful transfers use the app default.
        chunkSize: expectedError == null ? defaultUploadChunkSize : 65536,
        maxAttempts: 1,
      );
      try {
        await task.start();
        expect(
          task.snapshot.status,
          expectedError == null
              ? TransferStatus.complete
              : TransferStatus.failed,
        );
        expect(task.snapshot.errorMessage, expectedError);
      } finally {
        task.dispose();
      }
    }

    bytes[0] = 1;
    await file.writeAsBytes(bytes);
    await run(creator, false, null);
    bytes[0] = 2;
    bytes.last = 7;
    await file.writeAsBytes(bytes);
    await run(creator, false, 'HTTP 409');
    await run(creator, true, 'Upload permission or source changed.');
    // Exercise the server's independent denial too, without the UI grants.
    final direct = FileBrowserClient(baseUrl: creator.baseUrl)
      ..adoptToken(creator.token!)
      ..setSource(creator.source!);
    addTearDown(direct.endSession);
    await run(direct, true, 'HTTP 403');
    final original = await writer.downloadBytes(path);
    expect(original.length, bytes.length);
    expect([original.first, original.last], [1, 0]);
    await run(writer, true, null);
    final replacement = await creator.downloadBytes(path);
    expect(replacement.length, bytes.length);
    expect([replacement.first, replacement.last], [2, 7]);
    await writer.delete(path);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
