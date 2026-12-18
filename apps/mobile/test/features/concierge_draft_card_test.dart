import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/features/customer/concierge_page.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

Future<void> _pump(WidgetTester tester, ConciergeDraft draft) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        categoriesProvider.overrideWith(
          (ref) async => const <ServiceCategory>[],
        ),
      ],
      child: MaterialApp(
        theme: SAppTheme.light(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SingleChildScrollView(
            child: ConciergeDraftSummaryCard(draft: draft),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('every field Post request sends is on the card', (tester) async {
    await _pump(
      tester,
      ConciergeDraft(
        isCustomCategory: true,
        customCategoryLabel: 'Fetch a parcel',
        missingSlots: const <String>[],
        description: 'Collect the parcel from the gateman',
        pickup: const PlaceRef(
          label: '4 Allen Avenue',
          landmarkNote: 'Blue gate',
        ),
        destination: const PlaceRef(
          label: '9 Awolowo Road',
          landmarkNote: 'Opposite the pharmacy',
        ),
        urgency: Urgency.urgent,
        scheduledAt: DateTime(2026, 12, 20, 14, 30),
      ),
    );
    expect(find.text('Fetch a parcel'), findsOneWidget);
    expect(find.text('Collect the parcel from the gateman'), findsOneWidget);
    expect(
      find.text('${l10n.detailPickupLabel}: 4 Allen Avenue'),
      findsOneWidget,
    );
    expect(find.text('${l10n.detailLandmarkLabel}: Blue gate'), findsOneWidget);
    expect(
      find.text('${l10n.detailDestinationLabel}: 9 Awolowo Road'),
      findsOneWidget,
    );
    expect(
      find.text('${l10n.detailLandmarkLabel}: Opposite the pharmacy'),
      findsOneWidget,
    );
    expect(
      find.text('${l10n.detailUrgencyLabel}: ${l10n.urgencyUrgent}'),
      findsOneWidget,
    );
    final scheduled = find.textContaining('${l10n.detailScheduledLabel}: ');
    expect(scheduled, findsOneWidget);
    // The time as well as the day: a scheduled errand is posted with both.
    expect(tester.widget<Text>(scheduled).data, contains('2:30'));
  });

  testWidgets('with no urgency given, the card says the one that is posted', (
    tester,
  ) async {
    await _pump(
      tester,
      const ConciergeDraft(
        isCustomCategory: true,
        customCategoryLabel: 'Fetch a parcel',
        missingSlots: <String>[],
        pickup: PlaceRef(label: '4 Allen Avenue'),
      ),
    );
    expect(
      find.text('${l10n.detailUrgencyLabel}: ${l10n.urgencyStandard}'),
      findsOneWidget,
    );
    expect(find.textContaining('${l10n.detailLandmarkLabel}:'), findsNothing);
    expect(find.textContaining('${l10n.detailScheduledLabel}:'), findsNothing);
  });
}
