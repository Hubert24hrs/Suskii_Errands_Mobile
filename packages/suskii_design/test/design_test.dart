import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';

Widget _wrap(Widget child, {bool dark = false}) => MaterialApp(
  theme: SAppTheme.light(),
  darkTheme: SAppTheme.dark(),
  themeMode: dark ? ThemeMode.dark : ThemeMode.light,
  home: Scaffold(body: child),
);

void main() {
  testWidgets('SButton renders label and respects loading', (tester) async {
    await tester.pumpWidget(_wrap(const SButton(label: 'Continue')));
    expect(find.text('Continue'), findsOneWidget);

    await tester.pumpWidget(_wrap(const SButton(label: 'Pay', loading: true)));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Pay'), findsNothing);
  });

  testWidgets('SButton enforces 48dp touch target', (tester) async {
    await tester.pumpWidget(_wrap(const SButton(label: 'Go')));
    final size = tester.getSize(find.byType(SButton));
    expect(size.height, greaterThanOrEqualTo(SSpacing.minTouchTarget));
  });

  testWidgets('empty/error/offline states render', (tester) async {
    await tester.pumpWidget(
      _wrap(const SEmptyState(icon: Icons.inbox, title: 'Nothing here')),
    );
    expect(find.text('Nothing here'), findsOneWidget);

    await tester.pumpWidget(
      _wrap(const SErrorState(title: 'Failed', retryLabel: 'Retry')),
    );
    expect(find.text('Retry'), findsOneWidget);

    await tester.pumpWidget(_wrap(const SOfflineBanner(label: 'Offline')));
    expect(find.text('Offline'), findsOneWidget);
  });

  testWidgets('themes build in light and dark', (tester) async {
    await tester.pumpWidget(_wrap(const SButton(label: 'Light')));
    await tester.pumpWidget(_wrap(const SButton(label: 'Dark'), dark: true));
    expect(find.text('Dark'), findsOneWidget);
  });

  testWidgets('SRatingInput reports selection', (tester) async {
    var picked = 0;
    await tester.pumpWidget(
      _wrap(SRatingInput(value: 0, onChanged: (int v) => picked = v)),
    );
    await tester.tap(find.byType(IconButton).at(3));
    expect(picked, 4);
  });

  group('SPhoneField', () {
    const codes = <SDialCode>[
      SDialCode(countryCode: 'NG', dialCode: '+234'),
      SDialCode(countryCode: 'RW', dialCode: '+250'),
    ];
    const number = ValueKey<String>('number');

    /// The picker's and the number's places at [textScale].
    Future<(Rect, Rect)> layout(
      WidgetTester tester, {
      double textScale = 1,
      ValueChanged<SDialCode>? onCodeChanged,
      TextEditingController? controller,
    }) async {
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        _wrap(
          SPhoneField(
            label: 'Mobile number',
            codes: codes,
            selectedCode: codes.first,
            onCodeChanged: onCodeChanged ?? (_) {},
            fieldKey: number,
            controller: controller,
          ),
        ),
      );
      return (
        tester.getRect(find.byType(DropdownMenu<SDialCode>)),
        tester.getRect(find.byKey(number)),
      );
    }

    testWidgets('the code sits beside the number at the default size', (
      tester,
    ) async {
      final (picker, field) = await layout(tester);
      expect(picker.right, lessThanOrEqualTo(field.left));
      expect(picker.top, field.top);
    });

    testWidgets('and above it, at full width, at large text sizes', (
      tester,
    ) async {
      final (picker, field) = await layout(tester, textScale: 2);
      expect(picker.bottom, lessThanOrEqualTo(field.top));
      expect(picker.width, field.width);
    });

    testWidgets('the field shows the code, the list names the country', (
      tester,
    ) async {
      SDialCode? chosen;
      await layout(tester, onCodeChanged: (SDialCode c) => chosen = c);
      final shown = tester.widget<EditableText>(
        find.descendant(
          of: find.byType(DropdownMenu<SDialCode>),
          matching: find.byType(EditableText),
        ),
      );
      expect(shown.controller.text, '+234');
      await tester.tap(find.byType(DropdownMenu<SDialCode>));
      await tester.pumpAndSettle();
      expect(find.text('NG +234'), findsWidgets);
      await tester.tap(find.text('RW +250').last);
      await tester.pumpAndSettle();
      expect(chosen, codes.last);
    });

    testWidgets('a number is taken as people write one', (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await layout(tester, controller: controller);
      await tester.enterText(find.byKey(number), '+234 (803) 123-4567.');
      expect(controller.text, '+234 (803) 123-4567.');
      await tester.enterText(find.byKey(number), '0803abc');
      expect(controller.text, '0803');
    });
  });
}
