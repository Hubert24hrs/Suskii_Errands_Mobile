import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/features/shared/job_card.dart';

/// 2026-12-31, on a phone: a long place name ran into the price beside it.
void main() {
  const place = 'Test gate, near the blue shop and the old filling station';
  const kind = 'Errands and delivery, with a very long name of a service';

  testWidgets('long words keep their distance from what stands beside them', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: SAppTheme.light(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: JobCard(
            categoryLabel: kind,
            job: JobRequest(
              id: 'req-1',
              customerId: 'user-1',
              categoryId: 'cat-1',
              isCustomCategory: false,
              description: 'Collect a parcel.',
              mediaPaths: const <String>[],
              pickup: const PlaceRef(label: place),
              urgency: Urgency.standard,
              status: JobStatus.confirmed,
              createdAt: DateTime.utc(2026, 12, 31),
              agreedPrice: const Money(320000, 'NGN'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final price = tester.getRect(find.textContaining('3,200'));
    expect(price.left - tester.getRect(find.text(place)).right, 12);
    final status = tester.getRect(find.byType(SStatusChip));
    expect(status.left - tester.getRect(find.text(kind)).right, 8);
    expect(price.right, lessThanOrEqualTo(360));
  });
}
