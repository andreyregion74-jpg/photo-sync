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

  test('stale lock older than 5 min is taken over, younger is respected', () async {
    final lock = File('${dir.path}${Platform.pathSeparator}sync.lock');
    await lock.writeAsString('x');
    expect(await runner(now: () => DateTime.now().add(const Duration(minutes: 4))).runOnce(), isNull);
    expect(await runner(now: () => DateTime.now().add(const Duration(minutes: 6))).runOnce(), isNotNull);
  });

  test('lock is kept fresh while a long run is going', () async {
    final lock = File('${dir.path}${Platform.pathSeparator}sync.lock');
    final gate = Completer<List<MediaItem>>();
    final r = SyncRunner(
      store: store,
      onWifi: () async => true,
      connect: (p) async => FakeApi(),
      items: () => gate.future,
      sent: () async => sent,
      dir: dir,
      heartbeat: const Duration(milliseconds: 200),
    );
    final run = r.runOnce();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final first = await lock.lastModified();
    await Future<void>.delayed(const Duration(milliseconds: 2200));
    expect((await lock.lastModified()).isAfter(first), isTrue);
    gate.complete([one()]);
    await run;
  });

  test('releaseLock frees a lock left by a stopped worker', () async {
    final lock = File('${dir.path}${Platform.pathSeparator}sync.lock');
    await lock.writeAsString('x');
    await SyncRunner.releaseLock(dir);
    expect(await runner().runOnce(), isNotNull);
  });

  SyncRunner throwing(Object e) => SyncRunner(
        store: store,
        onWifi: () async => true,
        connect: (p) async => throw e,
        items: () async => [one()],
        sent: () async => sent,
        dir: dir,
      );

  test('401 while connecting (PC revoked phones) → unpaired, cleared', () async {
    await sent.add('old');
    final r = await throwing(UnauthorizedException()).runOnce();
    expect(r!.status, SyncStatus.unpaired);
    expect(await store.load(), isNull);
    expect(sent.count, 0);
  });

  test('503 while connecting (PC folder missing) → pcUnavailable', () async {
    final r = await throwing(PcUnavailableException()).runOnce();
    expect(r!.status, SyncStatus.pcUnavailable);
    expect(await store.load(), isNotNull);
  });

  test('last status is saved', () async {
    await runner().runOnce();
    final s = await SyncRunner.lastStatus(dir);
    expect(s!.status, 'done');
    expect(s.total, 1);
  });
}
