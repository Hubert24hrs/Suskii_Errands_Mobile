import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/features/customer/trip_share_box.dart';

/// Makes link after link, as the server does for a new key, and can refuse.
class _Safety implements SafetyRepository {
  final List<String> keys = <String>[];
  final List<String> stopped = <String>[];
  Object? failure;

  @override
  Future<TripShare> createTripShareLink(
    String jobId, {
    required String idempotencyKey,
  }) async {
    keys.add(idempotencyKey);
    final refused = failure;
    if (refused != null) {
      failure = null;
      throw refused;
    }
    final n = keys.toSet().length;
    return TripShare(
      id: 'share-$n',
      url: 'https://app.example/en/trip#$n',
      expiresAt: DateTime(2026, 12, 22, 14, 30),
    );
  }

  @override
  Future<void> stopTripShare(String shareId) async => stopped.add(shareId);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final copied = <String>[];
  late _Safety safety;

  setUp(() {
    copied.clear();
    safety = _Safety();
  });

  Future<AppLocalizations> pump(
    WidgetTester tester, {
    bool clipboard = true,
    bool canShare = true,
  }) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (MethodCall call) async {
        if (call.method != 'Clipboard.setData') return null;
        if (!clipboard) throw PlatformException(code: 'refused');
        copied.add(
          (call.arguments as Map<Object?, Object?>)['text']! as String,
        );
        return null;
      },
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [safetyRepositoryProvider.overrideWithValue(safety)],
        child: MaterialApp(
          theme: SAppTheme.light(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: TripShareBox(jobId: 'req-2', canShare: canShare),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return AppLocalizations.of(tester.element(find.byType(TripShareBox)));
  }

  testWidgets('a link is made, copied, shown with its end, and stopped', (
    WidgetTester tester,
  ) async {
    final l10n = await pump(tester);
    expect(find.text(l10n.tripShareHint), findsOneWidget);

    await tester.tap(find.text(l10n.trackingShareTrip));
    await tester.pumpAndSettle();
    expect(copied, <String>['https://app.example/en/trip#1']);
    expect(find.text('https://app.example/en/trip#1'), findsOneWidget);
    expect(find.text(l10n.tripShareWorksUntil('2:30 PM')), findsOneWidget);
    expect(find.text(l10n.tripShareCopied), findsOneWidget);

    await tester.tap(find.text(l10n.tripShareStop));
    await tester.pumpAndSettle();
    expect(safety.stopped, <String>['share-1']);
    expect(find.text(l10n.tripShareStopped), findsOneWidget);
    expect(find.text('https://app.example/en/trip#1'), findsNothing);

    // Sharing again is a new link, not an answer about the old one.
    await tester.tap(find.text(l10n.trackingShareTrip));
    await tester.pumpAndSettle();
    expect(safety.keys.toSet(), hasLength(2));
    expect(find.text('https://app.example/en/trip#2'), findsOneWidget);
  });

  testWidgets('a refusal is said in place, and the retry keeps its key', (
    WidgetTester tester,
  ) async {
    final l10n = await pump(tester);
    safety.failure = const AppError(ErrorCodes.network);
    await tester.tap(find.text(l10n.trackingShareTrip));
    await tester.pumpAndSettle();
    expect(find.text(l10n.errNetwork), findsOneWidget);

    await tester.tap(find.text(l10n.trackingShareTrip));
    await tester.pumpAndSettle();
    expect(safety.keys, hasLength(2));
    expect(safety.keys.toSet(), hasLength(1));
    expect(find.text(l10n.errNetwork), findsNothing);
  });

  testWidgets('an errand that is over offers no new link, and one made before '
      'can still be stopped', (WidgetTester tester) async {
    final l10n = await pump(tester);
    await tester.tap(find.text(l10n.trackingShareTrip));
    await tester.pumpAndSettle();

    await pump(tester, canShare: false);
    expect(find.text('https://app.example/en/trip#1'), findsOneWidget);
    await tester.tap(find.text(l10n.tripShareStop));
    await tester.pumpAndSettle();
    expect(safety.stopped, <String>['share-1']);
    expect(find.text(l10n.tripShareStopped), findsOneWidget);
    expect(find.text(l10n.trackingShareTrip), findsNothing);
    expect(find.text(l10n.tripShareHint), findsNothing);
  });

  testWidgets('a phone that refuses the clipboard still shows the link', (
    WidgetTester tester,
  ) async {
    final l10n = await pump(tester, clipboard: false);
    await tester.tap(find.text(l10n.trackingShareTrip));
    await tester.pumpAndSettle();
    expect(find.text('https://app.example/en/trip#1'), findsOneWidget);
    expect(find.text(l10n.tripShareCopied), findsNothing);
  });
}
