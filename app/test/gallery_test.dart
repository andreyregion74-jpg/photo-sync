import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photo_sync/src/gallery.dart';

class FakeAsset implements CameraAsset {
  FakeAsset(this.id, this.path, {this.modifiedSec = 100, this.relativePath = 'DCIM/Camera/'});
  @override
  final String id;
  final String path;
  @override
  final int modifiedSec;
  @override
  final String? relativePath;
  int fileCalls = 0;
  @override
  String get name => 'IMG_$id.jpg';
  @override
  DateTime get taken => DateTime.utc(2024, 5, 1);
  @override
  Future<File?> file() async {
    fileCalls++;
    return File(path);
  }
}

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('gallery'));

  test('isCameraPath', () {
    const yes = [
      'DCIM/Camera/', 'DCIM/Camera', 'dcim/camera/', '/DCIM/Camera/',
      '/storage/emulated/0/DCIM/Camera', // Android 7–9 give the absolute folder
    ];
    const no = [
      'DCIM/Screenshots/', 'Pictures/Telegram/', 'Download/', 'DCIM/Camera2/', 'DCIM/', 'Pictures/', '', null,
      '/storage/emulated/0/DCIM/Camera2', '/storage/emulated/0/DCIM/Screenshots',
    ];
    for (final p in yes) {
      expect(isCameraPath(p), isTrue, reason: p);
    }
    for (final p in no) {
      expect(isCameraPath(p), isFalse, reason: '$p');
    }
  });

  test('access: only full access counts as full', () {
    expect(galleryAccessOf(PermissionState.authorized), GalleryAccess.full);
    expect(galleryAccessOf(PermissionState.limited), GalleryAccess.limited);
    expect(galleryAccessOf(PermissionState.denied), GalleryAccess.none);
    expect(galleryAccessOf(PermissionState.restricted), GalleryAccess.none);
  });

  test('asks for media location so photos keep their GPS data', () {
    expect(galleryPermission.androidPermission.mediaLocation, isTrue);
    final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    expect(manifest, contains('android.permission.ACCESS_MEDIA_LOCATION'));
    expect(manifest, contains('android:requestLegacyExternalStorage="true"'), reason: 'Android 10 direct file reads');
  });

  test('known unchanged assets are not opened while listing', () async {
    final f = File('${dir.path}/a.jpg')..writeAsBytesSync([1, 2, 3]);
    final cacheFile = File('${dir.path}/keys.json');

    final a1 = FakeAsset('1', f.path);
    final first = await buildItems([a1], await KeyCache.open(cacheFile));
    expect(first.single.size, 3);
    expect(first.single.name, 'IMG_1.jpg');
    expect(a1.fileCalls, 1);

    final a2 = FakeAsset('1', f.path);
    final second = await buildItems([a2], await KeyCache.open(cacheFile));
    expect(second.single.key, first.single.key);
    expect(a2.fileCalls, 0, reason: 'listing a known file needs no platform call');
    expect(await second.single.openRead(0, 3).expand((b) => b).toList(), [1, 2, 3]);
    expect(a2.fileCalls, 1, reason: 'opened lazily when actually read');

    f.writeAsBytesSync([1, 2, 3, 4]);
    final a3 = FakeAsset('1', f.path, modifiedSec: 200);
    final third = await buildItems([a3], await KeyCache.open(cacheFile));
    expect(third.single.size, 4, reason: 'an edited file is measured again');
  });

  test('non-camera and vanished assets are skipped', () async {
    final f = File('${dir.path}/a.jpg')..writeAsBytesSync([1]);
    final items = await buildItems([
      FakeAsset('1', f.path),
      FakeAsset('2', f.path, relativePath: 'DCIM/Screenshots/'),
      FakeAsset('3', '${dir.path}/gone.jpg'),
    ], await KeyCache.open(File('${dir.path}/keys.json')));
    expect(items.map((i) => i.id), ['1']);
  });
}
