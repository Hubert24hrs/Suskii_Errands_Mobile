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

  test('until meet_get_state answers, Meet screens wait on /meet', () {
    // Loading, or failed (ERR_COUNTRY_NOT_SET, offline): either way the
    // access value is null, and no Meet screen is built or calls anything.
    expect(meetRedirect(AppRoutes.meet, null), isNull);
    expect(
      meetRedirect(AppRoutes.meetDiscover, null),
      '/meet?from=%2Fmeet%2Fdiscover',
    );
    expect(
      meetRedirect('/meet/chats/c-1', null, location: '/meet/chats/c-1?game=1'),
      '/meet?from=%2Fmeet%2Fchats%2Fc-1%3Fgame%3D1',
    );
    expect(meetRedirect(AppRoutes.meetOnboarding, null), startsWith('/meet?'));
    expect(meetRedirect('/meet/events/meet-1', null), isNull);
  });

  test('once Meet is confirmed, a held address goes on through the checks', () {
    const from = '/meet/chats/c-1?game=1';
    expect(meetRedirect(AppRoutes.meet, state(), from: from), from);
    // Meet off, or a failed read: today's page, whatever was asked for.
    expect(meetRedirect(AppRoutes.meet, MeetState.off, from: from), isNull);
    // Not in yet: the gate first, not the held address.
    expect(
      meetRedirect(
        AppRoutes.meet,
        state(eligibility: MeetEligibility.none),
        from: from,
      ),
      AppRoutes.meetWelcome,
    );
    // A held address whose feature is off is still refused.
    expect(
      meetRedirect(
        AppRoutes.meet,
        state(features: const <MeetFeature>[MeetFeature.discovery]),
        from: from,
      ),
      AppRoutes.meetDiscover,
    );
    // Only a Meet path is followed.
    expect(
      meetRedirect(AppRoutes.meet, state(), from: 'https://evil.example/x'),
      AppRoutes.meetDiscover,
    );
    expect(
      meetRedirect(AppRoutes.meet, state(), from: '/customer/home'),
      AppRoutes.meetDiscover,
    );
  });

  test('a link to the safety centre does not wait at the gate', () {
    String? cold(MeetState s) =>
        meetRedirect(AppRoutes.meet, s, from: AppRoutes.meetSafety);
    for (final s in <MeetState>[
      state(eligibility: MeetEligibility.none, profile: null),
      state(eligibility: MeetEligibility.refused, profile: null),
      state(eligibility: MeetEligibility.unavailable, profile: null),
      state(accepted: 0),
      state(profile: null),
      state(),
    ]) {
      expect(cold(s), AppRoutes.meetSafety);
    }
    // Suspended, it is where Meet leads anyway, with the way back to errands.
    expect(cold(state(suspended: true)), '/meet/safety?suspended=1');
    expect(cold(MeetState.off), isNull);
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

  test('nor does it change once they have deleted their profile', () {
    final s = state(suspended: true, profile: null);
    expect(meetRedirect(AppRoutes.meet, s), '/meet/safety?suspended=1');
    expect(meetRedirect(AppRoutes.meetMe, s), '/meet/safety?suspended=1');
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
