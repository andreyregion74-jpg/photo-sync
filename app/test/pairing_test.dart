import 'package:flutter_test/flutter_test.dart';
import 'package:photo_sync/src/pairing.dart';

const fp = 'b16a7654657e7fdfde09d9708561124a3ca6665fe63eb1ce43797e59640bca4f';

void main() {
  test('parses receiver payload', () {
    final p = QrPayload.parse(
        '{"v":1,"pc":"DESKTOP-AL62TFM","a":["192.168.1.10","10.0.0.2"],"p":47833,"fp":"$fp","c":"GTUATTGR"}');
    expect(p.pc, 'DESKTOP-AL62TFM');
    expect(p.addrs, ['192.168.1.10', '10.0.0.2']);
    expect(p.port, 47833);
    expect(p.fp, fp);
    expect(p.code, 'GTUATTGR');
  });

  test('rejects bad payloads', () {
    final bad = [
      'hello',
      '[]',
      '{"v":2,"pc":"x","a":["1.2.3.4"],"p":1,"fp":"$fp","c":"A"}',
      '{"v":1,"pc":"x","a":["1.2.3.4"],"p":1,"fp":"abc","c":"A"}',
      '{"v":1,"pc":"x","a":["1.2.3.4"],"p":0,"fp":"$fp","c":"A"}',
      '{"v":1,"pc":"x","a":[],"p":1,"fp":"$fp","c":"A"}',
      '{"v":1,"pc":"x","a":["1.2.3.4"],"p":1,"fp":"$fp"}',
      '{"v":1,"pc":"x","a":"1.2.3.4","p":1,"fp":"$fp","c":"A"}',
    ];
    for (final s in bad) {
      expect(() => QrPayload.parse(s), throwsFormatException, reason: s);
    }
  });

  test('pairing json round trip', () {
    final p = Pairing(pc: 'PC', fp: fp, addrs: ['192.168.1.10'], port: 47833, token: 'tok');
    final q = Pairing.fromJson(p.toJson());
    expect([q.pc, q.fp, q.addrs, q.port, q.token], [p.pc, p.fp, p.addrs, p.port, p.token]);
    expect(p.withAddrs(['1.1.1.1']).addrs, ['1.1.1.1']);
  });

  test('memory store', () async {
    final s = MemoryPairingStore();
    expect(await s.load(), isNull);
    await s.save(Pairing(pc: 'PC', fp: fp, addrs: ['a'], port: 1, token: 't'));
    expect((await s.load())!.token, 't');
    await s.clear();
    expect(await s.load(), isNull);
  });
}
