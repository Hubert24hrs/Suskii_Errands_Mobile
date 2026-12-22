import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/features/customer/rating_sheet.dart';

/// Refuses every rating the way the server does once the window has passed.
class _ClosedWindow implements RatingRepository {
  int calls = 0;

  @override
  Future<Rating?> getMyRatingForJob(String jobId) async => null;

  @override
  Future<Rating> submitRating({
    required String jobId,
    required int stars,
    required String idempotencyKey,
    List<String> tagKeys = const <String>[],
    String? comment,
  }) async {
    calls++;
    throw const AppError('ERR_RATING_WINDOW_CLOSED');
  }
}

/// 2026-12-10, found on the phone: a refused rating showed its error as a
/// snackbar on the page under the sheet, so Submit looked like it did
/// nothing. The reason now appears inside the sheet.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  testWidgets('a refused rating says why inside the sheet', (tester) async {
    final repo = _ClosedWindow();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [ratingRepositoryProvider.overrideWithValue(repo)],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showRatingSheet(context, 'job-1'),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.star_outline_rounded).last);
    await tester.pump();
    await tester.tap(find.text(l10n.ratingSubmit));
    await tester.pumpAndSettle();

    expect(repo.calls, 1);
    expect(
      find.descendant(
        of: find.byType(BottomSheet),
        matching: find.widgetWithText(SInlineError, l10n.errRatingWindowClosed),
      ),
      findsOneWidget,
    );
    // The sheet stays open, so the reason is read where the button was.
    expect(find.text(l10n.ratingSubmit), findsOneWidget);
  });
}
