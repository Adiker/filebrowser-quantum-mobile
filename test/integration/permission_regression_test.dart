@Tags(['integration'])
library;

import 'dart:io';

import 'package:filebrowser_mobile/src/auth/auth_controller.dart';
import 'package:filebrowser_mobile/src/data/preferences_store.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test(
    'a real minimal JWT and a writable source never show read-only',
    () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final auth = AuthController(prefs: await PreferencesStore.create());
      addTearDown(auth.dispose);
      await auth.beginSetup(
        baseUrl: Platform.environment['FB_TEST_URL'] ?? 'http://localhost:8080',
        username: 'admin',
        password: 'admin12345',
        confirmHttp: true,
      );
      if (auth.stage == AuthStage.needsSource) await auth.selectSource('files');
      expect(auth.stage, AuthStage.authenticated);
      final client = auth.client!;
      final path = '/perm_probe_${DateTime.now().microsecondsSinceEpoch}';
      await client.makeDirectory(path);
      await client.delete(path);
      expect(auth.permissions.create, isTrue);
      expect(auth.permissions.modify, isTrue);
      expect(auth.permissions.delete, isTrue);
    },
  );
}
