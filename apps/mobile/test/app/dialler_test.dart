import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_mobile/app/dialler.dart';

/// url_launcher's default platform in a test: its method channel.
const MethodChannel _launcher = MethodChannel(
  'plugins.flutter.io/url_launcher',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(_launcher, null));

  test('a number becomes a tel: link with only what a dialler uses', () {
    expect(diallerUri('112').toString(), 'tel:112');
    expect(diallerUri('0551 000 900').toString(), 'tel:0551000900');
    expect(diallerUri('+250 (788) 000-000').toString(), 'tel:+250788000000');
    expect(diallerUri(''), isNull);
    expect(diallerUri('help'), isNull);
    expect(diallerUri('11+2'), isNull);
    expect(diallerUri('*112#'), isNull);
  });

  test('the dialler is handed the tel: link, not a web view', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(_launcher, (MethodCall call) async {
      calls.add(call);
      return true;
    });
    expect(await openDialler('112'), isTrue);
    final call = calls.single;
    expect(call.method, 'launch');
    final args = call.arguments as Map<Object?, Object?>;
    expect(args['url'], 'tel:112');
    expect(args['useWebView'], isFalse);
  });

  test('a phone that cannot dial answers false, never throws', () async {
    messenger.setMockMethodCallHandler(
      _launcher,
      (MethodCall call) async => throw PlatformException(code: 'NO_ACTIVITY'),
    );
    expect(await openDialler('112'), isFalse);
    expect(await openDialler('help'), isFalse);
  });
}
