import 'package:material_ui/material_ui.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:permission_handler/permission_handler.dart';

import 'package:photo_manager/photo_manager.dart';

import '../src/gallery.dart';
import '../src/pairing.dart';
import '../src/services.dart';
import '../src/sync_engine.dart';
import '../src/sync_runner.dart';

@pragma('vm:entry-point')
void _keepAliveCallback() => FlutterForegroundTask.setTaskHandler(_KeepAlive());

/// Does nothing: the service only keeps the app alive while it sends files.
class _KeepAlive extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}
  @override
  void onRepeatEvent(DateTime timestamp) {}
  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}
}

class StatusScreen extends StatefulWidget {
  const StatusScreen({super.key, required this.pairing, required this.onUnpaired});
  final Pairing pairing;
  final VoidCallback onUnpaired;
  @override
  State<StatusScreen> createState() => _StatusScreenState();
}

class _StatusScreenState extends State<StatusScreen> with WidgetsBindingObserver {
  SyncProgress? _progress;
  LastStatus? _last;
  String? _message;
  bool _running = false;
  /// Why sending is blocked until the user changes a setting; null if it is not.
  String? _blocked;

  @override
  void initState() {
    super.initState();
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(channelId: 'photo_sync', channelName: 'Отправка фото'),
      iosNotificationOptions: const IOSNotificationOptions(),
      foregroundTaskOptions: ForegroundTaskOptions(eventAction: ForegroundTaskEventAction.nothing()),
    );
    WidgetsBinding.instance.addObserver(this);
    _firstRun();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Back from Settings: check the permissions again.
    if (state == AppLifecycleState.resumed && _blocked != null && !_checking) _firstRun(ask: false);
  }

  /// Null when photos can be sent unaltered and in full; else what to fix.
  Future<String?> _checkAccess({required bool ask}) async {
    switch (ask ? await requestGalleryAccess() : await galleryAccess()) {
      case GalleryAccess.none:
        return 'Нет доступа к фото. Разрешите его в настройках: Разрешения → Фото и видео → «Разрешить все».';
      case GalleryAccess.limited:
        return 'Открыт доступ только к выбранным фото — остальные и новые снимки не отправятся. '
            'Разрешите в настройках: Разрешения → Фото и видео → «Разрешить все».';
      case GalleryAccess.full:
    }
    if (!await originalsReadable() && !(ask && await Permission.accessMediaLocation.request().isGranted)) {
      return 'Без разрешения на доступ к местоположению в медиафайлах телефон убирает из фото геометки, '
          'и на компьютер пришли бы изменённые файлы. Разрешите его в настройках.';
    }
    return null;
  }

  bool _checking = false;

  /// [ask]: show permission dialogs. Not on resume: closing a dialog
  /// resumes the app too, which would ask again in a loop.
  Future<void> _firstRun({bool ask = true}) async {
    if (_checking) return;
    _checking = true;
    final String? blocked;
    try {
      await _loadLast();
      blocked = await _checkAccess(ask: ask);
    } finally {
      _checking = false;
    }
    if (mounted) setState(() => _blocked = blocked);
    if (blocked != null) return;
    await FlutterForegroundTask.requestNotificationPermission();
    if (!await Permission.ignoreBatteryOptimizations.isGranted) {
      await Permission.ignoreBatteryOptimizations.request();
    }
    await scheduleBackground();
    await _sync();
  }

  Future<void> _loadLast() async {
    final l = await SyncRunner.lastStatus(await appDir());
    if (mounted) setState(() => _last = l);
  }

  Future<void> _sync() async {
    if (_running) return;
    setState(() => (_running = true, _message = null));
    await FlutterForegroundTask.startService(
      notificationTitle: 'Photo Sync',
      notificationText: 'Отправка фото на ${widget.pairing.pc}',
      callback: _keepAliveCallback,
    );
    try {
      final r = await (await makeRunner()).runOnce(onProgress: (p) {
        if (mounted) setState(() => _progress = p);
        FlutterForegroundTask.updateService(notificationText: 'Отправлено ${p.sent + p.skipped} из ${p.total}');
      });
      if (r == null) {
        _message = 'Отправка уже идёт в фоне';
      } else if (r.status == SyncStatus.unpaired) {
        widget.onUnpaired();
        return;
      } else {
        _message = switch (r.status) {
          SyncStatus.done => r.failed == 0 ? 'Все фото на компьютере' : 'Готово, не удалось прочитать файлов: ${r.failed}',
          SyncStatus.stopped => 'Нет Wi-Fi или связь прервалась — продолжу позже',
          SyncStatus.pcUnavailable => 'Компьютер не найден или его папка недоступна',
          SyncStatus.unpaired => '',
        };
      }
    } catch (e) {
      _message = 'Ошибка: $e';
    } finally {
      await FlutterForegroundTask.stopService();
      await _loadLast();
      if (mounted) setState(() => _running = false);
    }
  }

  Future<void> _unpair() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Отключить от компьютера?'),
        content: const Text('Фото перестанут отправляться. Чтобы снова подключиться, нужно будет отсканировать QR-код.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Отмена')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Отключить')),
        ],
      ),
    );
    if (ok != true) return;
    await cancelBackground();
    await pairingStore.clear();
    await (await openSentStore()).clear();
    widget.onUnpaired();
  }

  String _fmt(DateTime t) =>
      '${t.day.toString().padLeft(2, '0')}.${t.month.toString().padLeft(2, '0')} ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final p = _progress;
    final l = _last;
    return Scaffold(
      appBar: AppBar(title: const Text('Photo Sync'), actions: [
        PopupMenuButton<int>(
          onSelected: (_) => _unpair(),
          itemBuilder: (_) => const [PopupMenuItem(value: 0, child: Text('Отключить от компьютера'))],
        ),
      ]),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('Компьютер: ${widget.pairing.pc}', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 24),
          if (_blocked != null) ...[
            Text(_blocked!, style: const TextStyle(fontSize: 16)),
            const SizedBox(height: 8),
            OutlinedButton(onPressed: PhotoManager.openSetting, child: const Text('Открыть настройки')),
          ],
          if (p != null) ...[
            Text('Отправлено ${p.sent + p.skipped} из ${p.total}', style: const TextStyle(fontSize: 18)),
            const SizedBox(height: 8),
            LinearProgressIndicator(value: p.total == 0 ? 1 : (p.sent + p.skipped) / p.total),
            if (_running && p.current != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(p.current!)),
          ],
          const SizedBox(height: 16),
          if (_message != null) Text(_message!, style: const TextStyle(fontSize: 16)),
          if (l != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text('Последняя проверка: ${_fmt(l.time)}, отправлено ${l.sent}',
                  style: TextStyle(color: Theme.of(context).colorScheme.outline)),
            ),
          const Spacer(),
          FilledButton(
            onPressed: _running || _blocked != null ? null : _sync,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(_running ? 'Отправляю…' : 'Отправить сейчас', style: const TextStyle(fontSize: 18)),
            ),
          ),
        ]),
      ),
    );
  }
}
