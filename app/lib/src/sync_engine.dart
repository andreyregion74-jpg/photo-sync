import 'dart:io';

import 'api.dart';
import 'media.dart';
import 'sent_store.dart';
import 'uploader.dart';

enum SyncStatus { done, stopped, pcUnavailable, unpaired }

class SyncProgress {
  SyncProgress({required this.total, required this.sent, required this.skipped, this.current});

  /// All camera files.
  final int total;

  /// Sent in this run.
  final int sent;

  /// Already on the PC (known before or found during this run), or unreadable.
  final int skipped;

  /// Name of the file being sent now.
  final String? current;
}

class SyncReport {
  SyncReport(this.status, {this.sent = 0, this.alreadyOnPc = 0, this.failed = 0});
  final SyncStatus status;
  final int sent, alreadyOnPc, failed;
}

/// Sends every camera file the PC does not have yet.
class SyncEngine {
  SyncEngine(this.api, this.up, this.sent);

  final ApiClient api;
  final Uploader up;
  final SentStore sent;
  static const batch = 1000;

  Future<SyncReport> run(List<MediaItem> items,
      {void Function(SyncProgress)? onProgress, bool Function()? shouldStop}) async {
    final todo = items.where((i) => !sent.contains(i.key)).toList();
    final known = items.length - todo.length;
    var nSent = 0, nOnPc = 0, nFailed = 0;

    SyncReport report(SyncStatus s) => SyncReport(s, sent: nSent, alreadyOnPc: nOnPc, failed: nFailed);
    void progress([String? current]) => onProgress
        ?.call(SyncProgress(total: items.length, sent: nSent, skipped: known + nOnPc + nFailed, current: current));

    progress();
    try {
      for (var i = 0; i < todo.length; i += batch) {
        if (shouldStop?.call() ?? false) return report(SyncStatus.stopped);
        final chunk = todo.sublist(i, i + batch > todo.length ? todo.length : i + batch);
        final missing = (await api.check([for (final m in chunk) m.key])).toSet();
        final onPc = [for (final m in chunk) if (!missing.contains(m.key)) m.key];
        await sent.addAll(onPc);
        nOnPc += onPc.length;
        progress();
        for (final m in chunk.where((m) => missing.contains(m.key))) {
          if (shouldStop?.call() ?? false) return report(SyncStatus.stopped);
          progress(m.name);
          try {
            final outcome = await up.upload(m, await sha256Of(m));
            await sent.add(m.key);
            if (outcome == UploadOutcome.alreadyOnPc) {
              nOnPc++;
            } else {
              nSent++;
            }
          } on FileSystemException {
            nFailed++; // deleted or unreadable on the phone: skip it
          } on UnknownUploadException {
            nFailed++;
          } on ContentRejectedException {
            nFailed++; // file changed while sending; next run retries
          } on ApiException {
            nFailed++;
          }
          progress();
        }
      }
    } on UnauthorizedException {
      return report(SyncStatus.unpaired);
    } on PcUnavailableException {
      return report(SyncStatus.pcUnavailable);
    } on ConnectionFailed {
      return report(SyncStatus.stopped);
    }
    return report(SyncStatus.done);
  }
}
