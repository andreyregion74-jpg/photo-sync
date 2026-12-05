import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:photo_sync/src/api.dart';
import 'package:photo_sync/src/media.dart';
import 'package:photo_sync/src/uploader.dart';

import 'support/testserver.dart';

MediaItem memItem(String name, Uint8List data, {DateTime? taken, int? failAfter}) {
  var calls = 0;
  return MediaItem(
    id: name,
    name: name,
    size: data.length,
    taken: taken,
    openRead: (start, end) async* {
      calls++;
      if (failAfter != null && calls == 2) {
        // second chunk: deliver part, then the connection "drops"
        yield data.sublist(start, failAfter);
        throw const SocketException('wifi lost');
      }
      yield data.sublist(start, end);
    },
  );
}

Uint8List bytes(int n, int seed) => Uint8List.fromList(List.generate(n, (i) => (i * 31 + seed) & 0xff));

void main() {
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

  test('key format', () {
    Stream<List<int>> none(int a, int b) => const Stream.empty();
    expect(MediaItem(id: '1', name: 'IMG_1.jpg', size: 10, taken: DateTime.fromMillisecondsSinceEpoch(5), openRead: none).key,
        'IMG_1.jpg|10|5');
    expect(MediaItem(id: '1', name: 'IMG_1.jpg', size: 10, openRead: none).key, 'IMG_1.jpg|10|0');
  });

  test('uploads in chunks into year folder, then alreadyOnPc', () async {
    final data = bytes(2500, 1);
    final item = memItem('IMG_A.jpg', data, taken: DateTime(2021, 5, 5, 12));
    final up = Uploader(api, chunkSize: 1000);
    expect(await up.upload(item, await sha256Of(item)), UploadOutcome.stored);
    final f = File('${srv.dir}${Platform.pathSeparator}2021${Platform.pathSeparator}IMG_A.jpg');
    expect(await f.readAsBytes(), data);
    expect(await up.upload(item, await sha256Of(item)), UploadOutcome.alreadyOnPc);
  });

  test('resumes after interrupted stream', () async {
    final data = bytes(3000, 7);
    final sha = await sha256Of(memItem('x', data));
    final broken = memItem('VID_B.mp4', data, taken: DateTime(2022, 1, 1, 12), failAfter: 1500);
    await expectLater(Uploader(api, chunkSize: 1000).upload(broken, sha), throwsA(anything));
    final m = UploadMeta(key: 'VID_B.mp4|3000|0', name: 'VID_B.mp4', sha256: sha, size: 3000, taken: 0);
    final b = await api.begin(m);
    expect(b.offset, greaterThanOrEqualTo(1000), reason: 'PC kept what arrived');
    final ok = memItem('VID_B.mp4', data, taken: DateTime(2022, 1, 1, 12));
    expect(await Uploader(api, chunkSize: 1000).upload(ok, sha), UploadOutcome.stored);
    final f = File('${srv.dir}${Platform.pathSeparator}2022${Platform.pathSeparator}VID_B.mp4');
    expect(await f.readAsBytes(), data);
  });

  test('empty file is stored', () async {
    final item = memItem('EMPTY.jpg', Uint8List(0), taken: DateTime(2020, 1, 1, 12));
    expect(await Uploader(api).upload(item, await sha256Of(item)), UploadOutcome.stored);
  });
}
