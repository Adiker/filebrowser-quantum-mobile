import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_localizations.dart';
import '../api/filebrowser_client.dart';
import '../api/folder_stats.dart';
import '../api/models.dart';
import '../auth/auth_controller.dart';

/// Zero-pads to two digits.
String _pad2(int n) => n.toString().padLeft(2, '0');

/// Humanises a modified timestamp to `yyyy-MM-dd HH:mm`, or the localized
/// "Unknown" when absent. PURE (no zone conversion here — callers pass an
/// already-local `DateTime`) so it is unit-testable; tests construct [loc] via
/// `lookupAppLocalizations`. See `file_details_test.dart`.
String formatModified(AppLocalizations loc, DateTime? dt) {
  if (dt == null) return loc.fileDetailsUnknown;
  return '${dt.year}-${_pad2(dt.month)}-${_pad2(dt.day)} '
      '${_pad2(dt.hour)}:${_pad2(dt.minute)}';
}

/// Android-gallery-style details bottom sheet for a single [FbResource].
///
/// Shows name, full server path (copyable), size, modified time, and type. The
/// sha256 checksum is computed ONLY when the user taps the button — auto-fetching
/// would force the server to hash the whole file. Reachable from the image
/// viewer, the video player, and the per-item action sheet.
class FileDetailsSheet extends StatefulWidget {
  FileDetailsSheet({super.key, required this.resource, required this.client})
    : _revision = client.sourceRevision;

  final int _revision;
  final FbResource resource;
  final FileBrowserClient client;

  /// Presents the sheet as a modal bottom sheet.
  static Future<void> show(
    BuildContext context, {
    required FbResource resource,
    required FileBrowserClient client,
  }) {
    // Bind the item to its source before the route builds on the next frame.
    final sheet = FileDetailsSheet(resource: resource, client: client);
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => sheet,
    );
  }

  @override
  State<FileDetailsSheet> createState() => _FileDetailsSheetState();
}

class _FileDetailsSheetState extends State<FileDetailsSheet> {
  AuthController? _auth;
  CancelToken? _request;
  FolderStats? _stats;
  String? _checksum;
  String? _error;

  bool get _current =>
      widget.client.isAuthenticated &&
      widget.client.sourceRevision == widget._revision &&
      (_auth == null ||
          (_auth!.client == widget.client && _auth!.permissions.view));

  @override
  void initState() {
    super.initState();
    _auth = context.read<AuthController?>()?..addListener(_sessionChanged);
  }

  void _sessionChanged() {
    if (!_current) _cancel();
    setState(() {});
  }

  void _cancel() {
    _request?.cancel();
    _request = null;
  }

  @override
  void dispose() {
    _auth?.removeListener(_sessionChanged);
    _cancel();
    super.dispose();
  }

  Future<void> _compute() async {
    if (_request != null || !_current) return;
    final token = CancelToken();
    final loc = AppLocalizations.of(context);
    setState(() {
      _request = token;
      _error = null;
    });
    try {
      final resource = widget.resource;
      if (resource.isDir) {
        final stats = await measureFolder(widget.client, resource.path, token);
        if (_request == token && _current) _stats = stats;
      } else {
        final sum = await widget.client.checksum(
          resource.path,
          cancelToken: token,
        );
        if (_request == token && _current) {
          _checksum = sum.isEmpty ? loc.fileDetailsChecksumEmpty : sum;
        }
      }
    } catch (error) {
      if (_request == token && _current) {
        _error = error is FolderLimit
            ? loc.folderLimit
            : widget.resource.isDir
            ? loc.folderFailed
            : loc.fileDetailsChecksumFailed(loc.fileDetailsUnknown);
      }
    } finally {
      if (mounted && _request == token) setState(() => _request = null);
    }
  }

