import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';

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

  group('SVerifiedBadge', () {
    const badge = SVerifiedBadge(label: 'Verified', meaning: 'ID was checked.');

    testWidgets('a shield with a check mark and the word, and the sentence on '
        'a tap', (tester) async {
      await tester.pumpWidget(_wrap(const Center(child: badge)));
      expect(find.text('Verified'), findsOneWidget);
      // Meet marks its people with a round tick.
      expect(find.byIcon(Icons.verified_user), findsOneWidget);
      expect(find.text('ID was checked.'), findsNothing);
      await tester.tap(find.byType(SVerifiedBadge));
      await tester.pumpAndSettle();
      expect(find.text('ID was checked.'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.text('ID was checked.'), findsNothing);
    });

    testWidgets('a screen reader hears the sentence, once', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(_wrap(const Center(child: badge)));
      expect(find.bySemanticsLabel('ID was checked.'), findsOneWidget);
      expect(find.bySemanticsLabel('Verified'), findsNothing);
      handle.dispose();
    });

    testWidgets('it stays inside a narrow place at large text', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        _wrap(const Center(child: SizedBox(width: 90, child: badge))),
      );
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.byType(SVerifiedBadge)).width, 90);
    });
  });

  group('STextField', () {
    testWidgets('the helper wraps, and an error takes its place whole', (
      tester,
    ) async {
      const long =
          'A sentence that is far too long for one line on a small phone and '
          'has to be read to its end';
      Widget field({String? errorText}) => _wrap(
        Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            width: 400,
            child: STextField(
              label: 'Number',
              helper: long,
              errorText: errorText,
            ),
          ),
        ),
      );
      void isWhole(String words) {
        final text = tester.renderObject<RenderParagraph>(find.text(words));
        // More than two lines of the size it is written in.
        expect(text.size.height, greaterThan(40));
        expect(text.didExceedMaxLines, isFalse);
      }

      await tester.pumpWidget(field());
      isWhole(long);
      await tester.pumpWidget(field(errorText: '$long!'));
      await tester.pumpAndSettle();
      expect(find.text(long), findsNothing);
      isWhole('$long!');
    });

    testWidgets('a personal field is neither corrected nor learned', (
      tester,
    ) async {
      await tester.pumpWidget(_wrap(const STextField(label: 'Number')));
      TextField field() => tester.widget<TextField>(find.byType(TextField));
      expect(field().autocorrect ?? true, isTrue);
      expect(field().enableIMEPersonalizedLearning, isTrue);
      await tester.pumpWidget(
        _wrap(const STextField(label: 'Number', personal: true)),
      );
      expect(field().autocorrect, isFalse);
      expect(field().enableSuggestions, isFalse);
      expect(field().enableIMEPersonalizedLearning, isFalse);
    });

    testWidgets('with semanticLabel the field has its name, said once', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _wrap(const STextField(label: 'Number', semanticLabel: 'Number')),
      );
      expect(
        tester.getSemantics(find.byType(EditableText)),
        isSemantics(label: 'Number', isTextField: true),
      );
      expect(find.bySemanticsLabel('Number'), findsOneWidget);
      handle.dispose();
    });
  });

  testWidgets('SButton takes a second line where it is allowed one', (
    tester,
  ) async {
    const label = 'See errands near you';
    Widget button(int maxLines) => _wrap(
      Center(
        child: SizedBox(
          width: 260,
          child: SButton(label: label, maxLines: maxLines, onPressed: () {}),
        ),
      ),
    );
    RenderParagraph text() => tester.renderObject<RenderParagraph>(
      find.descendant(of: find.text(label), matching: find.byType(RichText)),
    );
    await tester.pumpWidget(button(1));
    expect(text().didExceedMaxLines, isTrue);
    await tester.pumpWidget(button(2));
    expect(text().didExceedMaxLines, isFalse);
  });

  group('SOfferCard', () {
    Offer offer(String name) => Offer(
      id: 'o',
      requestId: 'r',
      providerId: 'p',
      providerName: name,
      providerRating: 0,
      providerTrustLevel: TrustLevel.new_,
      amount: const Money(100, 'NGN'),
      status: OfferStatus.pending,
      round: 1,
      createdAt: DateTime.utc(2026),
    );

    Widget card(String name, {Widget? badge}) => _wrap(
      Align(
        alignment: Alignment.topCenter,
        child: SOfferCard(
          offer: offer(name),
          unnamedLabel: 'Provider',
          acceptLabel: 'Accept',
          counterLabel: 'Counter',
          declineLabel: 'Decline',
          etaLabel: '',
          badge: badge,
        ),
      ),
    );

    testWidgets('the badge stands beside the name, and under a long one', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const badge = SVerifiedBadge(label: 'Verified', meaning: 'Checked.');
      await tester.pumpWidget(card('Musa', badge: badge));
      await tester.pumpAndSettle();
      final beside = tester.getCenter(find.byType(SVerifiedBadge));
      expect(beside.dx, greaterThan(tester.getRect(find.text('Musa')).right));
      expect(beside.dy, closeTo(tester.getCenter(find.text('Musa')).dy, 6));

      const long = 'Oluwaseun Adebayo-Johnson Enterprises';
      await tester.pumpWidget(card(long, badge: badge));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        tester.getRect(find.byType(SVerifiedBadge)).top,
        greaterThanOrEqualTo(tester.getRect(find.text(long)).bottom),
      );

      await tester.pumpWidget(card('Musa'));
      expect(find.byType(SVerifiedBadge), findsNothing);
    });
  });
}
