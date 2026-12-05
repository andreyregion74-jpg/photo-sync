import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

final _hex64 = RegExp(r'^[0-9a-f]{64}$');

/// Content of the QR code shown by the PC receiver (see docs/protocol.md).
class QrPayload {
  QrPayload._(this.pc, this.addrs, this.port, this.fp, this.code);

  final String pc;
  final List<String> addrs;
  final int port;
  final String fp;
  final String code;

  /// Throws [FormatException] for anything that is not a v1 Photo Sync code.
  static QrPayload parse(String raw) {
    Object? data;
    try {
      data = jsonDecode(raw);
    } on FormatException {
      throw const FormatException('not a Photo Sync code');
    }
    if (data is! Map<String, dynamic>) throw const FormatException('not an object');
    final v = data['v'], pc = data['pc'], a = data['a'], p = data['p'], fp = data['fp'], c = data['c'];
    if (v != 1) throw const FormatException('unsupported version');
    if (pc is! String || c is! String || c.isEmpty) throw const FormatException('missing fields');
    if (a is! List || a.isEmpty || a.any((e) => e is! String)) throw const FormatException('bad addresses');
    if (p is! int || p < 1 || p > 65535) throw const FormatException('bad port');
    if (fp is! String || !_hex64.hasMatch(fp)) throw const FormatException('bad fingerprint');
    return QrPayload._(pc, a.cast<String>(), p, fp, c);
  }
}

/// What the phone remembers after pairing.
class Pairing {
  Pairing({required this.pc, required this.fp, required this.addrs, required this.port, required this.token});

  final String pc;
  final String fp;
  final List<String> addrs;
  final int port;
  final String token;

  Map<String, dynamic> toJson() => {'pc': pc, 'fp': fp, 'addrs': addrs, 'port': port, 'token': token};

  factory Pairing.fromJson(Map<String, dynamic> j) => Pairing(
        pc: j['pc'] as String,
        fp: j['fp'] as String,
        addrs: (j['addrs'] as List).cast<String>(),
        port: j['port'] as int,
        token: j['token'] as String,
      );

  Pairing withAddrs(List<String> addrs) => Pairing(pc: pc, fp: fp, addrs: addrs, port: port, token: token);
}

abstract class PairingStore {
  Future<Pairing?> load();
  Future<void> save(Pairing p);
  Future<void> clear();
}

/// Keeps the pairing (with its token) in Android Keystore / iOS Keychain.
class SecurePairingStore implements PairingStore {
  SecurePairingStore([FlutterSecureStorage? storage]) : _s = storage ?? const FlutterSecureStorage();

  static const _key = 'pairing';
  final FlutterSecureStorage _s;

  @override
  Future<Pairing?> load() async {
    final raw = await _s.read(key: _key);
    if (raw == null) return null;
    try {
      return Pairing.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> save(Pairing p) => _s.write(key: _key, value: jsonEncode(p.toJson()));

  @override
  Future<void> clear() => _s.delete(key: _key);
}

class MemoryPairingStore implements PairingStore {
  Pairing? _p;

  @override
  Future<Pairing?> load() async => _p;

  @override
  Future<void> save(Pairing p) async => _p = p;

  @override
  Future<void> clear() async => _p = null;
}
