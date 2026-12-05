import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:photo_sync/src/api.dart';
import 'package:photo_sync/src/media.dart';
import 'package:photo_sync/src/sent_store.dart';
import 'package:photo_sync/src/sync_engine.dart';
import 'package:photo_sync/src/uploader.dart';

import 'support/testserver.dart';

MediaItem item(String name, {bool deleted = false}) {
  final data = Uint8List.fromList(name.codeUnits);
  return MediaItem(
    id: name,
    name: name,
    size: data.length,
    taken: DateTime(2023, 3, 3, 12),
    openRead: (s, e) => deleted
        ? Stream<List<int>>.error(const FileSystemException('deleted'))
        : Stream.value(data.sublist(s, e)),
  );
}

/// Counts calls; behaviour set per test.
class FakeApi extends Fake implements ApiClient {
  FakeApi({this.checkError});
  final Exception? checkError;
  int checks = 0;
  @override
  Future<List<String>> check(List<String> keys) async {
    checks++;
    if (checkError != null) throw checkError!;
    return const [];
  }
}

Future<SentStore> tempStore() async =>
    SentStore.open(File('${(await Directory.systemTemp.createTemp('sent')).path}${Platform.pathSeparator}sent.txt'));

void main() {
  group('with receiver', () {
    late TestServer srv;
    late ApiClient api;
    setUpAll(() async {
      srv = await startTestServer();
      api = ApiClient('127.0.0.1', srv.apiPort, srv.fp);
      await api.pair(await srv.newCode(), 'Pixel');
    });
    tearDownAll(() async {
      api.close();
      await srv.stop();
    });

    test('sends only missing and remembers them', () async {
      final sent = await tempStore();
      final items = [item('A1.jpg'), item('A2.jpg'), item('A3.jpg')];
      final r1 = await SyncEngine(api, Uploader(api), sent).run(items);
      expect([r1.status, r1.sent, r1.failed], [SyncStatus.done, 3, 0]);
      final fake = FakeApi();
      final r2 = await SyncEngine(fake, Uploader(fake), sent).run(items);
      expect([r2.status, r2.sent, fake.checks], [SyncStatus.done, 0, 0]);
    });

    test('lost local store does not duplicate', () async {
      final items = [item('B1.jpg'), item('B2.jpg')];
      await SyncEngine(api, Uploader(api), await tempStore()).run(items);
      final r = await SyncEngine(api, Uploader(api), await tempStore()).run(items);
      expect([r.sent, r.alreadyOnPc], [0, 2]);
      final files = Directory('${srv.dir}${Platform.pathSeparator}2023').listSync().map((f) => f.path.split(Platform.pathSeparator).last);
      expect(files.where((n) => n.startsWith('B')).length, 2);
    });

    test('deleted file is skipped', () async {
      final r = await SyncEngine(api, Uploader(api), await tempStore())
          .run([item('C1.jpg'), item('C2.jpg', deleted: true), item('C3.jpg')]);
      expect([r.status, r.sent, r.failed], [SyncStatus.done, 2, 1]);
    });

    test('progress reaches total', () async {
      final seen = <SyncProgress>[];
      await SyncEngine(api, Uploader(api), await tempStore())
          .run([item('D1.jpg'), item('D2.jpg')], onProgress: seen.add);
      expect(seen.last.total, 2);
      expect(seen.last.sent + seen.last.skipped, 2);
    });
  });

  test('check is batched by 1000', () async {
    final fake = FakeApi();
    final items = List.generate(2500, (i) => item('E$i.jpg'));
    final r = await SyncEngine(fake, Uploader(fake), await tempStore()).run(items);
    expect([fake.checks, r.alreadyOnPc], [3, 2500]);
  });

  test('revoked token → unpaired', () async {
    final fake = FakeApi(checkError: UnauthorizedException());
    final r = await SyncEngine(fake, Uploader(fake), await tempStore()).run([item('F.jpg')]);
    expect(r.status, SyncStatus.unpaired);
  });

  test('pc folder gone → pcUnavailable', () async {
    final fake = FakeApi(checkError: PcUnavailableException());
    final r = await SyncEngine(fake, Uploader(fake), await tempStore()).run([item('G.jpg')]);
    expect(r.status, SyncStatus.pcUnavailable);
  });

  test('network lost → stopped', () async {
    final fake = FakeApi(checkError: ConnectionFailed('x'));
    final r = await SyncEngine(fake, Uploader(fake), await tempStore()).run([item('H.jpg')]);
    expect(r.status, SyncStatus.stopped);
  });

  test('shouldStop stops between files', () async {
    final fake = FakeApi();
    final r = await SyncEngine(fake, Uploader(fake), await tempStore()).run([item('I.jpg')], shouldStop: () => true);
    expect([r.status, fake.checks], [SyncStatus.stopped, 0]);
  });

  test('sent store survives reopen and clear', () async {
    final f = File('${(await Directory.systemTemp.createTemp('sent')).path}${Platform.pathSeparator}sent.txt');
    final s = await SentStore.open(f);
    await s.add('k1');
    await s.add('k|2|3');
    final t = await SentStore.open(f);
    expect([t.contains('k1'), t.contains('k|2|3'), t.contains('x'), t.count], [true, true, false, 2]);
    await t.clear();
    expect([(await SentStore.open(f)).count, t.count], [0, 0]);
  });
}
