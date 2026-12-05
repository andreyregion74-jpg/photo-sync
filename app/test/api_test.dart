import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:photo_sync/src/api.dart';

import 'support/testserver.dart';

void main() {
  late TestServer srv;
  setUpAll(() async => srv = await startTestServer());
  tearDownAll(() => srv.stop());

  ApiClient client({String? fp, String? token}) => ApiClient('127.0.0.1', srv.apiPort, fp ?? srv.fp, token: token);

  test('pair then info', () async {
    final c = client();
    final tok = await c.pair(await srv.newCode(), 'Pixel');
    expect(tok, isNotEmpty);
    expect(await c.info(), 'TEST-PC');
    c.close();
  });

  test('wrong fingerprint is refused', () async {
    final c = client(fp: '0' * 64);
    await expectLater(c.pair(await srv.newCode(), 'Evil'), throwsA(isA<ConnectionFailed>()));
    c.close();
    expect(Directory(srv.dir).listSync(), isEmpty);
  });

  test('no token → Unauthorized', () async {
    final c = client();
    await expectLater(c.check(['a|1|0']), throwsA(isA<UnauthorizedException>()));
    c.close();
  });

  test('used code → Unauthorized', () async {
    final code = await srv.newCode();
    final c = client();
    await c.pair(code, 'Pixel');
    await expectLater(client().pair(code, 'Pixel'), throwsA(isA<UnauthorizedException>()));
    c.close();
  });

  test('check returns missing', () async {
    final c = client();
    await c.pair(await srv.newCode(), 'Pixel');
    expect(await c.check(['a|1|0']), ['a|1|0']);
    c.close();
  });

  test('closed port → ConnectionFailed', () async {
    final c = ApiClient('127.0.0.1', 1, srv.fp, timeout: const Duration(seconds: 2));
    await expectLater(c.info(), throwsA(isA<ConnectionFailed>()));
    c.close();
  });
}
