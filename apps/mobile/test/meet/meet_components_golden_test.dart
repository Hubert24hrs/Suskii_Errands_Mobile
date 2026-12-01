@Tags(<String>['golden'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_design/suskii_design.dart';

import '../support/harness.dart';

/// The Suskii Meet v5 components (M1-PR10, design §6.4) on the forced-dark
/// Meet theme, at phone size, with the illustrated placeholders that stand
/// in for photos everywhere outside the real app (never a real face).
/// Recorded on Linux only, through `goldens-record.yaml`. No emoji: the test
/// fonts have none, so they would draw as boxes.
void main() {
  Future<void> shoot(WidgetTester tester, String name, Widget child) async {
    await loadAppFonts();
    tester.view
      ..physicalSize = kPhoneSize
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: SAppTheme.dark(),
        home: MediaQuery(
          data: const MediaQueryData(size: kPhoneSize, disableAnimations: true),
          child: Scaffold(
            backgroundColor: MeetColors.dark.background,
            body: child,
          ),
        ),
      ),
    );
    await tester.pump();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('../goldens/meet/$name.png'),
    );
  }

  testWidgets('discover card with the rail and top bar', (tester) async {
    await shoot(
      tester,
      'meet_discover_card',
      Stack(
        children: <Widget>[
          Positioned.fill(
            bottom: 78,
            child: SCardDeck<String>(
              items: const <String>[
                'meet-p-zainab',
                'meet-p-tobi',
                'meet-p-kemi',
              ],
              keyOf: (s) => s,
              likeLabel: 'Like',
              passLabel: 'Pass',
              onSwipe: (_, _) {},
              cardBuilder: (context, id) => SPhotoCard(
                photoPaths: <String>['$id/p/1.jpg', '$id/p/2.jpg'],
                title: 'Zainab, 26',
                verified: true,
                verifiedLabel: 'Verified',
                tagLabel: 'New here',
                chips: const <Widget>[
                  SDistanceBandChip(label: 'Under 5 km'),
                  SPhotoChip(label: 'Friendship'),
                  SPhotoChip(label: 'Afrobeats'),
                ],
                sharedLine: 'You both love Afrobeats',
              ),
            ),
          ),
          const Positioned(
            top: 18,
            left: 0,
            right: 0,
            child: STopBar(
              leading: SPhotoIconButton(
                icon: Icons.home_outlined,
                tooltip: 'Home',
              ),
              centre: STodayPill(label: 'Today · 12 left'),
              onFilters: null,
              filtersLabel: 'Filters',
            ),
          ),
          Positioned(
            right: 14,
            bottom: 110,
            child: SActionRail(
              onLike: () {},
              onPass: () {},
              likeLabel: 'Like',
              passLabel: 'Pass',
              onSuperInterest: () {},
              superInterestLabel: 'Super interest',
            ),
          ),
        ],
      ),
    );
  });

  testWidgets('the match celebration and quick replies', (tester) async {
    await shoot(
      tester,
      'meet_match',
      SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(SSpacing.lg),
          child: Column(
            children: <Widget>[
              const SizedBox(height: 40),
              const SMatchCelebration(
                myPhotoPath: 'meet-p-ada/p/1.jpg',
                theirPhotoPath: 'meet-p-zainab/p/1.jpg',
                lead: "It's a",
                headline: 'Match!',
                semanticLabel: 'You and Zainab liked each other',
              ),
              const Spacer(),
              SQuickReplyBar(
                hintText: 'Say hi to Zainab',
                sendLabel: 'Send',
                onSend: (_) {},
              ),
            ],
          ),
        ),
      ),
    );
  });

  testWidgets('chat parts: tiles, bubbles, a game, the safety banners', (
    tester,
  ) async {
    await shoot(
      tester,
      'meet_chat_parts',
      ListView(
        padding: const EdgeInsets.all(SSpacing.lg),
        children: <Widget>[
          const SChatTile(
            photoPath: 'meet-p-chidi/pt/1.jpg',
            name: 'Chidi',
            verified: true,
            preview: 'Say hi within 24 hours',
            timeLabel: '2h left',
            remaining: Duration(hours: 2),
          ),
          const SChatTile(
            photoPath: 'meet-p-kofi/pt/1.jpg',
            name: 'Kofi',
            preview: 'Haha, your turn on the game!',
            timeLabel: '14:20',
            unread: 12,
          ),
          const SizedBox(height: SSpacing.md),
          const SChatBubble(
            mine: false,
            text: 'Hi! I saw you like cooking too. What do you make?',
          ),
          const SizedBox(height: SSpacing.sm),
          const SChatBubble(
            mine: true,
            text: 'Mostly jollof, and a pepper soup when it rains.',
            seenLabel: 'Seen',
          ),
          const SizedBox(height: SSpacing.sm),
          const SChatBubble(mine: false, removedText: 'Message removed'),
          const SGameCard(
            title: 'This or that',
            prompt: 'Jollof rice or fried rice?',
            myAnswer: 'Jollof rice',
            theirAnswer: 'Jollof rice',
            resultLabel: 'Same pick!',
          ),
          const SSafetyBanner(
            message: "Phone numbers, emails, links and social handles can't be shared in Meet.",
          ),
          const SizedBox(height: SSpacing.md),
          const SSafetyTipCard(
            title: 'Stay safe',
            body: "Keep chatting on Suskii. Never send money or gift cards to someone you haven't met.",
          ),
        ],
      ),
    );
  });

  testWidgets('lists: stories, new matches, Nearby and a meet-up ticket', (
    tester,
  ) async {
    await shoot(
      tester,
      'meet_lists_parts',
      ListView(
        padding: const EdgeInsets.all(SSpacing.lg),
        children: <Widget>[
          const Row(
            children: <Widget>[
              SStoryRing(
                photoPath: 'meet-p-ada/pt/1.jpg',
                label: 'You',
                isMe: true,
              ),
              SStoryRing(
                photoPath: 'meet-p-chidi/pt/1.jpg',
                label: 'Chidi',
                segments: 2,
              ),
              SStoryRing(
                photoPath: 'meet-p-kofi/pt/1.jpg',
                label: 'Kofi',
                seen: 1,
              ),
            ],
          ),
          const SizedBox(height: SSpacing.lg),
          const Row(
            children: <Widget>[
              SMatchBubble(
                photoPath: 'meet-p-chidi/pt/1.jpg',
                name: 'Chidi',
                remaining: Duration(hours: 2),
              ),
              SMatchBubble(
                photoPath: 'meet-p-zainab/pt/1.jpg',
                name: 'Zainab',
                remaining: Duration(hours: 20),
              ),
              SMatchBubble(photoPath: 'meet-p-kofi/pt/1.jpg', name: 'Kofi'),
            ],
          ),
          const SizedBox(height: SSpacing.lg),
          const Row(
            children: <Widget>[
              SVisibleToggle(
                visible: true,
                visibleLabel: 'Visible',
                hiddenLabel: 'Hidden',
              ),
              SizedBox(width: SSpacing.sm),
              SVisibleToggle(
                visible: false,
                visibleLabel: 'Visible',
                hiddenLabel: 'Hidden',
              ),
              Spacer(),
              SUnreadBadge(count: 3, semanticLabel: '3 unread'),
            ],
          ),
          const SizedBox(height: SSpacing.lg),
          SIntentChips(
            labels: const <String>['Everyone', 'Love', 'Friendship', 'Hangout'],
            selected: const <int>{0},
            onSelected: (_) {},
          ),
          const SizedBox(height: SSpacing.lg),
          const SizedBox(
            height: 180,
            child: Row(
              children: <Widget>[
                Expanded(
                  child: SNearbyTile(
                    photoPath: 'meet-p-amaka/pt/1.jpg',
                    title: 'Amaka, 25',
                    subtitle: 'Active today',
                  ),
                ),
                SizedBox(width: SSpacing.sm),
                Expanded(
                  child: SNearbyTile(
                    photoPath: 'meet-p-femi/pt/1.jpg',
                    title: 'Femi, 28',
                    subtitle: 'Active this week',
                    verified: true,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: SSpacing.lg),
          const STicketCard(
            day: '14',
            month: 'Dec',
            title: 'Sunday picnic at Muri Okunola Park',
            when: 'Sun 14 Dec · 15:00',
            where: 'Victoria Island, Lagos',
            goingLabel: '8 going',
            hostInitial: 'C',
            attendeeInitials: <String>['A', 'K', 'T'],
          ),
        ],
      ),
    );
  });
}
