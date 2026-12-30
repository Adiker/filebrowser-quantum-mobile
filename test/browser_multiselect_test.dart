import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:filebrowser_mobile/src/api/filebrowser_client.dart';
import 'package:filebrowser_mobile/src/api/models.dart';
import 'package:filebrowser_mobile/src/auth/auth_controller.dart';
import 'package:filebrowser_mobile/src/data/preferences_store.dart';
import 'package:filebrowser_mobile/src/transfers/transfer_service.dart';
import 'package:filebrowser_mobile/src/ui/browser_screen.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';

import 'support/permissions.dart';
import 'support/l10n.dart';
import 'support/mock_adapter.dart';

class _BatchTransfers extends TransferService {
  final paths = <String>[];

  @override
  Future<String?> upload({
    required FileBrowserClient client,
    required String remotePath,
    required String localFilePath,
    required bool Function() canStart,
    bool override = false,
  }) async {
    expect(canStart(), isTrue);
    paths.add(remotePath);
    return paths.length == 1 ? null : 'queued';
  }
}

class _FakeAuth extends AuthController {
  _FakeAuth(this._client, this._user, PreferencesStore prefs)
      : super(prefs: prefs);
  final FileBrowserClient _client;
  final FbUser _user;
  @override
  FileBrowserClient? get client => _client;
  @override
  FbUser? get user => _user;
}