  String _access(AppLocalizations loc) {
    final access = _auth?.permissions;
    if (access == null || !access.known) return loc.statusPermissionsUnknown;
    if (!access.view) return loc.statusNoAccess;
    return [
      loc.fileDetailsView,
      if (access.download) loc.actionDownload,
      if (access.create) loc.statusPermCreate,
      if (access.modify) loc.statusPermModify,
      if (access.delete) loc.statusPermDelete,
      if (access.share) loc.actionShare,
    ].join(', ');
  }

  void _copy(String value) {
    Clipboard.setData(ClipboardData(text: value));
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(AppLocalizations.of(context).fileDetailsCopied),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    if (!_current) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            _auth?.permissions.known == false
                ? loc.statusPermissionsUnknown
                : loc.statusNoAccess,
          ),
        ),
      );
    }
    final r = widget.resource;
    final ext = (r.extension ?? '').replaceAll('.', '');
    final typeLabel = [
      if ((r.type ?? '').isNotEmpty) r.type,
      if (ext.isNotEmpty) '.$ext',
    ].whereType<String>().join('  ·  ');
    return PopScope(
      onPopInvokedWithResult: (popped, _) {
        if (popped) _cancel();
      },
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    r.isDir ? Icons.folder : Icons.insert_drive_file,
                    size: 28,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      r.name,
                      style: Theme.of(context).textTheme.titleMedium,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              _DetailRow(
                label: loc.fileDetailsPath,
                value: r.path,
                onCopy: () => _copy(r.path),
              ),
              _DetailRow(
                label: loc.fileDetailsSource,
                value: widget.client.source ?? loc.fileDetailsUnknown,
              ),
              _DetailRow(label: loc.fileDetailsAccess, value: _access(loc)),
              if (r.isDir)
                _DetailRow(
                  label: loc.fileDetailsItems,
                  value: _stats?.count.toString() ?? '—',
                ),
              _DetailRow(
                label: loc.fileDetailsSize,
                value: r.isDir && _stats == null
                    ? '—'
                    : formatBytes(_stats?.bytes ?? r.size),
              ),
              _DetailRow(
                label: loc.fileDetailsModified,
                value: formatModified(loc, r.modifiedAt?.toLocal()),
              ),
              if (typeLabel.isNotEmpty)
                _DetailRow(label: loc.fileDetailsType, value: typeLabel),
              if (_stats == null) ...[
                const Divider(height: 28),
                _calculation(),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _calculation() {
    final loc = AppLocalizations.of(context);
    if (_checksum != null) {
      return _DetailRow(
        label: loc.fileDetailsSha256,
        value: _checksum!,
        monospace: true,
        onCopy: () => _copy(_checksum!),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_request == null)
          OutlinedButton.icon(
            onPressed: _compute,
            icon: Icon(
              widget.resource.isDir ? Icons.calculate_outlined : Icons.tag,
            ),
            label: Text(
              widget.resource.isDir
                  ? loc.folderCalculate
                  : loc.fileDetailsComputeChecksum,
            ),
          )
        else
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              CircularProgressIndicator(
                semanticsLabel: loc.fileDetailsComputing,
              ),
              TextButton(
                onPressed: () => setState(_cancel),
                child: Text(loc.actionCancel),
              ),
            ],
          ),
        if (_error != null)
          Semantics(
            liveRegion: true,
            child: Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
      ],
    );
  }
}

/// A labelled detail line with an optional trailing copy button.
class _DetailRow extends StatelessWidget {
  const _DetailRow({
    required this.label,
    required this.value,
    this.onCopy,
    this.monospace = false,
  });

  final String label;
  final String value;
  final VoidCallback? onCopy;
  final bool monospace;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 84,
            child: Text(
              label,
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: monospace
                  ? const TextStyle(fontFamily: 'monospace', fontSize: 13)
                  : theme.textTheme.bodyMedium,
            ),
          ),
          if (onCopy != null)
            IconButton(
              icon: const Icon(Icons.copy, size: 18),
              tooltip: AppLocalizations.of(context).actionCopy,
              onPressed: onCopy,
            ),
        ],
      ),
    );
  }
}
