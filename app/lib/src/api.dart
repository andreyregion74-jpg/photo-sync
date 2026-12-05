import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// The PC answered, but the phone is no longer paired (or never was).
class UnauthorizedException implements Exception {}

/// The PC's photo folder is unavailable (e.g. external drive unplugged).
class PcUnavailableException implements Exception {}

/// The PC already has [offset] bytes of this upload.
class OffsetConflict implements Exception {
  OffsetConflict(this.offset);
  final int offset;
}

/// The PC does not know this upload id (finished or reset): begin again.
class UnknownUploadException implements Exception {}

/// The PC rejected the content (hash mismatch or too large): begin again.
class ContentRejectedException implements Exception {}

/// Network error, timeout, or a certificate that is not the paired PC's.
class ConnectionFailed implements Exception {
  ConnectionFailed(this.cause);
  final Object cause;
  @override
  String toString() => 'ConnectionFailed($cause)';
}

class ApiException implements Exception {
  ApiException(this.status, this.body);
  final int status;
  final String body;
  @override
  String toString() => 'ApiException($status, $body)';
}

class UploadMeta {
  UploadMeta({required this.key, required this.name, required this.sha256, required this.size, required this.taken});
  final String key, name, sha256;
  final int size, taken;
  Map<String, dynamic> toJson() => {'key': key, 'name': name, 'sha256': sha256, 'size': size, 'taken': taken};
}

class BeginResult {
  BeginResult({required this.exists, this.id, this.offset = 0});
  final bool exists;
  final String? id;
  final int offset;
}

class PutResult {
  PutResult({required this.done, required this.offset, this.path, this.duplicate = false});
  final bool done;
  final int offset;
  final String? path;
  final bool duplicate;
}

/// Talks to the PC receiver over HTTPS, trusting only the certificate whose
/// SHA-256 equals [fp] (from the QR code). System roots are never used.
class ApiClient {
  ApiClient(this.host, this.port, this.fp, {this.token, this.timeout = const Duration(seconds: 10)})
      : _http = HttpClient(context: SecurityContext(withTrustedRoots: false)) {
    _http.connectionTimeout = timeout;
    _http.badCertificateCallback = (cert, _, __) => sha256.convert(cert.der).toString() == fp;
  }

  final String host;
  final int port;
  final String fp;
  final Duration timeout;
  String? token;
  final HttpClient _http;

  void close() => _http.close(force: true);

  Uri _uri(String path) => Uri(scheme: 'https', host: host, port: port, path: path);

  Future<(int, Map<String, dynamic>)> _send(String method, String path,
      {Object? json, Stream<List<int>>? body, int? length, int? offset, Duration? readTimeout}) async {
    try {
      final rq = await _http.openUrl(method, _uri(path)).timeout(timeout);
      if (token != null) rq.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      if (json != null) {
        final bytes = utf8.encode(jsonEncode(json));
        rq.headers.contentType = ContentType.json;
        rq.contentLength = bytes.length;
        rq.add(bytes);
      } else if (body != null) {
        rq.headers.set('Upload-Offset', '$offset');
        rq.headers.contentType = ContentType.binary;
        rq.contentLength = length!;
        await rq.addStream(body);
      }
      final rs = await rq.close().timeout(readTimeout ?? timeout);
      final text = await rs.transform(utf8.decoder).join().timeout(timeout);
      Map<String, dynamic> j = const {};
      try {
        final d = jsonDecode(text);
        if (d is Map<String, dynamic>) j = d;
      } on FormatException {
        // non-JSON body: keep empty
      }
      switch (rs.statusCode) {
        case 401:
          throw UnauthorizedException();
        case 503:
          throw PcUnavailableException();
        case 404 when j['error'] == 'unknown_id':
          throw UnknownUploadException();
        case 409:
          throw OffsetConflict((j['offset'] as num?)?.toInt() ?? 0);
        case 422:
          throw ContentRejectedException();
      }
      if (rs.statusCode != 200) throw ApiException(rs.statusCode, text);
      return (rs.statusCode, j);
    } on SocketException catch (e) {
      throw ConnectionFailed(e);
    } on HandshakeException catch (e) {
      throw ConnectionFailed(e);
    } on TlsException catch (e) {
      throw ConnectionFailed(e);
    } on HttpException catch (e) {
      throw ConnectionFailed(e);
    } on TimeoutException catch (e) {
      throw ConnectionFailed(e);
    }
  }

  /// Exchanges a one-time [code] for a token, which this client then uses.
  Future<String> pair(String code, String phoneName) async {
    final (_, j) = await _send('POST', '/v1/pair', json: {'code': code, 'phone': phoneName});
    final t = j['token'];
    if (t is! String || t.isEmpty) throw ApiException(200, 'no token');
    return token = t;
  }

  /// Returns the PC's name.
  Future<String> info() async => (await _send('GET', '/v1/info')).$2['pc'] as String;

  /// Returns the keys the PC does not have. At most 1000 keys per call.
  Future<List<String>> check(List<String> keys) async =>
      ((await _send('POST', '/v1/check', json: {'keys': keys})).$2['missing'] as List).cast<String>();

  Future<BeginResult> begin(UploadMeta m) async {
    final (_, j) = await _send('POST', '/v1/uploads', json: m.toJson());
    if (j['exists'] == true) return BeginResult(exists: true);
    return BeginResult(exists: false, id: j['id'] as String, offset: (j['offset'] as num).toInt());
  }

  /// Sends [length] bytes of [body] starting at [offset].
  Future<PutResult> put(String id, int offset, Stream<List<int>> body, int length) async {
    final (_, j) = await _send('PUT', '/v1/uploads/$id',
        body: body, length: length, offset: offset, readTimeout: const Duration(minutes: 2));
    if (j['done'] == true) {
      return PutResult(done: true, offset: offset + length, path: j['path'] as String?, duplicate: j['duplicate'] == true);
    }
    return PutResult(done: false, offset: (j['offset'] as num).toInt());
  }
}
