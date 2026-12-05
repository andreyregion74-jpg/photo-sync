import 'package:flutter_test/flutter_test.dart';
import 'package:photo_sync/src/gallery.dart';

void main() {
  test('isCameraPath', () {
    const yes = ['DCIM/Camera/', 'DCIM/Camera', 'dcim/camera/', '/DCIM/Camera/'];
    const no = ['DCIM/Screenshots/', 'Pictures/Telegram/', 'Download/', 'DCIM/Camera2/', 'DCIM/', 'Pictures/', '', null];
    for (final p in yes) {
      expect(isCameraPath(p), isTrue, reason: p);
    }
    for (final p in no) {
      expect(isCameraPath(p), isFalse, reason: '$p');
    }
  });
}
