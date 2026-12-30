import 'dart:async';

import 'package:dio/dio.dart';
import 'package:filebrowser_mobile/src/api/filebrowser_client.dart';
import 'package:filebrowser_mobile/src/api/folder_stats.dart';
import 'package:filebrowser_mobile/src/api/models.dart';
import 'package:filebrowser_mobile/src/auth/auth_controller.dart';
import 'package:filebrowser_mobile/src/data/preferences_store.dart';
import 'package:filebrowser_mobile/src/ui/file_details_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/l10n.dart';
import 'support/mock_adapter.dart';
import 'support/permissions.dart';

FileBrowserClient _client(MockAdapter adapter) =>
    FileBrowserClient(baseUrl: 'https://example.test', adapter: adapter)
      ..adoptToken('test')
      ..setSource('files');

ResponseBody _tree(int folders) => MockAdapter.json({
  'type': 'directory',
  'folders': [
    for (var i = 0; i < folders; i++) {'name': 'sub$i', 'type': 'directory'},
  ],
  'files': [
    {'name': 'hello', 'size': 25},
  ],
});

class _Auth extends AuthController {
  _Auth(this.client, PreferencesStore prefs) : super(prefs: prefs);

  @override
  FileBrowserClient client;

  @override
  FbUser get user => testUser();

  void change(FileBrowserClient next) {
    client = next;
    notifyListeners();
  }
}

void main() {
  testWidgets('Details rejects a source round trip before the first frame', (
    tester,
  ) async {
    final adapter = MockAdapter((_) => _tree(0));
    final client = _client(adapter);
    await tester.pumpWidget(l10nWrap(const Scaffold(body: Text('browser'))));
    final closed = FileDetailsSheet.show(
      tester.element(find.text('browser')),
      resource: FbResource(path: '/dir/', name: 'dir', size: 0, isDir: true),
      client: client,
    );
    client
      ..setSource('vault')
      ..setSource('files');
    await tester.pumpAndSettle();
    expect(find.text(l10nEn.statusNoAccess), findsOneWidget);
    expect(find.text('/dir/'), findsNothing);
    expect(adapter.requests, isEmpty);
    Navigator.of(tester.element(find.text(l10nEn.statusNoAccess))).pop();
    await tester.pumpAndSettle();
    await closed;
  });

  test('large fan-out stops at root without requesting children', () async {
    final adapter = MockAdapter((_) => _tree(100));
    await expectLater(
      measureFolder(_client(adapter), '/folder', CancelToken()),
      throwsA(isA<FolderLimit>()),
    );
    expect(adapter.requests, hasLength(1));
  });

  test(
    'failed child aborts before other subtrees; no partial totals',
    () async {
      final adapter = MockAdapter(
        (request) => request.uri.queryParameters['path'] == '/folder'
            ? _tree(2)
            : MockAdapter.text('', status: 403),
      );
      await expectLater(
        measureFolder(_client(adapter), '/folder', CancelToken()),
        throwsA(isA<DioException>()),
      );
      expect(adapter.requests, hasLength(2));
    },
  );

  for (final change in [
    'Cancel',
    'source',
    'account',
    'close',
    'timeout',
    'finish',
  ]) {
    testWidgets('slow folder: $change', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final pending = Completer<ResponseBody>();
      final adapter = MockAdapter((_) => pending.future);
      final client = _client(adapter);
      final auth = _Auth(client, await PreferencesStore.create());
      await tester.pumpWidget(
        ChangeNotifierProvider<AuthController>.value(
          value: auth,
          child: l10nWrap(
            Scaffold(
              body: FileDetailsSheet(
                resource: FbResource(
                  path: '/dir/',
                  name: 'dir',
                  size: 0,
                  isDir: true,
                ),
                client: client,
              ),
            ),
          ),
        ),
      );
      expect(adapter.requests, isEmpty);
      final button = find.text('Calculate size and count');
      await tester.tap(button);
      await tester.tap(button);
      await tester.pump(const Duration(milliseconds: 100));
      expect(adapter.requests, hasLength(1));
      switch (change) {
        case 'Cancel':
          await tester.tap(find.text('Cancel'));
        case 'source':
          client.setSource('vault');
          auth.change(client);
        case 'account':
          auth.change(_client(adapter));
        case 'close':
          await tester.pumpWidget(const SizedBox());
        case 'timeout':
          await tester.pump(const Duration(seconds: 46));
      }
      if (change != 'finish') {
        expect(adapter.requests.single.cancelToken!.isCancelled, isTrue);
      }
      pending.complete(_tree(change == 'finish' ? 0 : 1));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 1));
      expect(adapter.requests, hasLength(1));
      expect(
        find.text('25 B'),
        change == 'finish' ? findsOneWidget : findsNothing,
      );
      if (change == 'finish') expect(find.text('1'), findsOneWidget);
      if (change == 'Cancel') expect(button, findsOneWidget);
      if (change == 'timeout') {
        expect(find.text('Could not read the entire folder.'), findsOneWidget);
      }
    });
  }
}
