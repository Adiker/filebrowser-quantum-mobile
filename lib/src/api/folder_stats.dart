import 'dart:async';

import 'package:dio/dio.dart';

import 'filebrowser_client.dart';

class FolderLimit implements Exception {}

typedef FolderStats = ({int bytes, int count});

/// A bounded, sequential walk of visible children. Never publish partial totals.
Future<FolderStats> measureFolder(
  FileBrowserClient client,
  String path,
  CancelToken cancel,
) async {
  final revision = client.sourceRevision;
  final pending = [path];
  var directories = 1;
  var count = 0;
  var bytes = 0;
  final deadline = Timer(const Duration(seconds: 45), cancel.cancel);

  void checkSession() {
    if (cancel.isCancelled ||
        client.sourceRevision != revision ||
        !client.isAuthenticated) {
      throw const SessionExpiredException();
    }
  }

  try {
    while (pending.isNotEmpty) {
      checkSession();
      final parent = pending.removeLast();
      final listing = await client.listDirectory(parent, cancelToken: cancel);
      checkSession();
      if (!listing.isDir) throw const FormatException();
      count += listing.items.length;
      if (count > 10000) throw FolderLimit();
      final names = <String>{};
      for (final item in listing.items) {
        final name = item.name;
        if (name.isEmpty ||
            name == '.' ||
            name == '..' ||
            name.contains('/') ||
            !names.add(name)) {
          throw const FormatException();
        }
        if (item.isDir) {
          if (++directories > 100) throw FolderLimit();
          // Never follow an arbitrary child path supplied by a listing.
          pending.add('${parent.endsWith('/') ? parent : '$parent/'}$name/');
        } else {
          if (item.size < 0) throw const FormatException();
          bytes += item.size;
        }
      }
      if (pending.isNotEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
    }
    return (bytes: bytes, count: count);
  } finally {
    deadline.cancel();
  }
}