ResponseBody _listing(RequestOptions _) => MockAdapter.json({
      'path': '/',
      'name': '/',
      'size': 0,
      'isDir': true,
      'items': [
        {'path': '/a.txt', 'name': 'a.txt', 'size': 10, 'isDir': false},
        {'path': '/b.txt', 'name': 'b.txt', 'size': 30, 'isDir': false},
      ],
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    // Stub the share plugin so BrowserScreen.initState's intake is inert.
    ReceiveSharingIntent.setMockValues(
        initialMedia: const [], mediaStream: const Stream.empty());
  });

  /// Builds the screen and returns the adapter so tests can count DELETEs.
  Future<MockAdapter> pumpBrowser(
    WidgetTester tester, {
    FbUser? account,
    TransferService? transfers,
    bool list = false,
    bool folder = false,
    Map<String, Object> settings = const {},
  }) async {
    SharedPreferences.setMockInitialValues({
      if (list) 'pref_view_mode': 'list',
      ...settings,
    });
    final prefs = await PreferencesStore.create();
    final adapter = MockAdapter((o) {
      if (o.method == 'DELETE') return MockAdapter.text('');
      if (folder) {
        final root = o.uri.queryParameters['path'] == '/';
        return MockAdapter.json({
          'path': root ? '/' : '/docs/',
          'type': 'directory',
          if (root)
            'folders': [
              {'name': 'docs', 'type': 'directory'},
            ],
          if (!root)
            'files': [
              {'name': 'note', 'size': 17},
            ],
        });
      }
      return _listing(o);
    });
    final client =
        FileBrowserClient(baseUrl: 'https://demo.example.com', adapter: adapter)
          ..adoptToken('tok')
          ..setSource('files');
    final auth = _FakeAuth(client, account ?? testUser(), prefs);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<PreferencesStore>.value(value: prefs),
          // Untracked service (no init() -> no platform channels) satisfies the
          // app bar's transfers badge lookup.
          Provider<TransferService>(create: (_) => transfers ?? TransferService()),
          ChangeNotifierProvider<AuthController>.value(value: auth),
        ],
        child: l10nWrap(const BrowserScreen()),
      ),
    );
    await tester.pumpAndSettle();
    return adapter;
  }

  testWidgets('shared batch reports a blocked file and queues the next one',
      (tester) async {
    ReceiveSharingIntent.setMockValues(
      initialMedia: [
        for (final name in ['one.txt', 'two.txt'])
          SharedMediaFile(path: '/tmp/$name', type: SharedMediaType.file),
      ],
      mediaStream: const Stream.empty(),
    );
    final transfers = _BatchTransfers();
    await pumpBrowser(tester, transfers: transfers);
    await tester.tap(find.text('Upload here'));
    await tester.pumpAndSettle();
    expect(transfers.paths, ['/one.txt', '/two.txt']);
    expect(find.textContaining('skipped 1'), findsOneWidget);
    expect(find.textContaining('upload permissions'), findsOneWidget);
  });

  testWidgets('list folder uses remapped left swipe and loads only on demand', (
    tester,
  ) async {
    final adapter = await pumpBrowser(
      tester,
      list: true,
      folder: true,
      settings: {'swipe_left': 'details', 'swipe_right': 'off'},
    );
    final row = find.byType(ListTile).first;
    await tester.drag(row, const Offset(120, 0));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    await tester.drag(row, const Offset(-120, 0));
    await tester.pumpAndSettle();
    expect(find.text('/docs/'), findsOneWidget);
    expect(adapter.requests, hasLength(1));
    await tester.tap(find.text('Calculate size and count'));
    await tester.pumpAndSettle();
    expect(find.text('17 B'), findsOneWidget);
    expect(adapter.requests, hasLength(2));
    expect(adapter.requests.last.uri.queryParameters['source'], 'files');
  });

  testWidgets(
    'single grid selection exposes labelled Details only for one item',
    (tester) async {
      final adapter = await pumpBrowser(tester);
      await tester.longPress(find.text('a.txt'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Details'));
      await tester.pumpAndSettle();
      expect(find.text('/a.txt'), findsOneWidget);
      expect(find.text('files'), findsOneWidget);
      expect(adapter.requests, hasLength(1));
      Navigator.of(tester.element(find.text('/a.txt'))).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.select_all));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Details'), findsNothing);
    },
  );

  testWidgets(
    'list swipes show details and require confirmation before delete',
    (tester) async {
      final adapter = await pumpBrowser(tester, list: true);
      final row = find.byType(ListTile).first;
      await tester.drag(row, const Offset(140, 0));
      await tester.pumpAndSettle();
      expect(find.text('/a.txt'), findsOneWidget);
      Navigator.of(tester.element(find.text('/a.txt'))).pop();
      await tester.pumpAndSettle();
      await tester.drag(row, const Offset(-140, 0));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(adapter.requests.where((r) => r.method == 'DELETE'), isEmpty);
    },
  );

  testWidgets('edge, scroll, short drag and multiselect skip list gestures', (
    tester,
  ) async {
    final inset = 64 * tester.view.devicePixelRatio;
    tester.view.systemGestureInsets = FakeViewPadding(
      left: inset,
      right: inset,
    );
    addTearDown(tester.view.resetSystemGestureInsets);
    await pumpBrowser(tester, list: true);
    final row = find.byType(ListTile).first;
    final y = tester.getCenter(row).dy;
    for (final x in [5.0, 48.0, 752.0, 795.0]) {
      await tester.dragFrom(Offset(x, y), Offset(x < 400 ? 140 : -140, 0));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing, reason: 'start x = $x');
    }
    await tester.drag(row, const Offset(45, 0));
    await tester.drag(row, const Offset(80, -200));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    await tester.longPress(row);
    await tester.pumpAndSettle();
    await tester.drag(row, const Offset(140, 0));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('1 selected'), findsOneWidget);
  });

  testWidgets('read-only row has accessible actions with both gestures off', (
    tester,
  ) async {
    await pumpBrowser(
      tester,
      list: true,
      settings: {'swipe_left': 'off', 'swipe_right': 'off'},
      account: testUser(
        create: false,
        modify: false,
        delete: false,
        share: false,
      ),
    );
    final row = find.byType(ListTile).first;
    for (final x in [-140.0, 140.0]) {
      await tester.drag(row, Offset(x, 0));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
    }
    final menu = find.byTooltip('Quick actions').first;
    expect(
      tester.getSemantics(menu),
      isSemantics(
        isButton: true,
        isEnabled: true,
        hasEnabledState: true,
        hasTapAction: true,
        isFocusable: true,
        tooltip: 'Quick actions',
      ),
    );
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(find.text('Delete'), findsNothing);
    expect(find.text('Rename'), findsNothing);
    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    expect(find.text('View, Download'), findsOneWidget);
  });

  testWidgets('long-press enters selection mode; close exits it',
      (tester) async {
    await pumpBrowser(tester);

    // Normal mode: FAB present, no contextual title.
    expect(find.byIcon(Icons.add), findsOneWidget);
    expect(find.text('1 selected'), findsNothing);

    await tester.longPress(find.text('a.txt'));
    await tester.pumpAndSettle();

    // Contextual app bar + bottom action bar appear; FAB hidden.
    expect(find.text('1 selected'), findsOneWidget);
    expect(find.byIcon(Icons.add), findsNothing);
    expect(find.text('Delete'), findsOneWidget); // bottom bar label

    // Close exits selection mode.
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsNothing);
    expect(find.byIcon(Icons.add), findsOneWidget);
  });

  testWidgets('select-all then batch delete calls the client once per item',
      (tester) async {
    final adapter = await pumpBrowser(tester);

    await tester.longPress(find.text('a.txt'));
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);

    // Select all -> both items.
    await tester.tap(find.byIcon(Icons.select_all));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);

    // Delete -> confirm.
    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pumpAndSettle();
    expect(find.text('Delete 2 item(s)?'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();

    final deletes = adapter.requests.where((r) => r.method == 'DELETE');
    expect(deletes.length, 2);
    // Selection mode is dismissed after the batch completes.
    expect(find.text('2 selected'), findsNothing);
  });

  testWidgets('rename action renames the single selected item via PATCH',
      (tester) async {
    final adapter = await pumpBrowser(tester);

    await tester.longPress(find.text('a.txt'));
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);

    // Rename is offered (and enabled) for a single selection.
    await tester.tap(find.byIcon(Icons.drive_file_rename_outline));
    await tester.pumpAndSettle();
    expect(find.text('Rename'), findsWidgets); // dialog title + button

    await tester.enterText(find.byType(TextField), 'renamed.txt');
    await tester.tap(find.widgetWithText(FilledButton, 'Rename'));
    await tester.pumpAndSettle();

    final patches = adapter.requests.where((r) => r.method == 'PATCH').toList();
    expect(patches.length, 1);
    // The rename action travels in the JSON body, not the query string.
    expect(patches.single.data, contains('"action":"rename"'));
    // Selection mode is dismissed once rename runs.
    expect(find.text('1 selected'), findsNothing);
  });

  testWidgets('rename is disabled when multiple items are selected',
      (tester) async {
    await pumpBrowser(tester);

    await tester.longPress(find.text('a.txt'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.select_all));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);

    // Tapping Rename with >1 selected is inert (no dialog).
    await tester.tap(find.byIcon(Icons.drive_file_rename_outline));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AlertDialog, 'Rename'), findsNothing);
  });

  testWidgets('delete is disabled without delete permission', (tester) async {
    await pumpBrowser(tester, account: testUser(delete: false));

    await tester.longPress(find.text('a.txt'));
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);

    // The Delete action is present but inert (no confirm dialog appears).
    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pumpAndSettle();
    expect(find.text('Delete 1 item(s)?'), findsNothing);
  });

  testWidgets('delete-only can delete but cannot rename or create',
      (tester) async {
    final adapter = await pumpBrowser(tester,
        account: testUser(create: false, modify: false));
    expect(find.byIcon(Icons.add), findsNothing);
    await tester.longPress(find.text('a.txt'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(adapter.requests.where((r) => r.method == 'DELETE'), hasLength(1));
  });

  testWidgets('copy requires download even when creation is allowed',
      (tester) async {
    await pumpBrowser(tester, account: testUser(download: false));
    await tester.longPress(find.text('a.txt'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy'));
    await tester.pumpAndSettle();
    expect(find.text('Copy here'), findsNothing);
  });

  for (final move in [true, false]) {
    final action = move ? 'Move' : 'Copy';
    testWidgets('$action destination and conflict respect independent grants',
        (tester) async {
      final adapter = await pumpBrowser(tester,
          account: testUser(create: !move, modify: move, delete: false));
      await tester.longPress(find.text('a.txt'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
      expect(find.text('New folder'), move ? findsNothing : findsOneWidget);
      await tester.tap(find.text('$action here'));
      await tester.pumpAndSettle();
      expect(find.text('Keep both'), findsOneWidget);
      expect(find.text('Overwrite'), move ? findsOneWidget : findsNothing);
      await tester.tap(find.text('Skip'));
      await tester.pumpAndSettle();
      expect(adapter.requests.where((r) => r.method == 'PATCH'), isEmpty);
    });
  }
}
