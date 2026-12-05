import 'dart:async';

import 'package:bonsoir/bonsoir.dart';

import 'api.dart';
import 'pairing.dart';

const serviceType = '_photosync._tcp';

class MdnsService {
  MdnsService({required this.name, required this.addrs, required this.port, required this.txt});
  final String name;
  final List<String> addrs;
  final int port;
  final Map<String, String> txt;
}

abstract class MdnsBrowser {
  /// Resolved services of [type] seen within [timeout].
  Stream<MdnsService> browse(String type, Duration timeout);
}

class BonsoirBrowser implements MdnsBrowser {
  @override
  Stream<MdnsService> browse(String type, Duration timeout) {
    final out = StreamController<MdnsService>();
    final d = BonsoirDiscovery(type: type, printLogs: false);
    StreamSubscription<BonsoirDiscoveryEvent>? sub;
    Timer? timer;
    Future<void> finish() async {
      timer?.cancel();
      await sub?.cancel();
      try {
        await d.stop();
      } catch (_) {}
      if (!out.isClosed) await out.close();
    }

    () async {
      try {
        await d.initialize();
        sub = d.eventStream?.listen((e) {
          switch (e) {
            case BonsoirDiscoveryServiceFoundEvent():
              d.serviceResolver.resolveService(e.service);
            case BonsoirDiscoveryServiceResolvedEvent():
              final s = e.service;
              final ipv4 = s.hostAddresses.where((a) => !a.contains(':')).toList();
              if (ipv4.isNotEmpty && !out.isClosed) {
                out.add(MdnsService(name: s.name, addrs: ipv4, port: s.port, txt: s.attributes));
              }
            default:
          }
        });
        await d.start();
        timer = Timer(timeout, finish);
      } catch (e) {
        await finish();
      }
    }();
    return out.stream;
  }
}

/// Pairs using the addresses from the QR code, trying each in order.
/// Throws [UnauthorizedException] for a bad or expired code and
/// [ConnectionFailed] when no address answers with the right certificate.
Future<ApiClient> pairWith({
  required List<String> addrs,
  required int port,
  required String fp,
  required String code,
  required String phoneName,
  Duration probeTimeout = const Duration(seconds: 4),
}) async {
  Object? last;
  for (final a in addrs) {
    final c = ApiClient(a, port, fp, timeout: probeTimeout);
    try {
      await c.pair(code, phoneName);
      return c;
    } on ConnectionFailed catch (e) {
      last = e;
      c.close();
    } catch (_) {
      c.close();
      rethrow;
    }
  }
  throw ConnectionFailed(last ?? 'no addresses');
}

/// Finds the paired PC: stored addresses first, then mDNS. A newly found
/// address is saved first in the list. Returns null if the PC is not found.
/// Only a PC presenting the paired certificate is ever accepted.
Future<ApiClient?> connect(Pairing p, PairingStore store, MdnsBrowser browser,
    {Duration probeTimeout = const Duration(seconds: 3), Duration browseTimeout = const Duration(seconds: 5)}) async {
  Future<ApiClient?> probe(String addr, int port) async {
    final c = ApiClient(addr, port, p.fp, token: p.token, timeout: probeTimeout);
    try {
      await c.info();
      return ApiClient(addr, port, p.fp, token: p.token); // normal timeouts for the sync itself
    } on ConnectionFailed {
      return null;
    } finally {
      c.close();
    }
  }

  for (final a in p.addrs) {
    final c = await probe(a, p.port);
    if (c != null) return c;
  }
  final fpShort = p.fp.substring(0, 16);
  await for (final s in browser.browse(serviceType, browseTimeout)) {
    if (s.txt['fp'] != fpShort) continue;
    for (final a in s.addrs) {
      final c = await probe(a, s.port);
      if (c != null) {
        await store.save(Pairing(pc: p.pc, fp: p.fp, addrs: [a, ...p.addrs.where((x) => x != a)], port: s.port, token: p.token));
        return c;
      }
    }
  }
  return null;
}
