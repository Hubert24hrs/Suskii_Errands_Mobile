import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';

Widget _host(Widget child) => MaterialApp(
  theme: SAppTheme.dark(),
  home: Scaffold(body: child),
);

void main() {
  group('SCardDeck', () {
    late List<String> items;
    late List<(String, SDeckSwipe)> swiped;

    Widget deck({SCardDeckController? controller}) => _host(
      StatefulBuilder(
        builder: (context, setState) => SCardDeck<String>(
          items: items,
          keyOf: (s) => s,
          controller: controller,
          likeLabel: 'Like',
          passLabel: 'Pass',
          superInterestLabel: 'Super interest',
          cardBuilder: (context, item) =>
              SPhotoCard(photoPaths: <String>['$item/p/1.jpg'], title: item),
          onSwipe: (item, swipe) {
            swiped.add((item, swipe));
            setState(() => items.remove(item));
          },
        ),
      ),
    );

    setUp(() {
      items = <String>['Ada, 27', 'Tobi, 31', 'Kemi, 24', 'Femi, 28'];
      swiped = <(String, SDeckSwipe)>[];
    });

    testWidgets('a drag past the threshold likes; a short one springs back', (
      tester,
    ) async {
      await tester.pumpWidget(deck());
      await tester.drag(find.text('Ada, 27'), const Offset(60, 0));
      await tester.pumpAndSettle();
      expect(swiped, isEmpty);
      await tester.drag(find.text('Ada, 27'), const Offset(500, 0));
      await tester.pumpAndSettle();
      expect(swiped.single, ('Ada, 27', SDeckSwipe.like));
      await tester.drag(find.text('Tobi, 31'), const Offset(-500, 0));
      await tester.pumpAndSettle();
      expect(swiped.last, ('Tobi, 31', SDeckSwipe.pass));
    });

    testWidgets('buttons drive it through the controller', (tester) async {
      final controller = SCardDeckController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(deck(controller: controller));
      controller.pass();
      await tester.pumpAndSettle();
      controller.superInterest();
      await tester.pumpAndSettle();
      expect(swiped, <(String, SDeckSwipe)>[
        ('Ada, 27', SDeckSwipe.pass),
        ('Tobi, 31', SDeckSwipe.superInterest),
      ]);
    });

    testWidgets('the top card offers Like and Pass to assistive tech', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(deck());
      SemanticsNode? node;
      bool visit(SemanticsNode n) {
        if ((n.getSemanticsData().customSemanticsActionIds ?? <int>[])
            .isNotEmpty) {
          node = n;
          return false;
        }
        n.visitChildren(visit);
        return node == null;
      }

      visit(
        tester
            .binding
            .renderViews
            .first
            .owner!
            .semanticsOwner!
            .rootSemanticsNode!,
      );
      final ids = node!.getSemanticsData().customSemanticsActionIds!;
      final labels = <String>[
        for (final id in ids) CustomSemanticsAction.getAction(id)!.label!,
      ];
      expect(labels, containsAll(<String>['Like', 'Pass', 'Super interest']));
      final likeId = ids.firstWhere(
        (id) => CustomSemanticsAction.getAction(id)!.label == 'Like',
      );
      tester.binding.renderViews.first.owner!.semanticsOwner!.performAction(
        node!.id,
        SemanticsAction.customAction,
        likeId,
      );
      await tester.pumpAndSettle();
      expect(swiped.single, ('Ada, 27', SDeckSwipe.like));
      handle.dispose();
    });

    testWidgets('reduced motion commits without flying', (tester) async {
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: deck(),
        ),
      );
      await tester.drag(find.text('Ada, 27'), const Offset(500, 0));
      await tester.pump();
      expect(swiped.single.$2, SDeckSwipe.like);
    });
  });

  testWidgets('the rail has a labelled button for every action', (
    tester,
  ) async {
    var liked = 0;
    var passed = 0;
    await tester.pumpWidget(
      _host(
        Center(
          child: SActionRail(
            onLike: () => liked++,
            onPass: () => passed++,
            likeLabel: 'Like',
            passLabel: 'Pass',
            onSuperInterest: () {},
            superInterestLabel: 'Super interest',
          ),
        ),
      ),
    );
    await tester.tap(find.bySemanticsLabel('Like'));
    await tester.tap(find.bySemanticsLabel('Pass'));
    expect((liked, passed), (1, 1));
    expect(find.byTooltip('Super interest'), findsOneWidget);
    // M1 has no reach requests: no chat button unless asked for.
    expect(find.byIcon(Icons.chat_bubble_outline_rounded), findsNothing);
  });

  testWidgets('the unread badge caps at 9+ and hides at zero', (tester) async {
    await tester.pumpWidget(
      _host(
        const Column(
          children: <Widget>[
            SUnreadBadge(count: 0),
            SUnreadBadge(count: 3),
            SUnreadBadge(count: 14),
          ],
        ),
      ),
    );
    expect(find.text('3'), findsOneWidget);
    expect(find.text('9+'), findsOneWidget);
    expect(find.text('0'), findsNothing);
  });

  testWidgets('the composer keeps the draft until the caller clears it', (
    tester,
  ) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    final sent = <String>[];
    await tester.pumpWidget(
      _host(
        SQuickReplyBar(
          controller: controller,
          hintText: 'Say hi',
          sendLabel: 'Send',
          onSend: sent.add,
          quickReplies: const <String>['\u{1F44B}'],
          onQuickReply: sent.add,
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'Hello there');
    await tester.tap(find.bySemanticsLabel('Send'));
    await tester.tap(find.text('\u{1F44B}'));
    expect(sent, <String>['Hello there', '\u{1F44B}']);
    expect(controller.text, 'Hello there');
  });

  testWidgets('a removed message keeps its place, without its words', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        const Column(
          children: <Widget>[
            SChatBubble(mine: false, removedText: 'Message removed'),
            SChatBubble(mine: true, text: 'Hi', seenLabel: 'Seen'),
          ],
        ),
      ),
    );
    expect(find.text('Message removed'), findsOneWidget);
    expect(find.text('Seen'), findsOneWidget);
  });

  testWidgets('photos without a loader draw the illustration, never a URL', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        const SizedBox(
          width: 100,
          height: 100,
          child: SNetworkPhoto(path: 'p/1.jpg'),
        ),
      ),
    );
    expect(find.byType(SMeetPlaceholder), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('photos read through the loader in scope', (tester) async {
    final asked = <String>[];
    await tester.pumpWidget(
      _host(
        MeetPhotoScope(
          loader: (path) async {
            asked.add(path);
            return <int>[];
          },
          child: const SizedBox(
            width: 100,
            height: 100,
            child: SNetworkPhoto(path: 'meet-p-ada/p/1.jpg'),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(asked, <String>['meet-p-ada/p/1.jpg']);
    // Until (and unless) the bytes decode, the illustration stands in.
    expect(find.byType(SMeetPlaceholder), findsOneWidget);
  });
}
