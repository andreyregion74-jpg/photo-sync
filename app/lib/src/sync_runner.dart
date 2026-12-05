import 'dart:async';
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
    this.heartbeat = const Duration(minutes: 1),
  }) : now = now ?? DateTime.now;

  /// How often a running sync refreshes the lock's time stamp.
  final Duration heartbeat;

  final PairingStore store;
  final Future<bool> Function() onWifi;
  final Future<ApiClient?> Function(Pairing) connect;
  final Future<List<MediaItem>> Function() items;
  final Future<SentStore> Function() sent;
  final Directory dir;
  final DateTime Function() now;

  /// A lock not refreshed for this long was left by a killed run.
  static const staleLock = Duration(minutes: 5);
  static bool _running = false;
  Timer? _beat;

  static File _lockFile(Directory d) => File('${d.path}${Platform.pathSeparator}sync.lock');
  File get _lock => _lockFile(dir);

  /// Frees the lock of a run the system is stopping (WorkManager onTaskStopped).
  static Future<void> releaseLock(Directory dir) async {
    try {
      await _lockFile(dir).delete();
    } on FileSystemException {
      // already gone
    }
  }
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
    _beat = Timer.periodic(heartbeat, (_) {
      try {
        _lock.setLastModifiedSync(DateTime.now());
      } on FileSystemException {
        // lock removed by releaseLock; nothing to refresh
      }
    });
    return true;
  }

  Future<void> _release() async {
    _beat?.cancel();
    _running = false;
    await releaseLock(dir);
  }

  /// Returns null if another sync is already running.
  Future<SyncReport?> runOnce({void Function(SyncProgress)? onProgress, bool Function()? shouldStop}) async {
    if (!await _acquire()) return null;
    ApiClient? api;
    try {
      if (!await onWifi()) return SyncReport(SyncStatus.stopped);
      final p = await store.load();
      if (p == null) return SyncReport(SyncStatus.unpaired);
      try {
        api = await connect(p);
      } on UnauthorizedException {
        // the PC owner pressed «Отключить телефоны»
        return await _unpair(await sent());
      } on PcUnavailableException {
        return await _finish(SyncReport(SyncStatus.pcUnavailable), 0);
      }
      if (api == null) return await _finish(SyncReport(SyncStatus.pcUnavailable), 0);
      final list = await items();
      final s = await sent();
      final r = await SyncEngine(api, Uploader(api), s).run(list, onProgress: onProgress, shouldStop: shouldStop);
      if (r.status == SyncStatus.unpaired) return await _unpair(s, r, list.length);
      return await _finish(r, list.length);
    } finally {
      api?.close();
      await _release();
    }
  }

  Future<SyncReport> _unpair(SentStore s, [SyncReport? r, int total = 0]) async {
    await store.clear();
    await s.clear();
    return _finish(r ?? SyncReport(SyncStatus.unpaired), total);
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
