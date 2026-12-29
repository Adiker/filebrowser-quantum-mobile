import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:filebrowser_mobile/src/api/filebrowser_client.dart';
import 'package:filebrowser_mobile/src/api/models.dart';
import 'package:filebrowser_mobile/src/transfers/chunked_upload_task.dart';
import 'package:filebrowser_mobile/src/transfers/transfer_record.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:filebrowser_mobile/src/transfers/transfer_service.dart';

import 'support/permissions.dart';

void main() {
  group('permission checks before transfer dispatch', () {
    final client = FileBrowserClient(baseUrl: 'https://test.invalid/q')
      ..setSource('files');
    final transfers = TransferService();
    final writer = testUser().permissions;
    final creator = testUser(modify: false, delete: false).permissions;

    TaskTransferRecord failed(Task task) => TaskTransferRecord(
        task: task, taskStatus: TaskStatus.failed, progress: 0);

    bool retry(Uri url, FbPermissions access) => transfers.canContinue(
        failed(UploadTask(url: url.toString(), filename: 'a', post: 'binary')),
        client,
        access);

    test('re-checks source, server, override and create on native retries', () {
      final fresh = client.uploadUri('/a');
      final existing = client.uploadUri('/a', override: true);
      expect(retry(fresh, creator), isTrue);
      expect(retry(existing, creator), isFalse);
      expect(retry(existing, writer), isTrue);
      expect(retry(existing, testUser(create: false).permissions), isFalse);
      expect(retry(fresh, const FbPermissions.unknown()), isFalse);
      expect(retry(fresh.replace(host: 'other.invalid'), writer), isFalse);
      expect(retry(fresh.replace(path: '/api/resources'), writer), isFalse);
      expect(
          retry(fresh.replace(query: '${fresh.query}&override=true'), writer),
          isFalse);
      client.setSource('other');
      expect(retry(fresh, writer), isFalse);
      client.setSource('files');
    });

    test('requires download to continue a download', () {
      final task = failed(DownloadTask(
          url: client.rawDownloadUri('/a').toString(), filename: 'a'));
      expect(transfers.canContinue(task, client, creator), isTrue);
      expect(
          transfers.canContinue(
              task, client, testUser(download: false).permissions),
          isFalse);
    });

    test('chunked task keeps its original source and session', () {
      final task = ChunkedUploadTask(
          client: client, remotePath: '/a', localFilePath: '/tmp/a', id: 'a');
      addTearDown(task.dispose);
      expect(task.belongsTo(client), isTrue);
      expect(
          task.belongsTo(
              FileBrowserClient(baseUrl: client.baseUrl)..setSource('files')),
          isFalse);
      client.setSource('other');
      expect(task.belongsTo(client), isFalse);
      client.setSource('files');
    });

    test('revocation while resolving a file stops both upload engines',
        () async {
      final dir = await Directory.systemTemp.createTemp('transfer-guard-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/source.bin');
      for (final size in [1, defaultUploadChunkSize + 1]) {
        final handle = await file.open(mode: FileMode.write);
        await handle.truncate(size);
        await handle.close();
        var current = writer;
        final result = transfers.upload(
          client: client,
          localFilePath: file.path,
          remotePath: '/a',
          token: 'synthetic',
          override: true,
          canStart: () => current.canUpload(overwrite: true),
        );
        current = creator;
        expect(await result, isNull);
      }
    });
  });

  group('sharedDownloadsSubdir', () {
    test('a path under a Downloads root yields the trailing sub-path', () {
      expect(sharedDownloadsSubdir('/storage/emulated/0/Download/Trips/2024'),
          'Trips/2024');
      expect(sharedDownloadsSubdir('/storage/emulated/0/Downloads/Trips'),
          'Trips');
    });

    test('the Downloads root itself maps to the collection root', () {
      expect(sharedDownloadsSubdir('/storage/emulated/0/Download'), '');
      expect(sharedDownloadsSubdir('/storage/emulated/0/Downloads'), '');
    });

    test('matching is case-insensitive and uses the last Download segment', () {
      expect(sharedDownloadsSubdir('/storage/emulated/0/download/a'), 'a');
      expect(sharedDownloadsSubdir('/Download/old/Download/new'), 'new');
    });

    test('a non-Downloads location nests under the chosen folder name', () {
      expect(sharedDownloadsSubdir('/storage/emulated/0/Documents/Stuff'),
          'Stuff');
    });

    test('an empty path maps to the collection root', () {
      expect(sharedDownloadsSubdir(''), '');
    });
  });
}
