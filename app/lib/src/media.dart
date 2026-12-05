import 'dart:async';

import 'package:crypto/crypto.dart';

/// One camera photo or video, independent of where it comes from.
class MediaItem {
  MediaItem({required this.id, required this.name, required this.size, this.taken, required this.openRead});

  final String id;
  final String name;
  final int size;
  final DateTime? taken;

  /// Reads bytes [start, end) of the original file.
  final Stream<List<int>> Function(int start, int end) openRead;

  /// `<name>|<size>|<taken unix ms or 0>`, as in docs/protocol.md.
  String get key => '$name|$size|${taken?.millisecondsSinceEpoch ?? 0}';
}

/// SHA-256 of the whole file, lower-case hex, read as a stream.
Future<String> sha256Of(MediaItem item) async {
  final out = _DigestSink();
  final input = sha256.startChunkedConversion(out);
  await for (final chunk in item.openRead(0, item.size)) {
    input.add(chunk);
  }
  input.close();
  return out.value.toString();
}

class _DigestSink implements Sink<Digest> {
  late Digest value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}
