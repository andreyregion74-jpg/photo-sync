import 'dart:math';

import 'api.dart';
import 'media.dart';

enum UploadOutcome { stored, duplicate, alreadyOnPc }

/// Sends one file to the PC in chunks, resuming from whatever the PC has.
class Uploader {
  Uploader(this.api, {this.chunkSize = 4 << 20});

  final ApiClient api;
  final int chunkSize;
  static const _maxRestarts = 2;

  Future<UploadOutcome> upload(MediaItem item, String sha256) async {
    final meta = UploadMeta(
      key: item.key,
      name: item.name,
      sha256: sha256,
      size: item.size,
      taken: item.taken?.millisecondsSinceEpoch ?? 0,
    );
    var restarts = 0;
    while (true) {
      final b = await api.begin(meta);
      if (b.exists) return UploadOutcome.alreadyOnPc;
      var offset = b.offset;
      try {
        while (true) {
          final end = min(offset + chunkSize, item.size);
          final PutResult r;
          try {
            r = await api.put(b.id!, offset, item.openRead(offset, end), end - offset);
          } on OffsetConflict catch (c) {
            offset = c.offset;
            continue;
          }
          if (r.done) return r.duplicate ? UploadOutcome.duplicate : UploadOutcome.stored;
          offset = r.offset;
        }
      } on UnknownUploadException {
        if (++restarts > _maxRestarts) rethrow;
      } on ContentRejectedException {
        if (++restarts > _maxRestarts) rethrow;
      }
    }
  }
}
