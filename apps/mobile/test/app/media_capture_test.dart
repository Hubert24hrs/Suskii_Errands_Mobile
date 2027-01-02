import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
// flutter_test has a captureImage of its own, for screenshots.
import 'package:flutter_test/flutter_test.dart' hide captureImage;
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/image_metadata.dart';
import 'package:suskii_mobile/app/media_capture.dart';

import '../fixtures/media/media_fixtures.dart';
import '../support/harness.dart';

/// Answers the picker with [bytes], under the name the Android plugin gives
/// a scaled copy (which keeps the original's extension, whatever it holds).
class _Picker extends ImagePickerPlatform {
  _Picker(this.bytes, {this.refusal, this.lost = const <String>[]});

  final List<int> bytes;

  /// What the camera or the library answers instead of opening.
  final Object? refusal;

  /// The pictures taken while the app was closed. Told once, as the plugin
  /// does, and forgotten when the next one is asked for.
  List<String> lost;

  /// What was asked of it, in turn.
  final List<String> asked = <String>[];

  /// Stands in for the phone's own until the test is over.
  void install() {
    final previous = ImagePickerPlatform.instance;
    ImagePickerPlatform.instance = this;
    addTearDown(() => ImagePickerPlatform.instance = previous);
  }

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    asked.add(source.name);
    lost = const <String>[];
    if (refusal case final refusal?) throw refusal;
    return XFile.fromData(
      Uint8List.fromList(bytes),
      name: 'scaled_IMG_0001.webp',
    );
  }

  @override
  Future<LostDataResponse> getLostData() async {
    asked.add('lost');
    if (lost.isEmpty) return LostDataResponse.empty();
    final files = lost.map(XFile.new).toList();
    lost = const <String>[];
    return LostDataResponse(
      file: files.last,
      files: files,
      type: RetrieveType.image,
    );
  }
}

/// A plugin without that question: it throws, as the base class does.
class _Mute extends ImagePickerPlatform {}

/// Runs [captureImage] against a picker that answers with [picked], without
/// the sheet that asks where from. [whileOpen] runs once the UI has settled,
/// before the result is read.
Future<CapturedMedia?> _capture(
  WidgetTester tester,
  List<int> picked, {
  Future<void> Function()? whileOpen,
}) => _captureWith(tester, _Picker(picked), whileOpen: whileOpen);

