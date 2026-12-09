import '../../app/router.dart';

/// A page Ask Suskii may open (`open_page:<key>`, concierge v3).
class ConciergePage {
  const ConciergePage(this.route, this.title, {this.tab = false});

  final String route;

  /// What the card says: "Open <title>".
  final String title;

  /// A tab of a shell: switched to with `go`, not pushed.
  final bool tab;
}

/// The same list as the concierge function's `PAGES` and the CHECK in
/// 20261208120800. A key not here shows no card, whatever the server sent;
/// every page still applies its own gate (mode, verification, Meet).
const Map<String, ConciergePage> conciergePages = <String, ConciergePage>{
  'customer_home': ConciergePage(AppRoutes.customerHome, 'Home', tab: true),
  'my_requests': ConciergePage(
    AppRoutes.customerRequests,
    'My requests',
    tab: true,
  ),
  'messages': ConciergePage(AppRoutes.customerMessages, 'Messages', tab: true),
  'customer_profile': ConciergePage(
    AppRoutes.customerProfile,
    'Profile',
    tab: true,
  ),
  'new_request': ConciergePage(AppRoutes.customerRequestsNew, 'New request'),
  'wallet': ConciergePage(AppRoutes.customerWallet, 'Wallet'),
  'referrals': ConciergePage(AppRoutes.customerReferrals, 'Referrals'),
  'promos': ConciergePage(AppRoutes.customerPromos, 'Promos'),
  'disputes': ConciergePage(AppRoutes.customerDisputes, 'Disputes'),
  'support': ConciergePage(AppRoutes.customerSupport, 'Help centre'),
  'settings': ConciergePage(AppRoutes.customerSettings, 'Settings'),
  'verify_identity': ConciergePage(
    AppRoutes.verifyCustomer,
    'Verify your identity',
  ),
  'provider_onboarding': ConciergePage(
    AppRoutes.providerOnboarding,
    'Become a provider',
  ),
  'payout_accounts': ConciergePage(AppRoutes.payoutAccounts, 'Payout accounts'),
  'provider_feed': ConciergePage(AppRoutes.providerFeed, 'Provider feed'),
  'provider_jobs': ConciergePage(AppRoutes.providerJobs, 'My jobs'),
  'provider_earnings': ConciergePage(AppRoutes.providerEarnings, 'Earnings'),
  'provider_offers': ConciergePage(AppRoutes.providerOffers, 'My offers'),
  'provider_tools': ConciergePage(AppRoutes.providerTools, 'Provider tools'),
  'meet': ConciergePage(AppRoutes.meet, 'Suskii Meet'),
  'meet_home': ConciergePage(AppRoutes.meetDiscover, 'Meet home', tab: true),
  'meet_chats': ConciergePage(AppRoutes.meetChats, 'Meet chats', tab: true),
  'meet_explore': ConciergePage(AppRoutes.meetExplore, 'Explore', tab: true),
  'meet_activity': ConciergePage(AppRoutes.meetLikes, 'Activity', tab: true),
  'meet_account': ConciergePage(AppRoutes.meetMe, 'Meet account', tab: true),
  'meet_settings': ConciergePage(AppRoutes.meetMeSettings, 'Meet settings'),
  'meet_edit_profile': ConciergePage(AppRoutes.meetMeEdit, 'Edit profile'),
  'meet_photos': ConciergePage(AppRoutes.meetMePhotos, 'Meet photos'),
  'meet_privacy': ConciergePage(AppRoutes.meetMePrivacy, 'Meet privacy'),
  'meet_notifications': ConciergePage(
    AppRoutes.meetMeNotifications,
    'Meet notifications',
  ),
  'meet_blocked': ConciergePage(AppRoutes.meetMeBlocked, 'Blocked people'),
  'meet_verify': ConciergePage(AppRoutes.meetMeVerify, 'Photo verification'),
  'meet_vip': ConciergePage(AppRoutes.meetMeVip, 'Meet plans'),
  'meet_basics': ConciergePage(AppRoutes.meetMeBasics, 'Basics and languages'),
  'meet_membership_prefs': ConciergePage(
    AppRoutes.meetMePrefs,
    'Membership preferences',
  ),
  'meet_filters': ConciergePage(AppRoutes.meetFilters, 'Meet filters'),
  'meet_safety': ConciergePage(AppRoutes.meetSafety, 'Meet safety centre'),
  'meet_requests': ConciergePage(AppRoutes.meetRequests, 'Direct requests'),
  'meet_status_new': ConciergePage(AppRoutes.meetStatusNew, 'New status'),
  'meet_events': ConciergePage(AppRoutes.meetEvents, 'Events'),
  'meet_events_map': ConciergePage(AppRoutes.meetEventsMap, 'Events map'),
  'meet_event_new': ConciergePage(AppRoutes.meetNew, 'Host a meet-up'),
};
