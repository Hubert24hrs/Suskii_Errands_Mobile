import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_mobile/app/router.dart';

/// Meet's redirects (design §6.2): flag off keeps today's meet-ups page,
/// the gate, onboarding, the suspended landing, features switched off, and
/// Events always reachable.
void main() {
  MeetState state({
    MeetEligibility eligibility = MeetEligibility.eligible,
    int? accepted = 1,
    MeetProfileStatus? profile = MeetProfileStatus.active,
    bool suspended = false,
    List<MeetFeature> features = MeetFeature.values,
  }) => MeetState(
    v5: true,
    features: <String>[for (final f in features) f.wire],
    eligibility: eligibility,
    guidelines: MeetGuidelines(requiredVersion: 1, acceptedVersion: accepted),
    profile: profile == null
        ? null
        : MeetProfileSummary(
            id: 'p',
            status: profile,
            discoverable: true,
            paused: false,
            verified: false,
            held: false,
          ),
    suspension: suspended
        ? MeetSuspension(endsAt: clock.now().add(const Duration(days: 1)))
        : null,
  );

  test('nothing moves until meet_get_state answers', () {
    expect(meetRedirect(AppRoutes.meet, null), isNull);
    expect(meetRedirect(AppRoutes.meetDiscover, null), isNull);
  });

  test("Meet v5 off: /meet is today's page and every v5 route leads to it", () {
    expect(meetRedirect(AppRoutes.meet, MeetState.off), isNull);
    expect(meetRedirect(AppRoutes.meetDiscover, MeetState.off), AppRoutes.meet);
    expect(meetRedirect('/meet/chats/c-1', MeetState.off), AppRoutes.meet);
    expect(meetRedirect('/meet/events/meet-1', MeetState.off), isNull);
    expect(meetRedirect(AppRoutes.meetNew, MeetState.off), isNull);
  });

  test('entering Meet lands straight on Discover', () {
    expect(meetRedirect(AppRoutes.meet, state()), AppRoutes.meetDiscover);
    expect(meetRedirect(AppRoutes.meetDiscover, state()), isNull);
    expect(
      meetRedirect(AppRoutes.meetWelcome, state()),
      AppRoutes.meetDiscover,
    );
    expect(meetRedirect(AppRoutes.meetOnboarding, state()), isNull);
  });

  test('the 18+ check-in and the guidelines come first', () {
    final none = state(eligibility: MeetEligibility.none, profile: null);
    expect(meetRedirect(AppRoutes.meet, none), AppRoutes.meetWelcome);
    expect(meetRedirect(AppRoutes.meetDiscover, none), AppRoutes.meetWelcome);
    expect(meetRedirect(AppRoutes.meetOnboarding, none), AppRoutes.meetWelcome);
    expect(meetRedirect(AppRoutes.meetWelcome, none), isNull);
    final refused = state(eligibility: MeetEligibility.refused, profile: null);
    expect(meetRedirect('/meet/chats/c-1', refused), AppRoutes.meetWelcome);
    final outdated = state(accepted: 0);
    expect(
      meetRedirect(AppRoutes.meetDiscover, outdated),
      AppRoutes.meetWelcome,
    );
    // The safety centre and meet-ups stay open to everybody.
    expect(meetRedirect(AppRoutes.meetSafety, none), isNull);
    expect(meetRedirect('/meet/events/meet-1', refused), isNull);
  });

  test('no profile yet: onboarding, which stays open once photos are in', () {
    final noProfile = state(profile: null);
    expect(meetRedirect(AppRoutes.meet, noProfile), AppRoutes.meetOnboarding);
    expect(
      meetRedirect(AppRoutes.meetLikes, noProfile),
      AppRoutes.meetOnboarding,
    );
    final draft = state(profile: MeetProfileStatus.draft);
    expect(
      meetRedirect(AppRoutes.meetDiscover, draft),
      AppRoutes.meetOnboarding,
    );
    final pending = state(profile: MeetProfileStatus.pendingReview);
    expect(meetRedirect(AppRoutes.meetOnboarding, pending), isNull);
    expect(meetRedirect(AppRoutes.meet, pending), AppRoutes.meetDiscover);
  });

  test('suspended: the safety centre and the blocked list only', () {
    final s = state(suspended: true);
    expect(meetRedirect(AppRoutes.meet, s), '/meet/safety?suspended=1');
    expect(meetRedirect(AppRoutes.meetDiscover, s), '/meet/safety?suspended=1');
    expect(meetRedirect(AppRoutes.meetSafety, s), isNull);
    expect(meetRedirect(AppRoutes.meetMeBlocked, s), isNull);
  });

  test('a route whose feature is off goes to Discover', () {
    final s = state(features: <MeetFeature>[MeetFeature.discovery]);
    expect(meetRedirect('/meet/chats/c-1', s), AppRoutes.meetDiscover);
    expect(meetRedirect(AppRoutes.meetStatusNew, s), AppRoutes.meetDiscover);
    expect(meetRedirect('/meet/games/r-1', s), AppRoutes.meetDiscover);
    expect(meetRedirect(AppRoutes.meetMeVerify, s), AppRoutes.meetDiscover);
    expect(meetRedirect(AppRoutes.meetChats, s), isNull);
  });
}