/// The same with [picker], and with the sheet where [from] is a line of it.
Future<CapturedMedia?> _captureWith(
  WidgetTester tester,
  _Picker picker, {
  String? from,
  Future<void> Function()? whileOpen,
}) async {
  picker.install();
  late BuildContext context;
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: Builder(
          builder: (c) {
            context = c;
            return const SizedBox.shrink();
          },
        ),
      ),
    ),
  );
  CapturedMedia? result;
  var done = false;
  unawaited(
    captureImage(context, cameraOnly: from == null).then((r) {
      result = r;
      done = true;
    }),
  );
  await tester.pumpAndSettle();
  if (from != null) {
    await tester.tap(find.text(from));
    await tester.pumpAndSettle();
  }
  if (whileOpen != null) await whileOpen();
  await tester.pumpAndSettle();
  expect(done, isTrue, reason: 'captureImage finished');
  return result;
}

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

  final l10n = lookupAppLocalizations(const Locale('en'));

  group('a camera or a library that does not open', () {
    for (final (String what, String? from, String code, String says)
        in <(String, String?, String, String)>[
          (
            'the camera of the sheet: there is the other way',
            l10n.captureFromCamera,
            'no_available_camera',
            l10n.captureCameraFailed,
          ),
          (
            'the camera where it is the only way',
            null,
            'camera_access_denied',
            l10n.captureCameraOnlyFailed,
          ),
          (
            'the library',
            l10n.captureFromLibrary,
            'photo_access_denied',
            l10n.captureLibraryFailed,
          ),
        ]) {
      testWidgets('$what is said', (tester) async {
        final result = await _captureWith(
          tester,
          _Picker(const <int>[], refusal: PlatformException(code: code)),
          from: from,
          whileOpen: () async {
            expect(find.text(says), findsOneWidget);
            await tester.tap(find.text(l10n.captureUnusableOk));
          },
        );
        expect(result, isNull);
        expect(find.byType(AlertDialog), findsNothing);
      });
    }

    testWidgets('whatever the plugin throws', (tester) async {
      await _captureWith(
        tester,
        _Picker(const <int>[], refusal: StateError('no activity')),
        whileOpen: () async {
          expect(find.text(l10n.captureCameraOnlyFailed), findsOneWidget);
          await tester.tap(find.text(l10n.captureUnusableOk));
        },
      );
    });

    // Android refuses the second request, an iPhone ends the first one.
    for (final code in <String>['already_active', 'multiple_request']) {
      testWidgets('a second tap while it opens is no failure ($code)', (
        tester,
      ) async {
        final result = await _captureWith(
          tester,
          _Picker(const <int>[], refusal: PlatformException(code: code)),
          whileOpen: () async => expect(find.byType(AlertDialog), findsNothing),
        );
        expect(result, isNull);
      });
    }
  });

  group('a picture taken while Android had closed the app', () {
    test('goes, and its full-size original with it', () async {
      final original = put('8d1c1f2e.jpg');
      final scaled = put('scaled_8d1c1f2e.jpg');
      final other = put('scaled_other.jpg');
      final picker = _Picker(const <int>[], lost: <String>[scaled.path]);
      picker.install();
      await discardLostPictures();
      expect(scaled.existsSync(), isFalse);
      expect(original.existsSync(), isFalse);
      expect(other.existsSync(), isTrue);
      await discardLostPictures();
      expect(picker.asked, <String>['lost', 'lost']);
    });

    testWidgets('is looked for when the app starts', (tester) async {
      final picker = _Picker(const <int>[])..install();
      final app = await TestApp.pump(tester);
      expect(picker.asked, <String>['lost']);
      await app.dispose(tester);
    });

    testWidgets('and before the next picture, which would hide it', (
      tester,
    ) async {
      final picker = _Picker(fixtureImage('text_chunks.png'));
      expect(await _captureWith(tester, picker), isNotNull);
      expect(picker.asked, <String>['lost', 'camera']);
    });

    test('a phone that cannot say holds nothing up', () async {
      final previous = ImagePickerPlatform.instance;
      addTearDown(() => ImagePickerPlatform.instance = previous);
      ImagePickerPlatform.instance = _Mute();
      await discardLostPictures();
    });

    test('an iPhone has none, and is not asked', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final picker = _Picker(const <int>[])..install();
      await discardLostPictures();
      expect(picker.asked, isEmpty);
    });
  });

  group('what leaves captureImage', () {
    testWidgets('a photo with GPS comes back without it, still upright', (
      tester,
    ) async {
      final picked = jpegWith(<List<int>>[
        jfifSegment,
        exifSegment(endian: Endian.little, orientation: 6),
        xmpSegment,
        commentSegment,
        iccSegment,
      ]);
      final result = await _capture(tester, picked);
      expect(result, isNotNull);
      final bytes = result!.bytes;
      // The type the bytes say, not the scaled copy's ".webp" name.
      expect(result.contentType, 'image/jpeg');
      expect(remainingImageMetadata(bytes), isEmpty);
      for (final leak in <String>[
        'GPS',
        'PhoneMaker',
        'Admiralty',
        'xpacket',
      ]) {
        expect(hasText(bytes, leak), isFalse, reason: '"$leak" survived');
      }
      expect(app1Segments(bytes), <List<int>>[orientationSegment(6)]);
      expect(hasBytes(bytes, iccSegment), isTrue);
      expect(scanOf(bytes), scanOf(picked));
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('PNG and WebP come back stripped too', (tester) async {
      for (final (name, type) in <(String, String)>[
        ('text_chunks.png', 'image/png'),
        ('xmp_exif.webp', 'image/webp'),
      ]) {
        final picked = fixtureImage(name);
        final result = await _capture(tester, picked);
        expect(result?.contentType, type);
        expect(result?.bytes, stripImageMetadata(picked).bytes);
        expect(remainingImageMetadata(result!.bytes), isEmpty);
      }
    });

    for (final (what, bytes) in <(String, List<int>)>[
      ('a damaged JPEG', fixtureImage('gps_exif.jpg').sublist(0, 4000)),
      ('a GIF', ascii('GIF89a\x01\x00\x01\x00')),
      ('an animated WebP', fixtureImage('xmp_exif.webp')..[20] |= 0x02),
      ('nothing at all', <int>[]),
    ]) {
      testWidgets('$what is refused with a message, never uploaded as is', (
        tester,
      ) async {
        final result = await _capture(
          tester,
          bytes,
          whileOpen: () async {
            expect(find.text(l10n.captureUnusable), findsOneWidget);
            await tester.tap(find.text(l10n.captureUnusableOk));
          },
        );
        expect(result, isNull);
        expect(find.byType(AlertDialog), findsNothing);
      });
    }
  });
}
