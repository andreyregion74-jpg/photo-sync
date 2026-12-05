import 'package:flutter_test/flutter_test.dart';
import 'package:photo_sync/src/discovery.dart';
import 'package:photo_sync/src/pairing.dart';

import 'support/testserver.dart';

class FakeBrowser implements MdnsBrowser {
  FakeBrowser(this.services);
  final List<MdnsService> services;
  int calls = 0;
  @override
  Stream<MdnsService> browse(String type, Duration timeout) {
    calls++;
    expect(type, '_photosync._tcp');
    return Stream.fromIterable(services);
  }
}

void main() {
  late TestServer srv;
  setUpAll(() async => srv = await startTestServer());
  tearDownAll(() => srv.stop());

  Future<(Pairing, MemoryPairingStore)> paired(List<String> addrs) async {
    final store = MemoryPairingStore();
    // pair through the receiver so the token is real
    final c = await pairWith(
        addrs: ['10.255.255.1', '127.0.0.1'], port: srv.apiPort, fp: srv.fp, code: await srv.newCode(), phoneName: 'Pixel',
        probeTimeout: const Duration(seconds: 1));
    final p = Pairing(pc: 'TEST-PC', fp: srv.fp, addrs: addrs, port: srv.apiPort, token: c.token!);
    c.close();
    await store.save(p);
    return (p, store);
  }

  test('uses stored address first', () async {
    final (p, store) = await paired(['127.0.0.1']);
    final b = FakeBrowser([]);
    final c = await connect(p, store, b);
    expect(c, isNotNull);
    expect(b.calls, 0);
    c!.close();
  });

  test('falls back to mDNS and saves addr', () async {
    final (p, store) = await paired(['10.255.255.1']);
    final b = FakeBrowser([
      MdnsService(name: 'TEST-PC', addrs: ['127.0.0.1'], port: srv.apiPort, txt: {'fp': srv.fp.substring(0, 16), 'v': '1'}),
    ]);
    final c = await connect(p, store, b, probeTimeout: const Duration(seconds: 1));
    expect(c, isNotNull);
    expect((await store.load())!.addrs.first, '127.0.0.1');
    c!.close();
  });

  test('ignores service with other fp', () async {
    final (p, store) = await paired(['10.255.255.1']);
    final b = FakeBrowser([
      MdnsService(name: 'EVIL', addrs: ['127.0.0.1'], port: srv.apiPort, txt: {'fp': '0' * 16}),
    ]);
    expect(await connect(p, store, b, probeTimeout: const Duration(seconds: 1)), isNull);
  });

  test('stored address answering with another certificate is not accepted', () async {
    final (p, store) = await paired(['127.0.0.1']);
    final wrong = Pairing(pc: p.pc, fp: '1' * 64, addrs: p.addrs, port: p.port, token: p.token);
    expect(await connect(wrong, store, FakeBrowser([]), probeTimeout: const Duration(seconds: 1)), isNull);
  });
}
