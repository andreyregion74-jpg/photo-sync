import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:photo_sync/src/api.dart';
import 'package:photo_sync/src/media.dart';
import 'package:photo_sync/src/pairing.dart';
import 'package:photo_sync/src/sent_store.dart';
import 'package:photo_sync/src/sync_engine.dart';
import 'package:photo_sync/src/sync_runner.dart';

class FakeApi extends Fake implements ApiClient {
  FakeApi({this.unauthorized = false});
  final bool unauthorized;
  @override
  Future<List<String>> check(List<String> keys) async {
    if (unauthorized) throw UnauthorizedException();
    return const [];
  }

  @override
  void close() {}
}

final pairing = Pairing(pc: 'PC', fp: 'a' * 64, addrs: ['1.2.3.4'], port: 1, token: 't');
MediaItem one() => MediaItem(id: '1', name: 'a.jpg', size: 1, openRead: (s, e) => Stream.value([1]));

void main() {
  late Directory dir;
  late MemoryPairingStore store;
  late SentStore sent;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('runner');
    store = MemoryPairingStore();
    await store.save(pairing);
    sent = await SentStore.open(File('${dir.path}${Platform.pathSeparator}sent.txt'));
  });

  SyncRunner runner({bool wifi = true, ApiClient? api, Future<List<MediaItem>> Function()? items, DateTime Function()? now}) =>
      SyncRunner(
        store: store,
        onWifi: () async => wifi,
        connect: (p) async => api ?? FakeApi(),
        items: items ?? () async => [one()],
        sent: () async => sent,
        dir: dir,
        now: now,
      );

  test('second concurrent run returns null', () async {
    final gate = Completer<List<MediaItem>>();
    final first = runner(items: () => gate.future).runOnce();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(await runner().runOnce(), isNull);
    gate.complete([one()]);
    expect((await first)!.status, SyncStatus.done);
    expect((await runner().runOnce())!.status, SyncStatus.done, reason: 'lock released');
  });

  test('no wifi → stopped, no connect', () async {
    var connected = false;
    final r = await SyncRunner(
      store: store,
      onWifi: () async => false,
      connect: (p) async {
        connected = true;
        return FakeApi();
      },
      items: () async => [one()],
      sent: () async => sent,
      dir: dir,
    ).runOnce();
    expect([r!.status, connected], [SyncStatus.stopped, false]);
  });

  test('pc not found → pcUnavailable', () async {
    final r = await SyncRunner(
      store: store,
      onWifi: () async => true,
      connect: (p) async => null,
      items: () async => [one()],
      sent: () async => sent,
      dir: dir,
    ).runOnce();
    expect(r!.status, SyncStatus.pcUnavailable);
  });

  test('unpaired clears pairing and sent store', () async {
    await sent.add('old');
    final r = await runner(api: FakeApi(unauthorized: true)).runOnce();
    expect(r!.status, SyncStatus.unpaired);
    expect(await store.load(), isNull);
    expect(sent.count, 0);
  });

  test('stale lock older than 30 min is taken over', () async {
    final lock = File('${dir.path}${Platform.pathSeparator}sync.lock');
    await lock.writeAsString('x');
    final later = DateTime.now().add(const Duration(minutes: 31));
    expect(await runner(now: () => later).runOnce(), isNotNull);
    await lock.writeAsString('x');
    expect(await runner().runOnce(), isNull, reason: 'fresh lock is respected');
  });

  test('last status is saved', () async {
    await runner().runOnce();
    final s = await SyncRunner.lastStatus(dir);
    expect(s!.status, 'done');
    expect(s.total, 1);
  });
}
