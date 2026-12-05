import 'dart:convert';
import 'dart:io';

import 'api.dart';
import 'media.dart';
import 'pairing.dart';
import 'sent_store.dart';
import 'sync_engine.dart';
import 'uploader.dart';

/// Result of the last finished run, for the status screen.
class LastStatus {
  LastStatus({required this.time, required this.status, required this.sent, required this.total, required this.onPc});
  final DateTime time;
  final String status;
  final int sent, total, onPc;
}

/// Runs one sync at a time — across the UI and the background worker, which
/// may live in different isolates, via a lock file in [dir].
class SyncRunner {
  SyncRunner({
    required this.store,
    required this.onWifi,
    required this.connect,
    required this.items,
    required this.sent,
    required this.dir,
    DateTime Function()? now,
  }) : now = now ?? DateTime.now;

  final PairingStore store;
  final Future<bool> Function() onWifi;
  final Future<ApiClient?> Function(Pairing) connect;
  final Future<List<MediaItem>> Function() items;
  final Future<SentStore> Function() sent;
  final Directory dir;
  final DateTime Function() now;

  static const staleLock = Duration(minutes: 30);
  static bool _running = false;

  File get _lock => File('${dir.path}${Platform.pathSeparator}sync.lock');
  static File _statusFile(Directory d) => File('${d.path}${Platform.pathSeparator}last_status.json');

  Future<bool> _acquire() async {
    if (_running) return false;
    await dir.create(recursive: true);
    try {
      await _lock.create(exclusive: true);
    } on FileSystemException {
      final age = now().difference(await _lock.lastModified());
      if (age < staleLock) return false;
      await _lock.writeAsString(''); // abandoned by a killed run: take it over
    }
    _running = true;
    return true;
  }

  Future<void> _release() async {
    _running = false;
    try {
      await _lock.delete();
    } on FileSystemException {
      // already gone
    }
  }

  /// Returns null if another sync is already running.
  Future<SyncReport?> runOnce({void Function(SyncProgress)? onProgress, bool Function()? shouldStop}) async {
    if (!await _acquire()) return null;
    ApiClient? api;
    try {
      if (!await onWifi()) return SyncReport(SyncStatus.stopped);
      final p = await store.load();
      if (p == null) return SyncReport(SyncStatus.unpaired);
      api = await connect(p);
      if (api == null) return await _finish(SyncReport(SyncStatus.pcUnavailable), 0);
      final list = await items();
      final s = await sent();
      final r = await SyncEngine(api, Uploader(api), s).run(list, onProgress: onProgress, shouldStop: shouldStop);
      if (r.status == SyncStatus.unpaired) {
        await store.clear();
        await s.clear();
      }
      return await _finish(r, list.length);
    } finally {
      api?.close();
      await _release();
    }
  }

  Future<SyncReport> _finish(SyncReport r, int total) async {
    await _statusFile(dir).writeAsString(jsonEncode({
      'time': now().toIso8601String(),
      'status': r.status.name,
      'sent': r.sent,
      'onPc': r.alreadyOnPc,
      'total': total,
    }));
    return r;
  }

  static Future<LastStatus?> lastStatus(Directory dir) async {
    try {
      final j = jsonDecode(await _statusFile(dir).readAsString()) as Map<String, dynamic>;
      return LastStatus(
        time: DateTime.parse(j['time'] as String),
        status: j['status'] as String,
        sent: j['sent'] as int,
        total: j['total'] as int,
        onPc: j['onPc'] as int,
      );
    } catch (_) {
      return null;
    }
  }
}
