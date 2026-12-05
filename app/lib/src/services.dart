import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:workmanager/workmanager.dart';

import 'discovery.dart';
import 'gallery.dart';
import 'pairing.dart';
import 'sent_store.dart';
import 'sync_runner.dart';

final pairingStore = SecurePairingStore();

/// Android 10+ hides photo GPS data from apps without ACCESS_MEDIA_LOCATION.
/// On older versions the permission does not exist and reads as granted.
Future<bool> originalsReadable() => Permission.accessMediaLocation.isGranted;

Future<Directory> appDir() => getApplicationSupportDirectory();

Future<SentStore> openSentStore() async =>
    SentStore.open(File('${(await appDir()).path}${Platform.pathSeparator}sent.txt'));

/// True on Wi-Fi or Ethernet; mobile data is never used.
Future<bool> onLocalNetwork() async {
  final r = await Connectivity().checkConnectivity();
  return r.contains(ConnectivityResult.wifi) || r.contains(ConnectivityResult.ethernet);
}

Future<SyncRunner> makeRunner({bool background = false}) async {
  if (background) {
    // No Activity in a background worker; access was granted in the app.
    await PhotoManager.setIgnorePermissionCheck(true);
  }
  final dir = await appDir();
  return SyncRunner(
    store: pairingStore,
    onWifi: onLocalNetwork,
    connect: (p) => connect(p, pairingStore, BonsoirBrowser()),
    items: () => cameraItems(File('${dir.path}${Platform.pathSeparator}sizes.json')),
    sent: openSentStore,
    dir: dir,
  );
}

const _bgTask = 'photo-sync-periodic';

@pragma('vm:entry-point')
void backgroundDispatcher() {
  Workmanager().executeTask((task, input) async {
    try {
      // Never send files with location stripped (access revoked in Settings).
      if (!await originalsReadable()) return true;
      await (await makeRunner(background: true)).runOnce();
    } catch (_) {
      // next period will retry
    }
    return true;
  }, onTaskStopped: (task, reason) async {
    // Wi-Fi lost or the 10-minute limit: free the lock for the next run.
    await SyncRunner.releaseLock(await appDir());
  });
}

/// Checks for new camera files every 15 minutes, only on unmetered networks.
Future<void> scheduleBackground() async {
  await Workmanager().initialize(backgroundDispatcher);
  await Workmanager().registerPeriodicTask(
    _bgTask,
    _bgTask,
    frequency: const Duration(minutes: 15),
    constraints: Constraints(networkType: NetworkType.unmetered),
    existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
  );
}

Future<void> cancelBackground() => Workmanager().cancelByUniqueName(_bgTask);
