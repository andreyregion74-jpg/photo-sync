import 'dart:convert';
import 'dart:io';

/// Keys of files the PC is known to have, one per line, so later syncs do
/// not ask the PC about them again. Losing it is harmless: the PC still
/// refuses duplicates.
class SentStore {
  SentStore._(this._file, this._keys);

  final File _file;
  final Set<String> _keys;

  static Future<SentStore> open(File f) async {
    final keys = <String>{};
    if (await f.exists()) {
      keys.addAll((await f.readAsLines(encoding: utf8)).where((l) => l.isNotEmpty));
    }
    return SentStore._(f, keys);
  }

  bool contains(String key) => _keys.contains(key);
  int get count => _keys.length;

  Future<void> add(String key) async {
    if (!_keys.add(key)) return;
    await _file.parent.create(recursive: true);
    await _file.writeAsString('$key\n', mode: FileMode.append, encoding: utf8, flush: true);
  }

  /// Adds many keys with a single file write.
  Future<void> addAll(Iterable<String> keys) async {
    final fresh = keys.where(_keys.add).toList();
    if (fresh.isEmpty) return;
    await _file.parent.create(recursive: true);
    await _file.writeAsString(fresh.map((k) => '$k\n').join(), mode: FileMode.append, encoding: utf8, flush: true);
  }

  Future<void> clear() async {
    _keys.clear();
    if (await _file.exists()) await _file.delete();
  }
}
