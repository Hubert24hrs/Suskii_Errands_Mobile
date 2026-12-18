import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_mobile/app/media_capture.dart';

/// The picker's cache, laid out as image_picker_android leaves it: a camera
/// photo at `<cache>/<name>` and a library pick copied to
/// `<cache>/<uuid>/<name>`, each scaled to `<cache>/scaled_<name>`.
void main() {
  late Directory cache;
  setUp(() => cache = Directory.systemTemp.createTempSync('picker_cache'));
  tearDown(() {
    if (cache.existsSync()) cache.deleteSync(recursive: true);
  });

  File put(String path) => File('${cache.path}/$path')
    ..createSync(recursive: true)
    ..writeAsStringSync('x');

  test(
    'a camera photo: the scaled copy and the full-size original go',
    () async {
      final original = put('8d1c1f2e.jpg');
      final scaled = put('scaled_8d1c1f2e.jpg');
      final unrelated = put('other.jpg');
      await discardPickedFile(scaled.path);
      expect(scaled.existsSync(), isFalse);
      expect(original.existsSync(), isFalse);
      expect(unrelated.existsSync(), isTrue);
    },
  );

  test('a library pick: the copy goes, and its folder with it', () async {
    const folder = '0f8fad5b-d9cb-469f-a165-70867728950e';
    final copy = put('$folder/IMG_0001.jpg');
    final scaled = put('scaled_IMG_0001.jpg');
    final otherPick = put('1e8fad5b-d9cb-469f-a165-70867728950e/IMG_0002.jpg');
    final notThePickers = put('photos/IMG_0001.jpg');
    await discardPickedFile(scaled.path);
    expect(scaled.existsSync(), isFalse);
    expect(copy.existsSync(), isFalse);
    expect(Directory('${cache.path}/$folder').existsSync(), isFalse);
    expect(otherPick.existsSync(), isTrue);
    expect(notThePickers.existsSync(), isTrue);
  });

  test('an unscaled file is the only thing deleted', () async {
    final picked = put('image_picker_ABC.jpg');
    final neighbour = put('ABC.jpg');
    await discardPickedFile(picked.path);
    expect(picked.existsSync(), isFalse);
    expect(neighbour.existsSync(), isTrue);
  });

  test('a file already gone is not an error', () async {
    await discardPickedFile('${cache.path}/scaled_gone.jpg');
    await discardPickedFile('');
    expect(cache.existsSync(), isTrue);
  });
}
