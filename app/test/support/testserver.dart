import 'dart:async';
import 'dart:convert';
import 'dart:io';

const _go = r'C:\Program Files\Go\bin\go.exe';

/// The real receiver API (receiver/cmd/testserver) with throwaway state.
class TestServer {
  TestServer._(this._p, this.apiPort, this.pairPort, this.fp, this.dir);

  final Process _p;
  final int apiPort;
  final int pairPort;
  final String fp;
  final String dir;

  /// A fresh one-time pairing code.
  Future<String> newCode() async {
    final c = HttpClient();
    try {
      final rq = await c.getUrl(Uri.parse('http://127.0.0.1:$pairPort/payload.json'));
      final rs = await rq.close();
      final j = jsonDecode(await rs.transform(utf8.decoder).join()) as Map<String, dynamic>;
      return j['c'] as String;
    } finally {
      c.close();
    }
  }

  Future<void> stop() async {
    await _p.stdin.close();
    await _p.exitCode.timeout(const Duration(seconds: 10), onTimeout: () {
      _p.kill();
      return -1;
    });
  }
}

Future<TestServer> startTestServer() async {
  final p = await Process.start(_go, ['run', './cmd/testserver'], workingDirectory: '../receiver');
  p.stderr.transform(utf8.decoder).listen(stderr.write);
  final line = await p.stdout.transform(utf8.decoder).transform(const LineSplitter()).first.timeout(const Duration(minutes: 2));
  final j = jsonDecode(line) as Map<String, dynamic>;
  return TestServer._(p, j['api_port'] as int, j['pair_port'] as int, j['fp'] as String, j['dir'] as String);
}
