import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:photo_manager/photo_manager.dart';

import 'media.dart';

/// True for the phone camera's own folder (`DCIM/Camera/`). Android 7–9
/// report it as an absolute path, e.g. `/storage/emulated/0/DCIM/Camera`.
/// Screenshots, messengers, downloads and other folders are excluded.
bool isCameraPath(String? relativePath) {
  if (relativePath == null) return false;
  final p = relativePath.toLowerCase().replaceAll(RegExp(r'^/+|/+$'), '');
  return p == 'dcim/camera' || p.endsWith('/dcim/camera');
}

enum GalleryAccess { full, limited, none }

GalleryAccess galleryAccessOf(PermissionState s) => switch (s) {
      PermissionState.authorized => GalleryAccess.full,
      PermissionState.limited => GalleryAccess.limited,
      _ => GalleryAccess.none,
    };

/// Photos and videos, plus ACCESS_MEDIA_LOCATION: without it Android 10+
/// strips GPS data from what the app reads, and the PC would get altered files.
const galleryPermission = PermissionRequestOption(
  androidPermission: AndroidPermission(type: RequestType.common, mediaLocation: true),
);

/// Asks for read access to photos and videos.
Future<GalleryAccess> requestGalleryAccess() async =>
    galleryAccessOf(await PhotoManager.requestPermissionExtend(requestOption: galleryPermission));

/// Current access, without asking.
Future<GalleryAccess> galleryAccess() async =>
    galleryAccessOf(await PhotoManager.getPermissionState(requestOption: galleryPermission));

/// One gallery entry, as much as listing needs.
abstract class CameraAsset {
  String get id;
  String? get relativePath;
  int get modifiedSec;
  String get name;
  DateTime get taken;

  /// The original file; a platform call, so only made when needed.
  Future<File?> file();
}

/// Name and size of assets already measured, by asset id and modification
/// time, so a periodic check does not open every file again.
class KeyCache {
  KeyCache._(this._file, this._map);
  final File _file;
  final Map<String, dynamic> _map;
  bool _dirty = false;

  static Future<KeyCache> open(File f) async {
    try {
      return KeyCache._(f, jsonDecode(await f.readAsString()) as Map<String, dynamic>);
    } catch (_) {
      return KeyCache._(f, {});
    }
  }

  ({String name, int size})? get(String id, int modified) {
    final e = _map[id];
    if (e is! List || e.length != 3 || e[0] != modified) return null;
    return (name: e[1] as String, size: e[2] as int);
  }

  void put(String id, int modified, String name, int size) {
    _map[id] = [modified, name, size];
    _dirty = true;
  }

  Future<void> save() async {
    if (!_dirty) return;
    await _file.parent.create(recursive: true);
    final tmp = File('${_file.path}.tmp');
    await tmp.writeAsString(jsonEncode(_map));
    await tmp.rename(_file.path);
    _dirty = false;
  }
}

/// Camera items among [assets]; only new or changed ones are opened now.
Future<List<MediaItem>> buildItems(Iterable<CameraAsset> assets, KeyCache cache) async {
  final out = <MediaItem>[];
  for (final a in assets) {
    if (!isCameraPath(a.relativePath)) continue;
    Future<File?>? opened;
    Future<File?> file() => opened ??= a.file();
    var known = cache.get(a.id, a.modifiedSec);
    if (known == null) {
      final f = await file();
      if (f == null) continue;
      final int size;
      try {
        size = await f.length();
      } on FileSystemException {
        continue; // deleted meanwhile
      }
      known = (name: a.name, size: size);
      cache.put(a.id, a.modifiedSec, known.name, known.size);
    }
    out.add(MediaItem(
      id: a.id,
      name: known.name,
      size: known.size,
      taken: a.taken,
      openRead: (start, end) async* {
        final f = await file();
        if (f == null) throw FileSystemException('file is gone', a.id);
        yield* File(f.path).openRead(start, end);
      },
    ));
  }
  await cache.save();
  return out;
}

class _PmAsset implements CameraAsset {
  _PmAsset(this._a, this.name);
  final AssetEntity _a;
  @override
  final String name;
  @override
  String get id => _a.id;
  @override
  String? get relativePath => _a.relativePath;
  @override
  int get modifiedSec => _a.modifiedDateSecond ?? 0;
  @override
  DateTime get taken => _a.createDateTime;
  @override
  Future<File?> file() => _a.originFile;
}

/// All camera photos and videos on the phone, read-only. [cacheFile] keeps
/// sizes of files measured before.
Future<List<MediaItem>> cameraItems(File cacheFile) async {
  final roots = await PhotoManager.getAssetPathList(onlyAll: true, type: RequestType.common);
  if (roots.isEmpty) return [];
  final root = roots.first;
  final count = await root.assetCountAsync;
  const page = 500;
  final assets = <CameraAsset>[];
  for (var start = 0; start < count; start += page) {
    final list = await root.getAssetListRange(start: start, end: start + page > count ? count : start + page);
    for (final a in list) {
      if (!isCameraPath(a.relativePath)) continue;
      // Android fills title from DISPLAY_NAME; the async call is a fallback.
      final t = a.title;
      assets.add(_PmAsset(a, (t != null && t.isNotEmpty) ? t : await a.titleAsync));
    }
  }
  return buildItems(assets, await KeyCache.open(cacheFile));
}
