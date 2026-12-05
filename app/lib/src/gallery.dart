import 'dart:io';

import 'package:photo_manager/photo_manager.dart';

import 'media.dart';

/// True for the phone camera's own folder (Android `DCIM/Camera/`).
/// Screenshots, messengers, downloads and other folders are excluded.
bool isCameraPath(String? relativePath) {
  if (relativePath == null) return false;
  final p = relativePath.toLowerCase().replaceAll(RegExp(r'^/+|/+$'), '');
  return p == 'dcim/camera';
}

/// Asks for read access to photos and videos. True when access is granted
/// (full or limited).
Future<bool> requestGalleryAccess() async {
  final s = await PhotoManager.requestPermissionExtend();
  return s.hasAccess;
}

/// All camera photos and videos on the phone, read-only.
Future<List<MediaItem>> cameraItems() async {
  final roots = await PhotoManager.getAssetPathList(onlyAll: true, type: RequestType.common);
  if (roots.isEmpty) return [];
  final root = roots.first;
  final count = await root.assetCountAsync;
  const page = 500;
  final out = <MediaItem>[];
  for (var start = 0; start < count; start += page) {
    final assets = await root.getAssetListRange(start: start, end: start + page > count ? count : start + page);
    for (final a in assets) {
      if (!isCameraPath(a.relativePath)) continue;
      final item = await _toItem(a);
      if (item != null) out.add(item);
    }
  }
  return out;
}

Future<MediaItem?> _toItem(AssetEntity a) async {
  final f = await a.originFile;
  if (f == null) return null;
  final int size;
  try {
    size = await f.length();
  } on FileSystemException {
    return null; // deleted meanwhile
  }
  final title = a.title;
  final name = (title != null && title.isNotEmpty) ? title : await a.titleAsync;
  return MediaItem(
    id: a.id,
    name: name,
    size: size,
    taken: a.createDateTime,
    openRead: (start, end) => File(f.path).openRead(start, end),
  );
}
