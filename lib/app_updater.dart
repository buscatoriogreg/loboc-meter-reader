import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';

import 'main.dart' show apiBase, appVersion, appBuildNumber, appHeaders, fbBlue, fbBg, fbLightBlue, fbSecondaryText;

/// Self-update. GET /app/version returns build_number (newest) and min_build
/// (oldest still allowed). Below min_build the dialog cannot be dismissed, and
/// the server answers this build's sign-in and sync calls with 426 anyway.
class AppUpdater {
  static final navigatorKey = GlobalKey<NavigatorState>();
  static final messengerKey = GlobalKey<ScaffoldMessengerState>();

  static bool _checking = false;
  static bool _dialogOpen = false;

  static int _int(dynamic v) => v is int ? v : int.tryParse('$v') ?? 0;

  static void _snack(String text) =>
      messengerKey.currentState?.showSnackBar(SnackBar(content: Text(text)));

  /// [manual]: from the Settings button, reports "latest" and errors.
  /// [offerOptional]: also show an update that is not required (app start).
  /// Otherwise only a required update is shown.
  static Future<void> check({bool manual = false, bool offerOptional = false}) async {
    if (_checking || _dialogOpen) return;
    _checking = true;
    try {
      final resp = await http.get(
        Uri.parse('$apiBase/app/version'),
        headers: {'Accept': 'application/json', ...appHeaders},
      ).timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) {
        if (manual) _snack('Could not check for updates (error ${resp.statusCode})');
        return;
      }
      final data = json.decode(resp.body);
      final latest = _int(data['build_number']);
      final required = _int(data['min_build']) > appBuildNumber;
      if (latest > appBuildNumber && (required || manual || offerOptional)) {
        _show(
          version: '${data['version'] ?? ''}',
          downloadUrl: '${data['download_url'] ?? ''}',
          notes: '${data['release_notes'] ?? ''}',
          required: required,
        );
      } else if (manual) {
        _snack('You are on the latest version');
      }
    } catch (e) {
      if (manual) _snack('Could not check for updates: $e');
    } finally {
      _checking = false;
    }
  }

  static void _show({required String version, required String downloadUrl, required String notes, required bool required}) {
    final context = navigatorKey.currentState?.overlay?.context;
    if (context == null || _dialogOpen) return;
    _dialogOpen = true;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => UpdateDialog(version: version, downloadUrl: downloadUrl, notes: notes, required: required),
    ).whenComplete(() => _dialogOpen = false);
  }
}

class UpdateDialog extends StatefulWidget {
  final String version;
  final String downloadUrl;
  final String notes;
  final bool required;
  const UpdateDialog({super.key, required this.version, required this.downloadUrl, required this.notes, required this.required});

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  bool _downloading = false;
  double _progress = 0;
  String? _error;

  Future<void> _download() async {
    setState(() { _downloading = true; _progress = 0; _error = null; });
    final client = http.Client();
    try {
      final dir = await getExternalStorageDirectory() ?? await getTemporaryDirectory();
      final file = File('${dir.path}/loboc-meter-reader.apk');
      final resp = await client.send(http.Request('GET', Uri.parse(widget.downloadUrl)));
      if (resp.statusCode != 200) throw 'server answered ${resp.statusCode}';
      final total = resp.contentLength ?? 0;
      var received = 0;
      final sink = file.openWrite();
      try {
        await for (final chunk in resp.stream) {
          sink.add(chunk);
          received += chunk.length;
          if (total > 0 && mounted) setState(() => _progress = received / total);
        }
      } finally {
        await sink.close();
      }
      // An optional update closes here; a required one stays, so cancelling the
      // installer brings the reader straight back to "Update Now".
      if (!widget.required && mounted) Navigator.pop(context);
      final result = await OpenFilex.open(file.path, type: 'application/vnd.android.package-archive');
      if (!mounted) {
        if (result.type != ResultType.done) {
          AppUpdater._snack('The installer did not open. Allow "Install unknown apps" for Meter Reader in the phone settings.');
        }
        return;
      }
      setState(() {
        _downloading = false;
        if (result.type != ResultType.done) {
          _error = 'The installer did not open. Allow "Install unknown apps" for Meter Reader in the phone settings, then try again.';
        }
      });
    } catch (e) {
      if (mounted) setState(() { _downloading = false; _error = 'Download failed: $e'; });
    } finally {
      client.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !widget.required,
      child: AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: fbLightBlue, borderRadius: BorderRadius.circular(10)),
            child: Icon(widget.required ? Icons.system_security_update_warning : Icons.system_update, color: fbBlue, size: 24),
          ),
          const SizedBox(width: 12),
          Flexible(child: Text(widget.required ? 'Update Required' : 'Update Available',
              style: const TextStyle(fontWeight: FontWeight.bold))),
        ]),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(widget.required ? 'Please update to version ${widget.version}.' : 'Version ${widget.version} is available.',
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
          if (widget.required) ...[
            const SizedBox(height: 8),
            const Text('This version ($appVersion) can no longer sign in or sync readings. '
                'Readings saved on this phone are kept and will sync after the update.',
                style: TextStyle(color: fbSecondaryText, fontSize: 14)),
          ],
          if (widget.notes.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(widget.notes, style: const TextStyle(color: fbSecondaryText, fontSize: 14)),
          ],
          if (_downloading) ...[
            const SizedBox(height: 16),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(value: _progress > 0 ? _progress : null, color: fbBlue, backgroundColor: fbBg),
            ),
            const SizedBox(height: 8),
            Text(_progress > 0 ? '${(_progress * 100).toStringAsFixed(0)}% downloaded' : 'Starting download...',
                style: const TextStyle(color: fbSecondaryText, fontSize: 13)),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: TextStyle(color: Colors.red[700], fontSize: 13)),
          ],
        ]),
        actions: _downloading ? [] : [
          if (!widget.required)
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Later', style: TextStyle(color: fbSecondaryText))),
          FilledButton.icon(
            onPressed: _download,
            icon: const Icon(Icons.download),
            label: Text(_error == null ? 'Update Now' : 'Try Again'),
          ),
        ],
      ),
    );
  }
}
