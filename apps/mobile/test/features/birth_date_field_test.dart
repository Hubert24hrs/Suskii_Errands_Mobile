import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/features/provider/birth_date_field.dart';

import '../support/kyc.dart';

/// The birth date on an ID: typed, with the month chosen by its name.
void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  late BirthDateController typed;
  setUp(() => typed = BirthDateController());
  tearDown(() => typed.dispose());

  void enter(String day, int? month, String year) {
    typed.day.text = day;
    typed.month = month;
    typed.year.text = year;
  }

  group('the date', () {
    for (final (String day, int month, String year, DateTime date)
        in <(String, int, String, DateTime)>[
          ('1', 1, '1990', DateTime(1990)),
          ('09', 9, '1990', DateTime(1990, 9, 9)),
          ('29', 2, '2000', DateTime(2000, 2, 29)),
          ('31', 12, '1999', DateTime(1999, 12, 31)),
        ]) {
      test('$day.$month.$year is what was typed', () {
        enter(day, month, year);
        expect(typed.problem(l10n), isNull);
        expect(typed.date, date);
      });
    }

    for (final (String day, int month, String year) in <(String, int, String)>[
      ('31', 4, '1990'),
      ('30', 2, '2000'),
      ('29', 2, '2001'),
      ('0', 5, '1990'),
      ('32', 5, '1990'),
    ]) {
      // It would have been sent as a day of the next month.
      test('$day.$month.$year is none', () {
        enter(day, month, year);
        expect(typed.date, isNull);
        expect(typed.problem(l10n), l10n.idBirthDateImpossible);
      });
    }

    for (final (String day, int? month, String year)
        in <(String, int?, String)>[
          ('', null, ''),
          ('', 5, '1990'),
          ('5', null, '1990'),
          ('5', 5, ''),
        ]) {
      test('"$day" "$month" "$year" is not finished', () {
        enter(day, month, year);
        expect(typed.date, isNull);
        expect(typed.problem(l10n), l10n.idBirthDateEmpty);
      });
    }

    for (final year in <String>['9', '95', '199', '0000', '0095']) {
      test('the year $year is short', () {
        enter('5', 5, year);
        expect(typed.problem(l10n), l10n.idBirthYearShort);
      });
    }
  });

  group('the field', () {
    Future<void> show(
      WidgetTester tester, {
      String? problem,
      bool enabled = true,
      VoidCallback? onChanged,
      Size size = const Size(360, 640),
      double textScale = 1,
    }) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      onPhone(tester, size: size, textScale: textScale);
      await tester.pumpWidget(
        MaterialApp(
          theme: SAppTheme.light(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(SSpacing.lg),
              child: BirthDateField(
                controller: typed,
                problem: problem,
                enabled: enabled,
                onChanged: onChanged ?? () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('takes digits, and no more than there can be', (tester) async {
      await show(tester);
      await tester.enterText(birthDay, '1a23');
      await tester.enterText(birthYear, '19-9567');
      expect(typed.day.text, '12');
      expect(typed.year.text, '1995');
      for (final part in <Finder>[birthDay, birthYear]) {
        final field = tester.widget<TextField>(part);
        expect(field.keyboardType, TextInputType.number);
        // A keyboard that learns would keep somebody's birthday.
        expect(field.enableIMEPersonalizedLearning, isFalse);
        expect(field.enableSuggestions, isFalse);
      }
    });

    testWidgets('names the months, and says when one is chosen', (
      tester,
    ) async {
      var changes = 0;
      await show(tester, onChanged: () => changes++);
      await tester.tap(birthMonth);
      await tester.pumpAndSettle();
      expect(
        tester
            .widgetList<Text>(
              find.descendant(
                of: find.byType(MenuItemButton),
                matching: find.byType(Text),
              ),
            )
            .map((Text t) => t.data)
            .toSet(),
        <String>{
          'January',
          'February',
          'March',
          'April',
          'May',
          'June',
          'July',
          'August',
          'September',
          'October',
          'November',
          'December',
        },
      );
      await tester.tap(find.widgetWithText(MenuItemButton, 'April').last);
      await tester.pumpAndSettle();
      expect(typed.month, DateTime.april);
      expect(changes, 1);
    });

    testWidgets('a day and a year are changes too', (tester) async {
      var changes = 0;
      await show(tester, onChanged: () => changes++);
      await tester.enterText(birthDay, '1');
      await tester.enterText(birthYear, '1');
      expect(changes, 2);
    });

    testWidgets('stands still while the form is sent', (tester) async {
      await show(tester, enabled: false);
      expect(tester.widget<TextField>(birthDay).enabled, isFalse);
      expect(tester.widget<TextField>(birthYear).enabled, isFalse);
      await tester.tap(birthMonth, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(
        find.widgetWithText(MenuItemButton, 'April').hitTestable(),
        findsNothing,
      );
    });

    testWidgets('says what is wrong, also to a screen reader', (tester) async {
      final semantics = tester.ensureSemantics();
      await show(tester, problem: l10n.idBirthDateImpossible);
      expect(
        tester.getSemantics(find.text(l10n.idBirthDateImpossible)),
        isSemantics(label: l10n.idBirthDateImpossible, isLiveRegion: true),
      );
      for (final part in <String>[
        l10n.idBirthDay,
        l10n.idBirthMonth,
        l10n.idBirthYear,
      ]) {
        expect(
          find.semantics.byLabel('${l10n.idBirthDate}: $part'),
          findsOne,
          reason: part,
        );
      }
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      semantics.dispose();
    });

    for (final (Size size, double scale, bool beside) in <(Size, double, bool)>[
      (const Size(360, 640), 1, true),
      (const Size(412, 915), 1.15, true),
      (const Size(320, 640), 1, false),
      (const Size(360, 640), 1.3, false),
      (const Size(320, 640), 2, false),
    ]) {
      testWidgets(
        '${size.width.round()} points, text at ${(scale * 100).round()} '
        'percent: ${beside ? 'beside each other' : 'one under the other'}',
        (tester) async {
          await show(tester, size: size, textScale: scale);
          final day = tester.getRect(birthDay);
          final month = tester.getRect(birthMonth);
          final year = tester.getRect(birthYear);
          if (beside) {
            expect(month.left, greaterThan(day.right));
            expect(year.left, greaterThan(month.right));
          } else {
            expect(month.top, greaterThan(day.bottom));
            expect(year.top, greaterThan(month.bottom));
          }
          for (final part in <Rect>[day, month, year]) {
            expect(part.left, greaterThanOrEqualTo(0));
            expect(part.right, lessThanOrEqualTo(size.width));
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  });
}
