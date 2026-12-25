import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_design/suskii_design.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/device_location.dart';
import 'package:suskii_mobile/app/labels.dart';
import 'package:suskii_mobile/app/maps.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/app/secure_screen.dart';

import '../support/harness.dart';

/// The end-to-end journeys the store build has to get right, driven through
/// the real screens on the mock backend: a person's taps and typing, not
/// repository calls. `flows_test.dart` runs them headless in CI and
/// `integration_test/app_flows_test.dart` runs the same bodies on a device.
///
/// Each flow starts from a fresh app and a fresh mock database, so they are
/// independent and can run in any order.
typedef Flow = Future<void> Function(WidgetTester tester);

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// Every flow, by name.
final Map<String, Flow> appFlows = <String, Flow>{
  'email and password sign in lands on home': _signIn,
  'sign in says nothing about phones, and a wrong password names nobody':
      _passwordSignInRules,
  'create an account with a password and confirm the emailed code':
      _createAccount,
  'forgot password: a code, a new password, signed in': _resetPassword,
  'role choice: customer goes to the address step, then home': _chooseCustomer,
  'role choice: provider picks services, skips documents, is reminded':
      _chooseProviderSkipDocs,
  'address from GPS: allowed, confirmed, saved, and prefills a request':
      _addressAllowed,
  'address from GPS: refused, the app goes on and offers typing':
      _addressDenied,
  'an App Link opens the screen it names': _appLink,
  'first run opens on sign in, and so do links to the old intro pages':
      _firstRun,
  'identity verification: consent, liveness, ID lookup': _verifyIdentity,
  'provider KYC: photograph a document and upload it': _providerKycUpload,
  'mode switch to provider and back': _modeSwitch,
  'create and publish a request': _createRequest,
  'offers arrive ranked and one is accepted': _acceptOffer,
  "a counter above the provider's price asks before sending":
      _counterAboveAskConfirms,
  'pay into held funds': _payHeld,
  'a promo code takes the server-quoted discount off the payment':
      _payWithPromo,
  'track the provider on the way': _tracking,
  'chat and a masked call': _chatAndCall,
  'a call link waits for a tap on Call before ringing': _callLinkWaits,
  'provider journey: start, manual arrival, pickup PIN': _providerArrival,
  'pickup PIN: six digits start the work, a short entry is refused':
      _providerSixDigitPin,
  'goods money: the provider files the receipt with its photo':
      _providerFilesGoodsReceipt,
  'goods money: nothing bought is filed without a photo':
      _providerFilesNothingBought,
  'goods money: a job confirmed without a receipt takes a first one':
      _providerFilesAfterConfirmed,
  'goods money: no completion before the receipt': _providerCompleteNeedsGoods,
  'goods money: above the float the provider asks for a top-up':
      _providerRequestsTopUp,
  'goods money: the customer approves the receipt': _customerApprovesReceipt,
  'goods money: the customer pays a top-up on the payment page':
      _customerPaysTopUp,
  'goods money: the customer declines a top-up': _customerDeclinesTopUp,
  "provider accepts the customer's counter at the counter's amount":
      _providerAcceptsCounter,
  'provider counters the customer back, then waits on them':
      _providerCountersBack,
  'location is explained before it is asked, and declining still travels':
      _locationRationale,
  'rate a finished job': _rating,
  'open a dispute': _dispute,
  'wallet withdrawal': _withdraw,
  'add a payout account, checked then verified': _addPayoutAccount,
  'withdrawing without a payout account leads to adding one':
      _withdrawNeedsPayoutAccount,
  'referral code is shown and copied': _referrals,
  'SOS from an active job': _sos,
  'account deletion, then keep the account': _accountDeletion,
  'a provider registers a business': _registerBusiness,
  'a customer places a request for their business, with a PO and invoice':
      _createBusinessRequest,
  'a provider onboards as a business and is told it needs verifying':
      _providerOnboardsAsBusiness,
  'an invited provider accepts and joins the business': _acceptInvitation,
  'sign in with Google': _googleSignIn,
  'a provider picks their state from the dropdown': _providerState,
  'an online provider reports where they are until they go offline':
      _onlineHeartbeat,
  'Suskii Meet: join a meet-up, then host one': _suskiiMeet,
  'the provider dashboard hides the balance until asked, then pays out':
      _providerDashboard,
  'first run asks how the account will be used, once': _chooseRole,
  'first run: the Suskii Meet card opens Meet': _chooseMeet,
  'the service picker finds a service by search': _servicePickerSearch,
  'Ask Suskii shows what is left of the allowance': _conciergeUsage,
  'Ask Suskii: a card opens the form with what it gathered':
      _conciergeOpensForm,
  'Ask Suskii: Post request publishes once, then opens the request':
      _conciergePostsOnce,
  'Ask Suskii: an errand from the saved home address posts without the map':
      _conciergePostsFromHome,
  "Ask Suskii: without a home, the pin starts on the phone's position":
      _conciergePostsFromLastKnown,
  'Ask Suskii: cards open a request, support and settings': _conciergePages,
  'Use my location: fills the pickup, or says location is off or refused':
      _useMyLocation,
  'the home dropdown starts a request with the service chosen': _homeService,
  "Meet off: today's meet-ups page, and old meet-up links still open":
      _meetOffKeepsMeetups,
  'Meet: Discover, like to a match, say hi, a phone number is refused':
      _meetLikeToMatchToChat,
  'Meet: a refused super interest says so, keeps the card, asks for no plan':
      _meetRefusedSwipeKeepsCard,
  "Meet: a like or wink over the day's allowance asks a member for Gold":
      _meetOverLimitAsksForGold,
  'Meet: with Gold, a wink over the allowance says so instead of asking':
      _meetGoldOverLimitSaysSo,
  "Meet: Explore at the day's limit says when people come and offers Gold":
      _meetExploreDailyLimit,
  'Meet: Explore with nobody left today says when, not that nobody is here':
      _meetExploreLimitNobodyLeft,
  'Meet: with Gold, Explore has no daily limit': _meetExploreGoldNoLimit,
  'Meet: with no plans on sale, a limit is said and nothing is offered':
      _meetLimitsWithoutPlans,
  'Meet: swipe right likes, left passes, a mutual like is a match':
      _meetSwipeDeck,
  'Meet: report a profile, blocking it too': _meetReportAndBlock,
  'Meet: a profile or status link waits for a tap before it is opened':
      _meetLinkWaits,
  'Meet: Nearby by distance band, and meet-ups as Events': _meetNearbyBands,
  "Meet: a match's status opens in the viewer": _meetStatusView,
  'Meet: deleting the Meet profile returns to onboarding': _meetDeleteProfile,
  'Meet: the area disclosure records location consent, the step completes':
      _meetAreaRecordsLocationConsent,
  'Meet: refused location keeps asking, with Try again':
      _meetAreaLocationRefused,
  'Meet: in the area step, a refused country switch keeps its reason on '
          'screen':
      _meetAreaCountrySwitchRefused,
  'Meet: the spotlight holds each person 30 s; See all asks a member for Gold':
      _meetExploreSpotlight,
  'Meet: Send message opens the chat, their request, or says ours is waiting':
      _meetProfileSendMessage,
  'Meet: Explore starts again from the top at the end of the list':
      _meetExploreLoops,
};

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

Future<TestApp> _signedInApp(
  WidgetTester tester, {
  List<Override> overrides = const <Override>[],
}) async {
  final app = await TestApp.pump(tester, overrides: overrides);
  await signInThroughUi(tester);
  expect(find.byKey(const ValueKey<String>('home.newRequest')), findsOneWidget);
  return app;
}

/// The demo user is an approved provider, whose set-up opens with what they
/// saved (V14). This makes them somebody who has not been through it.
void _neverSetUp(TestApp app) =>
    app.database.kycProfiles.remove(app.behavior.currentUserId);

/// Opens the service picker on the current screen and chooses [id].
Future<void> _pickService(WidgetTester tester, String id) async {
  await _reveal(tester, find.byKey(const Key('service-picker-field')));
  await tester.tap(find.byKey(const Key('service-picker-field')));
  await settle(tester);
  await tester.tap(find.byKey(Key('service-option-$id')));
  await settle(tester);
}

/// Navigates the way [extra] says: `const InAppLaunch()` for the app's own
/// navigation (a button, a notification), nothing for a link from outside.
Future<void> _go(
  WidgetTester tester,
  TestApp app,
  String route, {
  Object? extra,
}) async {
  app.container.read(routerProvider).go(route, extra: extra);
  await settle(tester);
}

/// The topmost route's vertical list (a sheet's when one is open).
Finder get _mainList => find
    .byWidgetPredicate(
      (Widget w) => w is Scrollable && w.axisDirection == AxisDirection.down,
    )
    .last;

/// Scrolls the page's main list until [finder] is built and on screen.
Future<void> _reveal(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isEmpty) {
    await tester.scrollUntilVisible(finder, 200, scrollable: _mainList);
  }
  await tester.ensureVisible(finder.first);
  await settle(tester);
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await _reveal(tester, finder);
  await tester.tap(finder.first);
  await settle(tester);
}

Future<void> _tapText(WidgetTester tester, String text) =>
    _tap(tester, find.text(text));

/// Types into the field labelled [label]. The design system's fields carry
/// their label as a Text above the input, so the input is found through it.
Future<void> _enter(WidgetTester tester, String label, String value) async {
  await _reveal(tester, find.text(label));
  final labelled = find.descendant(
    of: find.ancestor(
      of: find.text(label),
      matching: find.byWidgetPredicate(
        (Widget w) => w is STextField || w is SMoneyField,
      ),
    ),
    matching: find.byType(TextField),
  );
  final field = labelled.evaluate().isNotEmpty
      ? labelled
      : find.widgetWithText(TextField, label);
  await tester.enterText(field.first, value);
  await settle(tester);
}

/// A toast or snackbar with [text] is showing.
void _expectToast(String text) =>
    expect(find.text(text), findsWidgets, reason: 'toast "$text"');

Future<void> _switchToProvider(WidgetTester tester, TestApp app) async {
  await _go(tester, app, AppRoutes.customerProfile);
  await _tapText(tester, l10n.modeSwitchToProvider);
  await settle(tester, timeout: const Duration(seconds: 5));
}

// ---------------------------------------------------------------------------
// Flows
// ---------------------------------------------------------------------------

Future<void> _signIn(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  await app.dispose(tester);
}

Future<void> _appLink(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  await _go(tester, app, '/app/customer/wallet');
  expect(
    app.container.read(routerProvider).state.uri.path,
    AppRoutes.customerWallet,
  );
  expect(find.text(l10n.walletTitle), findsOneWidget);
  await app.dispose(tester);
}

Future<void> _firstRun(WidgetTester tester) async {
  // Nothing stored on the phone, and nothing before the sign in page.
  final app = await TestApp.pump(tester);
  final router = app.container.read(routerProvider);
  expect(router.state.uri.path, AppRoutes.auth);
  expect(find.byKey(const ValueKey<String>('auth.email')), findsOneWidget);
  const oldIntroLinks = <String>['/welcome', '/onboarding', '/app/welcome'];
  for (final link in oldIntroLinks) {
    await _go(tester, app, link);
    expect(router.state.uri.path, AppRoutes.auth, reason: link);
    expect(find.byKey(const ValueKey<String>('auth.email')), findsOneWidget);
  }
  await signInThroughUi(tester);
  expect(find.byKey(const ValueKey<String>('home.newRequest')), findsOneWidget);
  for (final link in oldIntroLinks) {
    await _go(tester, app, link);
    expect(router.state.uri.path, AppRoutes.customerHome, reason: link);
  }
  await app.dispose(tester);
}

Future<void> _verifyIdentity(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  await _go(tester, app, AppRoutes.verifyCustomer);
  if (find.text(l10n.verifySuccessTitle).evaluate().isEmpty) {
    await _tapText(tester, l10n.verifyConsentCheckbox);
    await _tapText(tester, l10n.verifyConsentAction);
    await _tap(tester, find.widgetWithText(InkWell, l10n.verifyLivenessTitle));
    await settle(tester, timeout: const Duration(seconds: 5));
    await _enter(tester, l10n.verifyIdNumberLabel, '12345678901');
    await _tapText(tester, l10n.verifySubmit);
    await settle(tester, timeout: const Duration(seconds: 5));
  }
  expect(
    find.text(l10n.verifySuccessTitle).evaluate().isNotEmpty ||
        find.text(l10n.verifyInReviewTitle).evaluate().isNotEmpty,
    isTrue,
    reason: 'verification reaches review or success',
  );
  await app.dispose(tester);
}

/// A JPEG as a camera writes one, cut down to its structure: an EXIF block
/// naming the phone, one 1×1 frame and its scan. The block must not reach
/// the upload; the frame and the scan must.
const List<int> _pickedPhoto = <int>[
  0xFF, 0xD8, // SOI
  0xFF, 0xE1, 0x00, 0x2D, // APP1, 45 bytes after the marker
  0x45, 0x78, 0x69, 0x66, 0x00, 0x00, // Exif\0\0
  0x4D, 0x4D, 0x00, 0x2A, 0x00, 0x00, 0x00, 0x08, // big-endian, IFD0 at 8
  0x00, 0x01, // one entry: Make, ASCII, 11 bytes at offset 26
  0x01, 0x0F, 0x00, 0x02, 0x00, 0x00, 0x00, 0x0B, 0x00, 0x00, 0x00, 0x1A,
  0x00, 0x00, 0x00, 0x00, // no next IFD
  0x50, 0x68, 0x6F, 0x6E, 0x65, 0x4D, 0x61, 0x6B, 0x65, 0x72, 0x00,
  0xFF, 0xC0, 0x00, 0x0B, 0x08, 0x00, 0x01, 0x00, 0x01, 0x01, 0x01, 0x11, 0x00,
  0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00, // SOS
  0x00, // the scan
  0xFF, 0xD9, // EOI
];

/// Hands back [_pickedPhoto] instead of opening the camera or the library.
class _FakeImagePicker extends ImagePickerPlatform {
  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async => XFile.fromData(
    Uint8List.fromList(_pickedPhoto),
    name: 'document.jpg',
    mimeType: 'image/jpeg',
  );
}

Future<void> _providerKycUpload(WidgetTester tester) async {
  final previous = ImagePickerPlatform.instance;
  ImagePickerPlatform.instance = _FakeImagePicker();
  addTearDown(() => ImagePickerPlatform.instance = previous);

  final app = await _signedInApp(tester);
  await _go(tester, app, AppRoutes.providerKyc);
  await _tapText(tester, l10n.kycStepCredentials);
  await _tapText(tester, l10n.credentialsAddFile);
  // The platform asks camera or library first.
  await tester.tap(find.text(l10n.captureFromLibrary));
  await settle(tester);
  expect(find.text(l10n.kycCaptured), findsOneWidget);
  expect(app.database.uploadedObjects, hasLength(1));
  expect(app.database.uploadedObjects.keys.single, contains('.jpg'));
  expect(
    app.database.uploadedObjects.values.single,
    28,
    reason: 'SOI, the frame, the scan and EOI; the EXIF block stayed behind',
  );
  await app.dispose(tester);
}

Future<void> _modeSwitch(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  await _switchToProvider(tester, app);
  expect(
    app.container.read(routerProvider).state.uri.path,
    startsWith('/provider'),
  );
  await _go(tester, app, AppRoutes.providerProfile);
  await _tapText(tester, l10n.modeSwitchToCustomer);
  await settle(tester, timeout: const Duration(seconds: 5));
  expect(
    app.container.read(routerProvider).state.uri.path,
    startsWith('/customer'),
  );
  await app.dispose(tester);
}

Future<void> _createRequest(WidgetTester tester) async {
  final app = await _signedInApp(
    tester,
    overrides: <Override>[
      deviceLocationProvider.overrideWithValue(const _FixedLocation()),
    ],
  );
  await tester.tap(find.byKey(const ValueKey<String>('home.newRequest')));
  await settle(tester);
  expect(find.text(l10n.createTitle), findsOneWidget);
  expect(find.text(l10n.servicesAllAvailable), findsOneWidget);
  await _pickService(tester, 'errands_delivery');
  await _enter(
    tester,
    l10n.createDescriptionLabel,
    'Collect a parcel from the front desk and bring it home.',
  );
  await _enter(tester, l10n.createPickupLabel, 'Lekki Phase 1 gate');
  // No point, no publish: matching needs to know where the pickup is.
  await _tap(tester, find.byKey(const ValueKey<String>('map.useMyLocation')));
  expect(find.text(l10n.mapPickupSet), findsOneWidget);
  expect(find.byKey(const ValueKey<String>('create.nearby')), findsOneWidget);
  // The short form: one "When" choice, the rest folded away until wanted.
  await _tap(tester, find.byKey(const ValueKey<String>('create.when.urgent')));
  await _reveal(tester, find.byKey(const ValueKey<String>('create.more')));
  expect(find.text(l10n.createDestinationLabel), findsNothing);
  final before = app.database.requests.length;
  await _tapText(tester, l10n.createPublish);
  await settle(tester, timeout: const Duration(seconds: 5));
  expect(app.database.requests.length, before + 1);
  final created = app.database.requests.values.last;
  expect(created.status, JobStatus.published);
  expect(created.pickup.point, isNotNull);
  expect(created.urgency, Urgency.urgent);
  expect(
    app.container.read(routerProvider).state.uri.path,
    AppRoutes.customerRequestDetailPath(created.id),
  );
  await app.dispose(tester);
}

Future<void> _acceptOffer(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  await _go(tester, app, AppRoutes.customerRequestDetailPath('req-1'));
  // Closest first by default, every offer saying how far its provider is.
  await _reveal(tester, find.text(l10n.offersClosestHint));
  expect(
    find.byWidgetPredicate(
      (Widget w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('offers.distance.'),
    ),
    findsWidgets,
  );
  final accept = find.widgetWithText(InkWell, l10n.offersAccept);
  expect(accept, findsWidgets);
  await _tap(tester, accept);
  await settle(tester, timeout: const Duration(seconds: 5));
  expect(
    app.database.requests['req-1']!.status,
    isIn(<JobStatus>[JobStatus.agreed, JobStatus.paymentPending]),
  );
  await app.dispose(tester);
}

/// 2026-12-09 on staging: a stray digit sent NGN 160,006,164 against a
/// NGN 17,000 offer. Above the provider's price, the app asks first; Cancel
/// sends nothing and Send anyway sends the counter.
Future<void> _counterAboveAskConfirms(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  await _go(tester, app, AppRoutes.customerRequestDetailPath('req-1'));
  await _reveal(tester, find.text(l10n.offersClosestHint));
  final rows = app.database.offers['req-1']!.length;
  final counter = find.widgetWithText(InkWell, l10n.offersCounter);
  await _tap(tester, counter.first);
  await _enter(tester, l10n.offersCounterAmountLabel, '99999999');
  await _tapText(tester, l10n.offersCounterSend);
  expect(find.text(l10n.offersCounterAboveAskTitle), findsOneWidget);
  await _tapText(tester, l10n.actionCancel);
  expect(app.database.offers['req-1']!.length, rows);
  await _tap(tester, counter.first);
  await _enter(tester, l10n.offersCounterAmountLabel, '99999999');
  await _tapText(tester, l10n.offersCounterSend);
  await _tapText(tester, l10n.offersCounterSendAnyway);
  await settle(tester, timeout: const Duration(seconds: 5));
  expect(app.database.offers['req-1']!.length, rows + 1);
  await app.dispose(tester);
}

Future<void> _payHeld(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  await _go(tester, app, AppRoutes.customerRequestPayPath('req-6'));
  expect(find.text(l10n.payTitle), findsOneWidget);
  await _tap(tester, find.byType(RadioListTile<PaymentMethod>));
  final pay = find.byWidgetPredicate(
    (Widget w) => w is SButton && w.label.startsWith(l10n.payNow('')),
  );
  await _reveal(tester, pay);
  await tester.tap(pay.first);
  // Past the mock's confirmation delay, short of the two-second exit.
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(find.text(l10n.paySuccess), findsOneWidget);
  expect(app.database.requests['req-6']!.status, JobStatus.paidHeld);
  // The success state shows for a moment, then the screen returns to the
  // request — once, even though the payment stream keeps emitting HELD.
  await tester.pump(const Duration(seconds: 3));
  await settle(tester);
  expect(
    app.container.read(routerProvider).state.uri.path,
    AppRoutes.customerRequestDetailPath('req-6'),
  );
  await app.dispose(tester);
}

Future<void> _payWithPromo(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  await _go(tester, app, AppRoutes.customerRequestPayPath('req-6'));
  final request = app.database.requests['req-6']!;
  final agreed = request.agreedPrice!;
  await _enter(tester, l10n.payPromoTitle, 'welcome10');
  await _tapText(tester, l10n.payPromoApply);
  await settle(tester, timeout: const Duration(seconds: 5));
  // WELCOME10: 10% off, capped at 2,000.00.
  var off = agreed.minorUnits ~/ 10;
  if (off > 200000) off = 200000;
  final discount = Money(off, agreed.currencyCode);
  // The server's total: the price less the promo, plus the 5% service charge
  // on the price before the promo (ADR-0040), plus any goods money.
  final due = simulatePaymentQuote(
    agreed,
    discount: discount,
    itemFloat: request.itemFloat,
  ).total;
  expect(
    find.text(l10n.payPromoApplied('welcome10', discount.format())),
    findsOneWidget,
  );
  expect(find.text(l10n.payServiceCharge('5%')), findsOneWidget);
  final pay = find.byWidgetPredicate(
    (Widget w) => w is SButton && w.label == l10n.payNow(due.format()),
  );
  await _reveal(tester, pay);
  await tester.tap(pay.first);
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  final paymentId = app.database.paymentByJob['req-6']!;
  expect(app.database.payments[paymentId]!.amount, due);
  await tester.pump(const Duration(seconds: 3));
  await settle(tester);
  await app.dispose(tester);
}

Future<void> _tracking(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  await _go(tester, app, AppRoutes.customerRequestTrackPath('req-2'));
  expect(find.text(l10n.trackingTitle), findsOneWidget);
  expect(find.text(l10n.trackingEnRoute), findsWidgets);
  await app.dispose(tester);
}

Future<void> _chatAndCall(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  await _go(tester, app, AppRoutes.customerRequestChatPath('req-2'));
  const message = 'I am at the blue gate.';
  await tester.enterText(find.byType(TextField).last, message);
  await settle(tester);
  await tester.tap(find.byTooltip(l10n.chatSend));
  await settle(tester);
  expect(find.text(message), findsOneWidget);

  // As a call notification opens it: the app's own navigation.
  await _go(
    tester,
    app,
    AppRoutes.customerRequestCallPath('req-2'),
    extra: const InAppLaunch(),
  );
  await settle(tester, timeout: const Duration(seconds: 5));
  expect(find.text(l10n.callMaskedNote), findsOneWidget);
  expect(find.byKey(const ValueKey<String>('call.start')), findsNothing);
  await _tap(tester, find.byTooltip(l10n.callEnd));
  await settle(tester, timeout: const Duration(seconds: 5));
  // Opened directly (as a notification would), the call has nothing to pop
  // back to and returns to the request instead.
  expect(
    app.container.read(routerProvider).state.uri.path,
    AppRoutes.customerRequestDetailPath('req-2'),
  );
  await app.dispose(tester);
}

/// A link from outside the app (an App Link, another app's intent) opens the
/// call screen quiet: nothing rings and no microphone opens until the person
/// taps Call.
Future<void> _callLinkWaits(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  bool started() => app.database.idempotentResults.values.any(
    (r) => r.$1 == 'startCall:req-2',
  );
  await _go(tester, app, '/app${AppRoutes.customerRequestCallPath('req-2')}');
  expect(
    app.container.read(routerProvider).state.uri.path,
    AppRoutes.customerRequestCallPath('req-2'),
  );
  expect(find.byKey(const ValueKey<String>('call.start')), findsOneWidget);
  expect(find.text(l10n.callConnecting), findsNothing);
  expect(started(), isFalse);

  await _tap(tester, find.byKey(const ValueKey<String>('call.start')));
  await settle(tester, timeout: const Duration(seconds: 5));
  expect(started(), isTrue);
  expect(find.byKey(const ValueKey<String>('call.start')), findsNothing);
  await _tap(tester, find.byTooltip(l10n.callEnd));
  await settle(tester, timeout: const Duration(seconds: 5));
  expect(
    app.container.read(routerProvider).state.uri.path,
    AppRoutes.customerRequestDetailPath('req-2'),
  );
  await app.dispose(tester);
}

/// No one-shot fix (so arrival is manual), but a moving position while the
/// job is live, as a phone with a poor GPS lock at the gate would give.
class _FakeLocation implements DeviceLocation {
  const _FakeLocation({
    this.askable = false,
    this.lastKnownOnly = false,
    this.lastKnown,
  });

  /// The position a map may start from without asking (permission already
  /// granted). Null: not granted, or no position known.
  final GeoPoint? lastKnown;

  /// Whether the system prompt has yet to be shown.
  final bool askable;

  /// No fresh fix, but a cached one for a caller that accepts it.
  final bool lastKnownOnly;

  @override
  Future<bool> canAsk() async => askable;

  /// Follows what [current] would give: a fix means allowed and on.
  @override
  Future<LocationAccess> ensureAccess() async {
    final reading = await current(allowLastKnown: true);
    if (reading.point != null) return LocationAccess.granted;
    return reading.missingReason == 'location_off'
        ? LocationAccess.serviceOff
        : LocationAccess.denied;
  }

  @override
  Future<LocationReading> current({bool allowLastKnown = false}) async =>
      lastKnownOnly && allowLastKnown
      ? const LocationReading.fix(GeoPoint(latitude: 6.40, longitude: 3.40))
      : LocationReading.missing(
          lastKnownOnly ? 'location_unavailable' : 'location_denied',
        );

  @override
  Future<GeoPoint?> lastKnownIfGranted() async => lastKnown;

  /// Like [lastKnownIfGranted]: a position only where one was granted.
  @override
  Future<GeoPoint?> positionForAlert({
    Duration wait = const Duration(seconds: 4),
    Duration maxAge = const Duration(minutes: 5),
  }) async => lastKnown;

  @override
  Future<bool> openSettings() async => false;

  @override
  Future<bool> openLocationSettings() async => false;

  @override
  Stream<LiveFix> watch({int distanceFilter = 20}) => Stream<LiveFix>.value(
    const LiveFix(
      point: GeoPoint(latitude: 6.4285, longitude: 3.4225),
      accuracyMetres: 12,
    ),
  );
}

/// Live 2026-12-01: the provider offered 2,500 and the customer countered
/// 2,200. A counter is a new row written by the customer; My offers acted on
/// the provider's own answered row instead, so every answer failed with
/// ERR_OFFER_NOT_YOUR_TURN.
void _seedCustomerCounter(TestApp app) {
  final now = DateTime.now().toUtc();
  Offer row(String id, int minor, OfferStatus status, int round) => Offer(
    id: id,
    requestId: 'req-feed-1',
    providerId: 'user-ada',
    providerName: 'Adaeze Obi',
    providerRating: 4.8,
    providerTrustLevel: TrustLevel.trusted,
    amount: Money(minor, 'NGN'),
    status: status,
    authorSide: round.isOdd ? UserMode.provider : UserMode.customer,
    round: round,
    createdAt: now.subtract(Duration(minutes: 10 - round)),
    expiresAt: now.add(const Duration(minutes: 10)),
  );
  app.database.offers['req-feed-1'] = <Offer>[
    row('offer-f1', 250000, OfferStatus.countered, 1),
    row('offer-f1-r2', 220000, OfferStatus.pending, 2),
  ];
}

Future<void> _providerAcceptsCounter(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  _seedCustomerCounter(app);
  await _switchToProvider(tester, app);
  await _go(tester, app, AppRoutes.providerOffers);
  // One card for the thread, naming the customer's amount.
  expect(
    find.text(
      l10n.offerCustomerCounteredWith(const Money(220000, 'NGN').format()),
    ),
    findsOneWidget,
  );
  expect(
    find.byKey(const ValueKey<String>('provider.offer.offer-f1')),
    findsNothing,
  );
  await _tapText(tester, l10n.offerAcceptCounter);
  final request = app.database.requests['req-feed-1']!;
  expect(request.status, JobStatus.agreed);
  expect(request.agreedPrice, const Money(220000, 'NGN'));
  expect(request.providerId, 'user-ada');
  await app.dispose(tester);
}

Future<void> _providerCountersBack(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  _seedCustomerCounter(app);
  await _switchToProvider(tester, app);
  await _go(tester, app, AppRoutes.providerOffers);
  await _tapText(tester, l10n.offersCounter);
  await _enter(tester, l10n.offersCounterAmountLabel, '2400');
  await _tapText(tester, l10n.offersCounterSend);
  final thread = app.database.offers['req-feed-1']!;
  final back = thread.last;
  expect(back.round, 3);
  expect(back.authorSide, UserMode.provider);
  expect(back.status, OfferStatus.pending);
  expect(back.amount, const Money(240000, 'NGN'));
  expect(
    thread.firstWhere((Offer o) => o.id == 'offer-f1-r2').status,
    OfferStatus.countered,
  );
  // Now the provider waits, and may only withdraw.
  expect(find.text(l10n.offerWaitingForCustomer), findsOneWidget);
  expect(find.text(l10n.offerWithdraw), findsOneWidget);
  expect(find.text(l10n.offerAcceptCounter), findsNothing);
  // The customer's board shows that row as theirs to answer.
  expect(back.awaitsAnswerFrom(UserMode.customer), isTrue);
  await app.dispose(tester);
}

Future<void> _providerArrival(WidgetTester tester) async {
  final app = await _signedInApp(
    tester,
    overrides: <Override>[
      // Only a cached position: the geofence must not be offered it.
      deviceLocationProvider.overrideWithValue(
        const _FakeLocation(lastKnownOnly: true),
      ),
    ],
  );
  // Payment assigns a solo provider on the server (transition 11), so the
  // journey starts from ASSIGNED; the fixture waits in PAID_HELD.
  app.database.requests['req-p1'] = app.database.requests['req-p1']!.copyWith(
    status: JobStatus.assigned,
  );
  await _switchToProvider(tester, app);
  await _go(tester, app, AppRoutes.providerJobExecutionPath('req-p1'));
  await _tapText(tester, l10n.jobActionStartJourney);
  expect(app.database.requests['req-p1']!.status, JobStatus.enRoute);
  // On the way, the position goes to the customer's map (ADR-0009).
  expect(app.database.liveFixes['req-p1'], isNotEmpty);

  await _tapText(tester, l10n.jobActionArrived);
  // No position: the provider is asked before a manual arrival is recorded.
  expect(find.text(l10n.jobArrivalManualTitle), findsOneWidget);
  await tester.tap(find.text(l10n.jobArrivalManualConfirm));
  await settle(tester);
  expect(app.database.requests['req-p1']!.status, JobStatus.arrived);
  await _reveal(tester, find.text(l10n.jobActionVerifyPickupPin));
  await app.dispose(tester);
}

Future<void> _providerSixDigitPin(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  app.database.requests['req-p1'] = app.database.requests['req-p1']!.copyWith(
    status: JobStatus.arrived,
  );
  await _switchToProvider(tester, app);
  await _go(tester, app, AppRoutes.providerJobExecutionPath('req-p1'));
  await _tapText(tester, l10n.jobActionVerifyPickupPin);
  // The PIN is kept out of screenshots while the sheet is open.
  expect(find.byType(SecureScreen), findsOneWidget);
  final field = find.byKey(const Key('pin-entry-field'));
  await tester.enterText(field, '4281');
  await settle(tester);
  await tester.tap(find.byKey(const Key('pin-entry-confirm')));
  await settle(tester);
  expect(find.text(l10n.pinEntryInvalid), findsOneWidget);
  expect(app.database.requests['req-p1']!.status, JobStatus.arrived);
  // Never more than six digits, and never anything but digits.
  await tester.enterText(field, '42a81359');
  await settle(tester);
  expect(tester.widget<TextField>(field).controller!.text, '428135');
  expect(find.text(l10n.pinEntryInvalid), findsNothing);
  await tester.tap(find.byKey(const Key('pin-entry-confirm')));
  await settle(tester, timeout: const Duration(seconds: 5));
  expect(find.byType(SecureScreen), findsNothing);
  expect(app.database.requests['req-p1']!.status, JobStatus.inProgress);
  // The PIN names the attempt on the handset only: the key the server keeps
  // for it is random and says nothing about the PIN.
  final pinKeys = <String>[
    for (final entry in app.database.idempotentResults.entries)
      if (entry.value.$1.startsWith('verifyHandoverPin:')) entry.key,
  ];
  expect(pinKeys, hasLength(1));
  expect(pinKeys.single, isNot(contains('428135')));
  expect(
    pinKeys.single.split(':').last,
    matches(
      RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
      ),
    ),
  );
  await app.dispose(tester);
}

/// The provider's goods sheet on req-p1 (a 9,000.00 NGN float), in
/// [status] (in progress by default), with the image picker answering from
/// the library.
Future<TestApp> _atGoodsSheet(
  WidgetTester tester, {
  JobStatus status = JobStatus.inProgress,
}) async {
  final previous = ImagePickerPlatform.instance;
  ImagePickerPlatform.instance = _FakeImagePicker();
  addTearDown(() => ImagePickerPlatform.instance = previous);
  final app = await _signedInApp(tester);
  app.database.requests['req-p1'] = app.database.requests['req-p1']!.copyWith(
    status: status,
  );
  await _switchToProvider(tester, app);
  await _go(tester, app, AppRoutes.providerJobExecutionPath('req-p1'));
  await _tap(tester, find.byKey(const Key('goods-file-receipt')));
  expect(find.text(l10n.goodsSheetTitle), findsOneWidget);
  return app;
}

Future<void> _enterSpent(WidgetTester tester, String value) async {
  await tester.enterText(
    find.descendant(
      of: find.byKey(const Key('goods-spent-field')),
      matching: find.byType(TextField),
    ),
    value,
  );
  await settle(tester);
}

Future<void> _addReceiptPhoto(WidgetTester tester) async {
  await _tap(tester, find.byKey(const Key('goods-add-photo')));
  await tester.tap(find.text(l10n.captureFromLibrary));
  await settle(tester);
  expect(find.byKey(const Key('goods-photo-preview')), findsOneWidget);
}

Future<void> _providerFilesGoodsReceipt(WidgetTester tester) async {
  final app = await _atGoodsSheet(tester);
  await _enterSpent(tester, '5000');
  // Something was bought, so the receipt photo is asked for first.
  await _tap(tester, find.byKey(const Key('goods-submit')));
  expect(find.text(l10n.goodsPhotoRequired), findsOneWidget);
  await _addReceiptPhoto(tester);
  await _tap(tester, find.byKey(const Key('goods-submit')));
  await settle(tester, timeout: const Duration(seconds: 5));
  final goods = app.database.itemFloats['req-p1']!;
  expect(goods.spent, const Money(500000, 'NGN'));
  expect(goods.receiptPath, startsWith('req-p1/'));
  expect(app.database.uploadedObjects.keys, contains(goods.receiptPath));
  expect(find.text(l10n.goodsSheetTitle), findsNothing);
  await _reveal(tester, find.text(l10n.goodsAwaitingCustomerApproval));
  await app.dispose(tester);
}

Future<void> _providerFilesNothingBought(WidgetTester tester) async {
  final app = await _atGoodsSheet(tester);
  await _enterSpent(tester, '0');
  await _tap(tester, find.byKey(const Key('goods-submit')));
  await settle(tester, timeout: const Duration(seconds: 5));
  expect(find.text(l10n.goodsPhotoRequired), findsNothing);
  final goods = app.database.itemFloats['req-p1']!;
  expect(goods.spent, const Money(0, 'NGN'));
  expect(goods.receiptPath, isNull);
  expect(find.text(l10n.goodsSheetTitle), findsNothing);
  await app.dispose(tester);
}

/// A job the customer confirmed before its receipt was filed: the provider
/// would otherwise never be reimbursed, so the server takes a first one.
Future<void> _providerFilesAfterConfirmed(WidgetTester tester) async {
  final app = await _atGoodsSheet(tester, status: JobStatus.confirmed);
  // Behind the sheet, the card says why it is asking now.
  expect(
    find.text(l10n.goodsProviderIntroConfirmed, skipOffstage: false),
    findsOneWidget,
  );
  await _enterSpent(tester, '5000');
  await _addReceiptPhoto(tester);
  await _tap(tester, find.byKey(const Key('goods-submit')));
  await settle(tester, timeout: const Duration(seconds: 5));
  final goods = app.database.itemFloats['req-p1']!;
  expect(goods.spent, const Money(500000, 'NGN'));
  expect(goods.receiptPath, startsWith('req-p1/'));
  // Never a second one once the customer has confirmed.
  expect(find.byKey(const Key('goods-file-receipt')), findsNothing);
  expect(find.text(l10n.goodsProviderIntroConfirmed), findsNothing);
  await app.dispose(tester);
}

Future<void> _providerCompleteNeedsGoods(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  app.database.requests['req-p1'] = app.database.requests['req-p1']!.copyWith(
    status: JobStatus.inProgress,
  );
  await _switchToProvider(tester, app);
  await _go(tester, app, AppRoutes.providerJobExecutionPath('req-p1'));
  await _reveal(tester, find.text(l10n.jobActionMarkComplete));
  await _tapText(tester, l10n.jobActionMarkComplete);
  await settle(tester);
  expect(app.database.requests['req-p1']!.status, JobStatus.inProgress);
  expect(find.text(l10n.goodsReceiptRequiredNote), findsWidgets);
  await app.dispose(tester);
}

Future<void> _providerRequestsTopUp(WidgetTester tester) async {
  final app = await _atGoodsSheet(tester);
  await _enterSpent(tester, '12000');
  expect(
    find.text(l10n.goodsOverFloatNote(const Money(900000, 'NGN').format())),
    findsOneWidget,
  );
  expect(find.text(l10n.goodsSubmitTopUp), findsOneWidget);
  await _addReceiptPhoto(tester);
  await _tap(tester, find.byKey(const Key('goods-submit')));
  await settle(tester, timeout: const Duration(seconds: 5));
  final topUp = app.database.itemFloats['req-p1']!.topUp!;
  expect(topUp.status, FloatTopUpStatus.requested);
  expect(topUp.amount, const Money(300000, 'NGN'));
  // No receipt to file or change while the customer decides.
  expect(find.byKey(const Key('goods-file-receipt')), findsNothing);
  await app.dispose(tester);
}

/// req-1 is ada's own shopping request (a 15,000.00 NGN float), moved into
/// progress with [goods] as the provider left it.
Future<TestApp> _customerGoods(
  WidgetTester tester,
  ItemFloat Function(Money float) goods,
) async {
  final app = await _signedInApp(tester);
  final request = app.database.requests['req-1']!;
  app.database.requests['req-1'] = request.copyWith(
    status: JobStatus.inProgress,
    agreedPrice: const Money(300000, 'NGN'),
  );
  app.database.itemFloats['req-1'] = goods(request.itemFloat!);
  await _go(tester, app, AppRoutes.customerRequestDetailPath('req-1'));
  await _reveal(tester, find.byKey(const Key('goods-money-section')));
  return app;
}

FloatTopUp _requestedTopUp(Money float) => FloatTopUp(
  id: 'topup-1',
  jobId: 'req-1',
  float: float,
  spent: float + const Money(400000, 'NGN'),
  amount: const Money(400000, 'NGN'),
  status: FloatTopUpStatus.requested,
  respondBy: DateTime.now().toUtc().add(const Duration(hours: 20)),
  createdAt: DateTime.now().toUtc(),
  receiptPath: 'req-1/big.jpg',
);

Future<void> _customerApprovesReceipt(WidgetTester tester) async {
  final app = await _customerGoods(
    tester,
    (Money float) => ItemFloat(
      jobId: 'req-1',
      float: float,
      spent: const Money(1200000, 'NGN'),
      receiptPath: 'req-1/r.jpg',
    ),
  );
  expect(find.byKey(const Key('goods-receipt-photo')), findsOneWidget);
  expect(find.text(l10n.goodsAutoApproveAfterCompletion(24)), findsOneWidget);
  await _tap(tester, find.byKey(const Key('goods-approve')));
  expect(find.text(l10n.goodsApproveConfirmTitle), findsOneWidget);
  await tester.tap(find.text(l10n.goodsApprove).last);
  await settle(tester, timeout: const Duration(seconds: 5));
  final goods = app.database.itemFloats['req-1']!;
  expect(goods.isReleased, isTrue);
  expect(goods.reimbursed, const Money(1200000, 'NGN'));
  await _reveal(
    tester,
    find.text(l10n.goodsReleasedCustomer(goods.reimbursed!.format())),
  );
  await app.dispose(tester);
}

Future<void> _customerPaysTopUp(WidgetTester tester) async {
  final app = await _customerGoods(
    tester,
    (Money float) =>
        ItemFloat(jobId: 'req-1', float: float, topUp: _requestedTopUp(float)),
  );
  // The simulated gateway confirms after 200 ms and the page leaves 2 s
  // later, so this pumps in short steps instead of settling past both.
  app.behavior.paymentConfirmDelay = const Duration(seconds: 1);
  final accept = find.byKey(const Key('goods-top-up-accept'));
  await _reveal(tester, accept);
  await tester.tap(accept);
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(
    app.container.read(routerProvider).state.uri.path,
    AppRoutes.customerRequestPayPath('req-1'),
  );
  // The top-up's own page: no job payment to start over it, out of
  // screenshots like any payment.
  expect(
    find.descendant(
      of: find.byType(AppBar),
      matching: find.text(l10n.payTopUpTitle),
    ),
    findsOneWidget,
  );
  expect(find.text(l10n.payTopUpBody), findsOneWidget);
  expect(find.byType(RadioListTile<PaymentMethod>), findsNothing);
  expect(find.byType(SecureScreen), findsWidgets);
  final paymentId = app.database.paymentByJob['req-1']!;
  expect(app.database.payments[paymentId]!.kind, PaymentKind.floatTopUp);
  // The simulated gateway confirms it.
  for (
    var i = 0;
    i < 12 && find.text(l10n.payTopUpSuccess).evaluate().isEmpty;
    i++
  ) {
    await tester.pump(const Duration(milliseconds: 250));
  }
  expect(find.text(l10n.payTopUpSuccess), findsOneWidget);
  expect(
    app.database.itemFloats['req-1']!.topUp!.status,
    FloatTopUpStatus.paid,
  );
  await tester.pump(const Duration(seconds: 3));
  await settle(tester);
  expect(
    app.container.read(routerProvider).state.uri.path,
    AppRoutes.customerRequestDetailPath('req-1'),
  );
  await app.dispose(tester);
}

Future<void> _customerDeclinesTopUp(WidgetTester tester) async {
  final app = await _customerGoods(
    tester,
    (Money float) =>
        ItemFloat(jobId: 'req-1', float: float, topUp: _requestedTopUp(float)),
  );
  await _tap(tester, find.byKey(const Key('goods-top-up-decline')));
  expect(find.text(l10n.goodsTopUpDeclineConfirmTitle), findsOneWidget);
  await tester.tap(find.text(l10n.goodsTopUpDecline).last);
  await settle(tester, timeout: const Duration(seconds: 5));
  final goods = app.database.itemFloats['req-1']!;
  expect(goods.topUp!.status, FloatTopUpStatus.declined);
  expect(goods.spent, goods.float);
  expect(app.database.paymentByJob['req-1'], isNull);
  await app.dispose(tester);
}

Future<void> _locationRationale(WidgetTester tester) async {
  final app = await _signedInApp(
    tester,
    overrides: <Override>[
      deviceLocationProvider.overrideWithValue(
        const _FakeLocation(askable: true),
      ),
    ],
  );
  app.database.requests['req-p1'] = app.database.requests['req-p1']!.copyWith(
    status: JobStatus.assigned,
  );
  await _switchToProvider(tester, app);
  await _go(tester, app, AppRoutes.providerJobExecutionPath('req-p1'));
  await _tapText(tester, l10n.jobActionStartJourney);
  expect(find.text(l10n.locationRationaleTitle), findsOneWidget);
  await tester.tap(find.text(l10n.actionNotNow));
  await settle(tester);
  expect(app.database.requests['req-p1']!.status, JobStatus.enRoute);
  await app.dispose(tester);
}

Future<void> _rating(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  await _switchToProvider(tester, app);
  await _go(tester, app, AppRoutes.providerJobExecutionPath('req-p4'));
  await _tapText(tester, l10n.ratingTitle);
  await tester.tap(find.byIcon(Icons.star_outline_rounded).last);
  await settle(tester);
  await _tapText(tester, l10n.ratingSubmit);
  await settle(tester, timeout: const Duration(seconds: 5));
  expect(find.text(l10n.ratingDoneLabel(5)), findsOneWidget);
  await app.dispose(tester);
}

Future<void> _dispute(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  await _go(tester, app, AppRoutes.customerRequestDetailPath('req-2'));
  await _tapText(tester, l10n.disputeOpenCta);
  await tester.tap(find.byType(RadioListTile<String>).first);
  await settle(tester);
  await _enter(
    tester,
    l10n.disputeDetailsHint,
    'The rider took the order to the wrong gate and left.',
  );
  await _tapText(tester, l10n.disputeSubmitCta);
  await settle(tester, timeout: const Duration(seconds: 5));
  expect(
    app.database.disputes.values.where((Dispute d) => d.jobId == 'req-2'),
    hasLength(1),
  );
  expect(find.text(l10n.disputeOpenCta), findsNothing);
  await app.dispose(tester);
}

Future<void> _withdraw(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  await _go(tester, app, AppRoutes.customerWallet);
  await _tapText(tester, l10n.walletWithdraw);
  await _enter(tester, '${l10n.walletWithdrawAmount} (NGN)', '1000');
  await _tapText(tester, l10n.walletWithdrawCta);
  await settle(tester, timeout: const Duration(seconds: 5));
  // Below the approval threshold a withdrawal leaves at once (20261208120400).
  _expectToast(l10n.walletWithdrawSent);
  await app.dispose(tester);
}

Future<void> _addPayoutAccount(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  await _go(tester, app, AppRoutes.payoutAccounts);
  await _tap(tester, find.byKey(const Key('payout-add')));
  await _tap(tester, find.byKey(const Key('payout-institution')));
  await _tap(tester, find.text('GTBank').last);
  await _enter(tester, l10n.payoutAccountNumberLabel, '123 456 7890');
  await _enter(tester, l10n.payoutHolderNameLabel, 'Adaeze Obi');
  await _tap(tester, find.byKey(const Key('payout-save')));
  _expectToast(l10n.payoutAdded);
  // Saved as the default; the list refreshes itself until the simulated
  // name enquiry has answered.
  final mine = app.database.payoutAccounts[app.behavior.currentUserId]!;
  expect(mine.where((a) => a.isDefault).single.accountMasked, endsWith('7890'));
  await tester.pump(const Duration(seconds: 11));
  await settle(tester);
  expect(find.text(l10n.payoutStatusChecking), findsNothing);
  expect(find.text(l10n.payoutStatusVerified), findsNWidgets(2));
  await app.dispose(tester);
}

Future<void> _withdrawNeedsPayoutAccount(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  app.database.payoutAccounts[app.behavior.currentUserId]!.clear();
  await _go(tester, app, AppRoutes.customerWallet);
  await _tapText(tester, l10n.walletWithdraw);
  expect(find.text(l10n.walletNoPayoutAccount), findsOneWidget);
  await _tap(tester, find.byKey(const Key('withdraw-payout-accounts')));
  expect(
    app.container.read(routerProvider).state.matchedLocation,
    AppRoutes.payoutAccounts,
  );
  expect(find.text(l10n.payoutAccountsEmpty), findsOneWidget);
  await app.dispose(tester);
}

Future<void> _referrals(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  await _go(tester, app, AppRoutes.customerReferrals);
  expect(find.text(l10n.referralYourCode), findsOneWidget);
  await _tap(tester, find.byTooltip(l10n.referralCopyCode));
  _expectToast(l10n.referralCopied);
  await app.dispose(tester);
}

Future<void> _sos(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  await _go(tester, app, AppRoutes.customerRequestDetailPath('req-2'));
  await tester.tap(find.byTooltip(l10n.sosButton));
  await settle(tester);
  expect(find.text(l10n.sosTitle), findsOneWidget);
  await _tapText(tester, l10n.sosSend);
  await settle(tester, timeout: const Duration(seconds: 5));
  expect(find.text(l10n.sosActiveTitle), findsOneWidget);
  await app.dispose(tester);
}

Future<void> _accountDeletion(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  await _go(tester, app, AppRoutes.customerSettings);
  await _tapText(tester, l10n.settingsDeleteAccount);
  expect(find.text(l10n.settingsDeleteConfirmTitle), findsOneWidget);
  // The dialog's confirm button carries the same label as the tile.
  await tester.tap(
    find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text(l10n.settingsDeleteAccount),
    ),
  );
  await settle(tester, timeout: const Duration(seconds: 5));
  // The server revokes every session with the request, so the app signs
  // out; signing back in before the date offers to keep the account.
  expect(app.container.read(routerProvider).state.uri.path, AppRoutes.auth);
  await signInThroughUi(tester);
  expect(
    app.container.read(routerProvider).state.uri.path,
    AppRoutes.deletionPending,
  );
  await _tapText(tester, l10n.deletionPendingKeep);
  await settle(tester, timeout: const Duration(seconds: 5));
  expect(
    app.container.read(routerProvider).state.uri.path,
    startsWith('/customer'),
  );
  await app.dispose(tester);
}

/// Picks [label] from the dropdown menu keyed [key], typing [filter] first
/// when the menu filters.
Future<void> _pickFromMenu(
  WidgetTester tester,
  String key,
  String label, {
  String? filter,
}) async {
  final field = find.byKey(ValueKey<String>(key));
  await _reveal(tester, field);
  await tester.tap(field);
  await settle(tester);
  if (filter != null) {
    await tester.enterText(
      find.descendant(of: field, matching: find.byType(TextField)),
      filter,
    );
    await settle(tester);
  }
  await tester.tap(
    find.widgetWithText(MenuItemButton, label).hitTestable().last,
  );
  await settle(tester);
}

/// Fills the shared company-details form.
Future<void> _fillBusinessForm(WidgetTester tester, String name) async {
  await _enter(tester, l10n.businessLegalName, name);
  await _enter(tester, l10n.businessRegistrationNumber, 'RC 778899');
  await _pickFromMenu(tester, 'business.type', l10n.businessTypeLimitedCompany);
  await _enter(tester, l10n.businessAddress, '3 Admiralty Way');
  await _enter(tester, l10n.businessCity, 'Lekki');
  await _pickFromMenu(tester, 'business.state', 'Lagos', filter: 'Lag');
  await _enter(tester, l10n.businessEmail, 'hello@ada.example');
  await _enter(tester, l10n.businessPhone, '+2348012345678');
}

Future<void> _registerBusiness(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  await _switchToProvider(tester, app);
  await _go(tester, app, AppRoutes.providerOrg);
  expect(find.text(l10n.orgNoneTitle), findsOneWidget);
  await _tapText(tester, l10n.orgRegister);
  await _fillBusinessForm(tester, 'Ada Errands Ltd');
  await _tap(tester, find.byKey(const ValueKey<String>('business.submit')));
  await settle(tester, timeout: const Duration(seconds: 5));
  _expectToast(l10n.orgRegistered);
  expect(find.text('Ada Errands Ltd'), findsOneWidget);
  expect(find.text(l10n.orgMembers), findsOneWidget);
  // Registered to provide, waiting on Suskii, and the number never shown.
  final orgId = app.database.organizations.values.last.id;
  expect(app.database.businessPurposes[orgId], <BusinessPurpose>{
    BusinessPurpose.provider,
  });
  expect(app.database.businessProfiles[orgId]!.stateRegion, 'Lagos');
  expect(find.text(l10n.businessVerificationNote), findsOneWidget);
  expect(find.textContaining('778899'), findsNothing);
  await app.dispose(tester);
}

Future<void> _createBusinessRequest(WidgetTester tester) async {
  final app = await _signedInApp(
    tester,
    overrides: <Override>[
      deviceLocationProvider.overrideWithValue(const _FixedLocation()),
    ],
  );
  final me = app.behavior.currentUserId;
  final db = app.database;
  db.organizations['org-ada'] = Organization(
    id: 'org-ada',
    name: 'Ada Foods Ltd',
    ownerId: me,
    verificationStatus: VerificationStatus.verified,
    payoutAccountSet: false,
    memberCount: 1,
    activeVehicleCount: 0,
  );
  db.orgMembers['org-ada'] = <OrgMember>[
    OrgMember(
      userId: me,
      displayName: 'Ada',
      role: BusinessRole.owner,
      verificationStatus: VerificationStatus.verified,
      jobsCompleted: 0,
    ),
  ];
  db.businessPurposes['org-ada'] = <BusinessPurpose>{BusinessPurpose.customer};

  await tester.tap(find.byKey(const ValueKey<String>('home.newRequest')));
  await settle(tester);
  // Individual is the default and asks nothing about a business.
  expect(find.text(l10n.createBusinessReference), findsNothing);
  await _tapText(tester, l10n.createAccountBusiness);
  // The only business is chosen already.
  expect(find.text(l10n.createBusinessRequired), findsNothing);
  await _tap(
    tester,
    find.byKey(const ValueKey<String>('create.business.more')),
  );
  await _enter(tester, l10n.createBusinessPo, 'PO-2041');

  await _pickService(tester, 'errands_delivery');
  await _enter(
    tester,
    l10n.createDescriptionLabel,
    'Collect the printed menus from the shop and bring them to the office.',
  );
  await _enter(tester, l10n.createPickupLabel, 'Lekki Phase 1 gate');
  await _tap(tester, find.byKey(const ValueKey<String>('map.useMyLocation')));
  await _tapText(tester, l10n.createPublish);
  await settle(tester, timeout: const Duration(seconds: 5));

  final created = db.requests.values.last;
  expect(created.status, JobStatus.published);
  final details = db.requestBusinessDetails[created.id]!;
  expect(details.organizationId, 'org-ada');
  expect(details.poReference, 'PO-2041');
  // Nothing makes invoices, so the form does not offer one.
  expect(details.invoiceRequired, isFalse);
  await app.dispose(tester);
}

Future<void> _providerOnboardsAsBusiness(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  _neverSetUp(app);
  await _go(tester, app, AppRoutes.providerOnboarding);
  // Services and state first: the company form below pushes them off screen.
  await _tap(tester, find.byKey(const Key('service-picker-field')));
  await _tap(tester, find.byKey(const Key('service-option-errands_delivery')));
  await _tap(tester, find.byKey(const Key('service-picker-done')));
  await _pickFromMenu(tester, 'onboarding.state', 'Kano', filter: 'Kan');
  await tester.drag(_mainList, const Offset(0, 2000));
  await settle(tester);
  await _tapText(tester, l10n.providerKindBusiness);
  await _fillBusinessForm(tester, 'Ada Errands Ltd');
  await _reveal(tester, find.text(l10n.businessVerificationNote));
  expect(find.text(l10n.businessVerificationNote), findsOneWidget);
  await _tapText(tester, l10n.actionContinue);
  await settle(tester, timeout: const Duration(seconds: 5));
  final org = app.database.organizations.values.last;
  expect(org.name, 'Ada Errands Ltd');
  expect(org.verificationStatus, VerificationStatus.pending);
  expect(app.database.businessPurposes[org.id], <BusinessPurpose>{
    BusinessPurpose.provider,
  });
  final me = app.behavior.currentUserId;
  expect(app.database.kycProfiles[me]!.serviceAreaIds, <String>['kano']);
  await app.dispose(tester);
}

Future<void> _acceptInvitation(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  final db = app.container.read(mockDatabaseProvider);
  final me = app.container.read(mockBehaviorProvider).currentUserId;
  db.orgInvitations[me] = <OrgInvitation>[
    OrgInvitation(
      organizationId: 'org-swift',
      organizationName: 'SwiftErrands Ltd',
      role: BusinessRole.worker,
      invitedAt: DateTime.utc(2026, 10, 2),
    ),
  ];
  await _switchToProvider(tester, app);
  await _go(tester, app, AppRoutes.providerOrg);
  expect(
    find.text(
      l10n.orgInvitationBody(
        'SwiftErrands Ltd',
        businessRoleLabel(l10n, BusinessRole.worker),
      ),
    ),
    findsOneWidget,
  );
  await _tapText(tester, l10n.orgInvitationAccept);
  await settle(tester, timeout: const Duration(seconds: 5));
  _expectToast(l10n.orgInvitationAccepted('SwiftErrands Ltd'));
  expect(find.text('SwiftErrands Ltd'), findsWidgets);
  expect(find.text(l10n.orgNoneTitle), findsNothing);
  await app.dispose(tester);
}

Future<void> _googleSignIn(WidgetTester tester) async {
  final app = await TestApp.pump(tester);
  await _tap(tester, find.byKey(const ValueKey<String>('auth.google')));
  await settle(tester, timeout: const Duration(seconds: 5));
  expect(find.byKey(const ValueKey<String>('home.newRequest')), findsOneWidget);
  // Verification is for providers: a customer's home asks for nothing.
  expect(find.text(l10n.verifyRequiredBanner), findsNothing);
  await app.dispose(tester);
}

class _FixedLocation extends _FakeLocation {
  const _FixedLocation();

  @override
  Future<LocationReading> current({bool allowLastKnown = false}) async =>
      const LocationReading.fix(GeoPoint(latitude: 6.4550, longitude: 3.3940));
}

/// A fix inside the mock's box for Rwanda, while the account is Nigerian.
class _InRwanda extends _FakeLocation {
  const _InRwanda();

  @override
  Future<LocationReading> current({bool allowLastKnown = false}) async =>
      const LocationReading.fix(GeoPoint(latitude: -2, longitude: 30));
}

Future<void> _suskiiMeet(WidgetTester tester) async {
  final app = await _signedInApp(
    tester,
    overrides: <Override>[
      deviceLocationProvider.overrideWithValue(const _FixedLocation()),
    ],
  );
  await _tap(tester, find.byKey(const ValueKey<String>('home.suskiiMeet')));
  expect(find.text(l10n.meetSafetyTitle), findsOneWidget);
  await _tap(tester, find.byKey(const ValueKey<String>('meet.card.meet-1')));
  expect(find.text('Saturday book club'), findsOneWidget);
  await _tap(tester, find.byKey(const ValueKey<String>('meet.join')));
  expect(find.byKey(const ValueKey<String>('meet.leave')), findsOneWidget);
  expect(find.text(l10n.meetAttendees), findsOneWidget);

  await _go(tester, app, AppRoutes.meetNew);
  await _enter(tester, l10n.meetFormTitle, 'Sunday picnic');
  await _enter(tester, l10n.meetFormVenue, 'Muri Okunola Park');
  // The pin on the map, as moving it reports: there is no Maps key here.
  tester
      .widget<PickupMap>(find.byType(PickupMap))
      .onChanged(const GeoPoint(latitude: 6.4338, longitude: 3.4290));
  await settle(tester);
  expect(find.text(l10n.meetFormMapSet), findsOneWidget);
  await _tap(tester, find.byKey(const ValueKey<String>('meet.publish')));
  await settle(tester, timeout: const Duration(seconds: 5));
  expect(find.text('Sunday picnic'), findsOneWidget);
  expect(find.text(l10n.meetHostedBy('Adaeze')), findsOneWidget);
  expect(find.byKey(const ValueKey<String>('meet.cancel')), findsOneWidget);
  await app.dispose(tester);
}

Future<void> _providerState(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  _neverSetUp(app);
  await _go(tester, app, AppRoutes.providerOnboarding);
  // The same picker as the request form, choosing several.
  await _tap(tester, find.byKey(const Key('service-picker-field')));
  await _tap(tester, find.byKey(const Key('service-option-errands_delivery')));
  await _tap(tester, find.byKey(const Key('service-option-shopping')));
  await _tap(tester, find.byKey(const Key('service-picker-done')));
  expect(find.text(l10n.servicePickerSelectedCount(2)), findsOneWidget);
  final field = find.byKey(const ValueKey<String>('onboarding.state'));
  await _reveal(tester, field);
  await tester.tap(field);
  await settle(tester);
  // All 36 states and the FCT, filtered by what is typed.
  await tester.enterText(
    find.descendant(of: field, matching: find.byType(TextField)),
    'Kan',
  );
  await settle(tester);
  await tester.tap(find.widgetWithText(MenuItemButton, 'Kano').last);
  await settle(tester);
  await _tapText(tester, l10n.actionContinue);
  await settle(tester, timeout: const Duration(seconds: 5));
  final me = app.container.read(mockBehaviorProvider).currentUserId;
  expect(app.database.kycProfiles[me]!.serviceAreaIds, <String>['kano']);
  await app.dispose(tester);
}

Future<void> _onlineHeartbeat(WidgetTester tester) async {
  final app = await _signedInApp(
    tester,
    overrides: <Override>[
      deviceLocationProvider.overrideWithValue(const _FixedLocation()),
    ],
  );
  await _switchToProvider(tester, app);
  expect(app.database.reportedPositions, isEmpty);
  // Matching only considers a position younger than two minutes, so going
  // online must start reporting one straight away, with no job.
  await _tap(tester, find.byType(SwitchListTile));
  await settle(tester);
  expect(app.database.reportedPositions, hasLength(1));
  await tester.pump(const Duration(seconds: 46));
  await settle(tester);
  expect(app.database.reportedPositions, hasLength(2));
  await _tap(tester, find.byType(SwitchListTile));
  await settle(tester);
  await tester.pump(const Duration(seconds: 90));
  expect(app.database.reportedPositions, hasLength(2));
  await app.dispose(tester);
}

Future<void> _providerDashboard(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  await _switchToProvider(tester, app);
  final wallet = await app.container.read(walletSummaryProvider.future);
  final total = wallet.available + wallet.pending;
  final balance = find.byKey(const ValueKey<String>('providerDash.balance'));
  // The fixture's +234 801 234 5678, as the sportsbook panels show a number.
  expect(find.text('80*******8'), findsOneWidget);
  expect(
    find.text(l10n.providerDashTrustTier('III', l10n.trustLevelTrusted)),
    findsOneWidget,
  );
  expect(tester.widget<Text>(balance).data, '${total.currencyCode} *****');
  await _tap(
    tester,
    find.byKey(const ValueKey<String>('providerDash.toggleBalance')),
  );
  expect(tester.widget<Text>(balance).data, total.format());
  await _tap(
    tester,
    find.byKey(const ValueKey<String>('providerDash.withdraw')),
  );
  await _enter(tester, '${l10n.walletWithdrawAmount} (NGN)', '1000');
  await _tapText(tester, l10n.walletWithdrawCta);
  await settle(tester, timeout: const Duration(seconds: 5));
  _expectToast(l10n.walletWithdrawSent);
  // Withdraw is the only way out, and it is instant: no second button.
  expect(
    find.byKey(const ValueKey<String>('providerDash.instantPayout')),
    findsNothing,
  );
  await app.dispose(tester);
}

Future<void> _chooseRole(WidgetTester tester) async {
  final app = await TestApp.pump(tester);
  // An account created after the role screen shipped, not yet answered.
  final me = app.behavior.currentUserId;
  app.database.users[me] = app.database.users[me]!.copyWith(
    roleSelected: false,
  );
  await signInThroughUi(tester);
  expect(find.text(l10n.roleTitle), findsOneWidget);
  expect(find.text(l10n.roleCustomerBody), findsOneWidget);
  expect(find.text(l10n.roleProviderBody), findsOneWidget);
  await _tap(tester, find.byKey(const Key('role-provider')));
  expect(find.text(l10n.roleProviderNote), findsOneWidget);
  await _tap(tester, find.byKey(const Key('role-continue')));
  // Into provider onboarding, still in customer mode: approval comes first.
  expect(
    app.container.read(routerProvider).state.uri.path,
    AppRoutes.providerOnboarding,
  );
  final user = app.database.users[me]!;
  expect(user.roleSelected, isTrue);
  expect(user.signupRole, UserMode.provider);
  expect(user.activeMode, UserMode.customer);
  // Not asked again.
  await _go(tester, app, AppRoutes.customerHome);
  expect(find.text(l10n.roleTitle), findsNothing);
  await app.dispose(tester);
}

/// The third card (owner, 2026-12-08): a customer account that opens in
/// Meet, where the person signs up.
Future<void> _chooseMeet(WidgetTester tester) async {
  final app = await TestApp.pump(tester);
  final me = app.behavior.currentUserId;
  app.database.users[me] = app.database.users[me]!.copyWith(
    roleSelected: false,
  );
  await signInThroughUi(tester);
  expect(find.text(l10n.roleMeetTitle), findsOneWidget);
  expect(find.text(l10n.roleMeetBody), findsOneWidget);
  await _tap(tester, find.byKey(const Key('role-meet')));
  await settle(tester);
  final user = app.database.users[me]!;
  expect(user.roleSelected, isTrue);
  expect(user.signupRole, UserMode.customer);
  expect(
    app.container.read(routerProvider).state.uri.path,
    startsWith(AppRoutes.meet),
  );
  await app.dispose(tester);
}

Future<void> _servicePickerSearch(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  await tester.tap(find.byKey(const ValueKey<String>('home.newRequest')));
  await settle(tester);
  expect(find.text(l10n.servicePickerPlaceholder), findsOneWidget);
  await tester.tap(find.byKey(const Key('service-picker-field')));
  await settle(tester);
  final search = find.byKey(const Key('service-picker-search'));
  await tester.enterText(search, 'document');
  await settle(tester);
  expect(
    find.byKey(const Key('service-option-document_delivery')),
    findsOneWidget,
  );
  expect(find.byKey(const Key('service-option-shopping')), findsNothing);
  await tester.enterText(search, 'zzzz');
  await settle(tester);
  expect(find.text(l10n.servicePickerEmpty('zzzz')), findsOneWidget);
  await tester.enterText(search, 'document');
  await settle(tester);
  await tester.tap(find.byKey(const Key('service-option-document_delivery')));
  await settle(tester);
  // Chosen, shown with its name, and removable.
  expect(find.text(l10n.servicePickerPlaceholder), findsNothing);
  await tester.tap(find.byKey(const Key('service-picker-remove')));
  await settle(tester);
  expect(find.text(l10n.servicePickerPlaceholder), findsOneWidget);
  await app.dispose(tester);
}

Future<void> _conciergeUsage(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  await _go(tester, app, AppRoutes.customerConcierge);
  expect(find.text(l10n.conciergeUsageLeft(10, 10)), findsOneWidget);
  await tester.enterText(
    find.widgetWithText(TextField, l10n.conciergeHint),
    'Deliver a parcel to Yaba',
  );
  await tester.tap(find.byTooltip(l10n.conciergeSend));
  await settle(tester, timeout: const Duration(seconds: 5));
  expect(find.text(l10n.conciergeUsageLeft(9, 10)), findsOneWidget);
  await app.dispose(tester);
}

Future<void> _homeService(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  expect(find.text(l10n.servicesAllAvailable), findsOneWidget);
  await tester.tap(find.byKey(const ValueKey<String>('home.services')));
  await settle(tester);
  await tester.enterText(
    find.byKey(const Key('service-picker-search')),
    'shop',
  );
  await settle(tester);
  await tester.tap(find.byKey(const Key('service-option-shopping')));
  await settle(tester);
  expect(
    app.container.read(routerProvider).state.uri.path,
    AppRoutes.customerRequestsNew,
  );
  // The request form opens with the service already chosen.
  expect(find.text(l10n.createTitle), findsOneWidget);
  expect(find.text(l10n.servicePickerPlaceholder), findsNothing);
  expect(find.byKey(const Key('service-picker-remove')), findsOneWidget);
  await app.dispose(tester);
}

// ---------------------------------------------------------------------------
// Suskii Meet v5 (M1-PR11). Meet is off in the mock by default, as it is for
// everybody who is not a tester; these flows turn it on.
// ---------------------------------------------------------------------------

String _path(TestApp app) => app.container.read(routerProvider).state.uri.path;

Future<TestApp> _meetApp(
  WidgetTester tester, {
  List<Override> overrides = const <Override>[],
}) async {
  final app = await _signedInApp(
    tester,
    overrides: overrides.isEmpty
        ? <Override>[
            deviceLocationProvider.overrideWithValue(const _FixedLocation()),
          ]
        : overrides,
  );
  app.database.meet.v5 = true;
  return app;
}

/// Entering Meet lands straight on Discover's photo cards. Liking someone
/// who already likes you is a match; the quick reply opens the chat; a phone
/// number is refused inline and the draft stays.
Future<void> _meetLikeToMatchToChat(WidgetTester tester) async {
  final app = await _meetApp(tester);
  await _tap(tester, find.byKey(const ValueKey<String>('home.suskiiMeet')));
  await settle(tester);
  expect(_path(app), AppRoutes.meetDiscover);
  expect(find.byKey(const ValueKey<String>('meet.deck')), findsOneWidget);
  expect(find.byTooltip(l10n.meetLike), findsWidgets);
  expect(find.byTooltip(l10n.meetPass), findsWidgets);

  for (var i = 0; i < 15 && !_path(app).startsWith('/meet/matches/'); i++) {
    await tester.tap(find.byKey(const ValueKey<String>('meet.like')));
    await settle(tester);
  }
  expect(_path(app), startsWith('/meet/matches/'));
  expect(find.text(l10n.meetMatchHeadline), findsOneWidget);
  // A match can also begin as an accepted message request, where only one
  // side liked anybody, so the screen reader says "matched" for every match
  // (audit 2026-12-19b, A.14).
  final semantics = tester.ensureSemantics();
  expect(
    find.bySemanticsLabel(RegExp(r'^You and .+ matched$')),
    findsOneWidget,
  );
  expect(find.bySemanticsLabel(RegExp('liked each other')), findsNothing);
  semantics.dispose();

  await tester.enterText(
    find.byKey(const ValueKey<String>('meet.composer.field')),
    'Hi there!',
  );
  await tester.tap(find.byKey(const ValueKey<String>('meet.composer.send')));
  await settle(tester);
  expect(_path(app), startsWith('/meet/chats/'));
  expect(find.text('Hi there!'), findsOneWidget);

  const contact = 'call me on 08031234567';
  await tester.enterText(
    find.byKey(const ValueKey<String>('meet.composer.field')),
    contact,
  );
  await tester.tap(find.byKey(const ValueKey<String>('meet.composer.send')));
  await settle(tester);
  expect(
    find.byKey(const ValueKey<String>('meet.chat.blocked')),
    findsOneWidget,
  );
  expect(find.text(l10n.meetBlockedReasonContact), findsOneWidget);
  // No bubble, and the draft is still in the composer.
  expect(
    find.descendant(
      of: find.byKey(const ValueKey<String>('meet.composer.field')),
      matching: find.text(contact),
    ),
    findsOneWidget,
  );
  await app.dispose(tester);
}

String _topCard(WidgetTester tester) => tester
    .widget<SCardDeck<DiscoveryCard>>(
      find.byKey(const ValueKey<String>('meet.deck')),
    )
    .items
    .first
    .profileId;

/// Drags the top card of the Discover deck by [by] and lets it settle.
Future<void> _swipeTop(WidgetTester tester, Offset by) async {
  await tester.drag(
    find.byKey(ValueKey<String>('meet.card.${_topCard(tester)}')),
    by,
  );
  // The fly-out, then the swipe call, then whatever it opens.
  for (var i = 0; i < 3; i++) {
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// The photo the top card shows now.
String? _topPhoto(WidgetTester tester) => tester
    .widget<SNetworkPhoto>(
      find
          .descendant(
            of: find.byKey(ValueKey<String>('meet.card.${_topCard(tester)}')),
            matching: find.byType(SNetworkPhoto),
          )
          .first,
    )
    .path;

/// The demo deck, as the owner swipes it: Suskii Meet on the home lands on
/// Discover; the quick filters narrow the deck; tapping the right of a card
/// shows the next photo; a swipe right is a like and a swipe left a pass,
/// both recorded; a swipe right on somebody who already likes you is a
/// match.
Future<void> _meetSwipeDeck(WidgetTester tester) async {
  final app = await _meetApp(tester);
  await _tap(tester, find.byKey(const ValueKey<String>('home.suskiiMeet')));
  await settle(tester);
  expect(_path(app), AppRoutes.meetDiscover);
  expect(find.text(l10n.meetDiscoverTitle), findsOneWidget);
  // Ada's photo is not verified yet.
  expect(find.byKey(const ValueKey<String>('meet.verifyBanner')), findsOne);
  // Each rail button is a button a screen reader can press, not only a
  // target for a pointer.
  final semantics = tester.ensureSemantics();
  for (final (key, label) in <(String, String)>[
    ('meet.superInterest', l10n.meetSuperInterest),
    ('meet.chat', l10n.meetChatOrWink),
    ('meet.like', l10n.meetLike),
    ('meet.pass', l10n.meetPass),
  ]) {
    expect(find.byKey(ValueKey<String>(key)), findsOneWidget);
    expect(
      tester.getSemantics(find.byKey(ValueKey<String>(key))),
      isSemantics(
        label: label,
        isButton: true,
        isEnabled: true,
        hasTapAction: true,
      ),
    );
  }
  semantics.dispose();
  // Today's set carries no distance; Online and km live in the stacks.
  expect(find.textContaining(RegExp(r'\d km away')), findsNothing);

  SCardDeck<DiscoveryCard> deck() => tester.widget<SCardDeck<DiscoveryCard>>(
    find.byKey(const ValueKey<String>('meet.deck')),
  );
  final everyone = deck().items.length;
  expect(everyone, greaterThanOrEqualTo(12));
  // A chip opens its own stack from Explore, and Home is left as it was.
  await tester.tap(find.byKey(const ValueKey<String>('meet.chip.popular')));
  await settle(tester);
  expect(_path(app), AppRoutes.meetStackPath(ExploreTab.popular));
  expect(find.byKey(const ValueKey<String>('meet.stack.title')), findsOne);
  await _go(tester, app, AppRoutes.meetDiscover);
  expect(deck().items.length, everyone);

  // Photos are painted portraits, and the right of the card moves on.
  final first = _topPhoto(tester);
  expect(first, startsWith(SMeetIllustrationSpec.prefix));
  final cardNow = _topCard(tester);
  // The upper part of the zone: the rail's buttons sit over its lower half.
  final next = tester.getRect(
    find.descendant(
      of: find.byKey(ValueKey<String>('meet.card.$cardNow')),
      matching: find.byKey(const ValueKey<String>('meet.card.next')),
    ),
  );
  await tester.tapAt(Offset(next.center.dx, next.top + next.height * 0.15));
  await settle(tester);
  expect(_topCard(tester), cardNow);
  expect(_topPhoto(tester), isNot(first));

  final meet = app.database.meet;
  String me() => meet.profileOf[app.behavior.currentUserId]!;
  const likesAda = <String>{
    'meet-p-zainab',
    'meet-p-femi',
    'meet-p-ngozi',
    'meet-p-tobi',
  };

  // Right on somebody who has not liked Ada: a like, and no match.
  while (likesAda.contains(_topCard(tester))) {
    await _swipeTop(tester, const Offset(-600, 0));
  }
  final liked = _topCard(tester);
  await _swipeTop(tester, const Offset(600, 0));
  expect(meet.swipes['${me()}|$liked']?.action, SwipeAction.like);
  expect(_path(app), AppRoutes.meetDiscover);
  expect(find.byKey(ValueKey<String>('meet.card.$liked')), findsNothing);

  // Left: a pass.
  final passed = _topCard(tester);
  await _swipeTop(tester, const Offset(-600, 0));
  expect(meet.swipes['${me()}|$passed']?.action, SwipeAction.pass);
  expect(_path(app), AppRoutes.meetDiscover);

  // Right on somebody who already likes Ada: the match screen.
  while (!likesAda.contains(_topCard(tester))) {
    await _swipeTop(tester, const Offset(-600, 0));
  }
  final mutual = _topCard(tester);
  await _swipeTop(tester, const Offset(600, 0));
  expect(meet.swipes['${me()}|$mutual']?.action, SwipeAction.like);
  expect(_path(app), startsWith('/meet/matches/'));
  expect(find.text(l10n.meetMatchHeadline), findsOneWidget);
  await app.dispose(tester);
}

/// The second super interest of the day is refused by the daily limit (the
/// first sent from the rail, the second by a swipe up). The server recorded
/// nothing, so the person stays in the deck to like or pass.
Future<void> _meetRefusedSwipeKeepsCard(WidgetTester tester) async {
  final app = await _meetApp(tester);
  // Plans are on sale, so asking for none is a decision and not a gap.
  app.database.meet.features.add(MeetFeature.vip);
  await _go(tester, app, AppRoutes.meetDiscover);
  // The first from the rail's star, the second by a swipe up: both are the
  // same super interest.
  await tester.tap(find.byKey(const ValueKey<String>('meet.superInterest')));
  await settle(tester);
  // The first may be a match; Discover is where the second one is sent from.
  if (_path(app) != AppRoutes.meetDiscover) {
    await _go(tester, app, AppRoutes.meetDiscover);
  }
  final refused = _topCard(tester);
  await _swipeTop(tester, const Offset(0, -700));
  expect(_path(app), AppRoutes.meetDiscover);
  expect(_topCard(tester), refused);
  expect(find.byKey(ValueKey<String>('meet.card.$refused')), findsOneWidget);
  // Every plan gets one a day, so the refusal is said and no plan is offered.
  _expectToast(l10n.errMeetDailyLimit);
  expect(find.text(l10n.meetPaywallGoldHeadline), findsNothing);
  await app.dispose(tester);
}

/// Gold for a member: its likes are unlimited and its winks the most, so a
/// like or a wink over today's allowance opens the paywall on Gold. The
/// allowances are lowered to none to reach the limit without spending it.
Future<void> _meetOverLimitAsksForGold(WidgetTester tester) async {
  final app = await _meetApp(tester);
  // Plans are on sale (`meet.vip`) and this member holds none.
  app.database.meet
    ..features.add(MeetFeature.vip)
    ..likesPerDay = 0
    ..winksPerDay = 0;
  await _tap(tester, find.byKey(const ValueKey<String>('home.suskiiMeet')));
  await settle(tester);
  expect(_path(app), AppRoutes.meetDiscover);
  final card = _topCard(tester);
  await tester.tap(find.byKey(const ValueKey<String>('meet.like')));
  await settle(tester);
  expect(find.text(l10n.meetPaywallGoldHeadline), findsOneWidget);

  await _go(tester, app, AppRoutes.meetDiscover);
  expect(_topCard(tester), card, reason: 'the refused like recorded nothing');

  await _go(
    tester,
    app,
    AppRoutes.meetProfilePath('meet-p-tobi'),
    extra: const InAppLaunch(),
  );
  await _tap(tester, find.byKey(const ValueKey<String>('meet.profile.wink')));
  expect(find.text(l10n.meetPaywallGoldHeadline), findsOneWidget);
  await app.dispose(tester);
}

/// With Gold already held there is no plan to offer: a wink over Gold's own
/// allowance says so and stays on the profile.
Future<void> _meetGoldOverLimitSaysSo(WidgetTester tester) async {
  final app = await _meetApp(tester);
  final meet = app.database.meet..winksPerDay = 0;
  meet.features.add(MeetFeature.vip);
  meet.heldTiers[app.behavior.currentUserId] = <String, DateTime>{
    'gold': DateTime.now().toUtc().add(const Duration(days: 30)),
  };
  await _tap(tester, find.byKey(const ValueKey<String>('home.suskiiMeet')));
  await settle(tester);
  final profile = AppRoutes.meetProfilePath('meet-p-tobi');
  await _go(tester, app, profile, extra: const InAppLaunch());
  await _tap(tester, find.byKey(const ValueKey<String>('meet.profile.wink')));
  _expectToast(l10n.errMeetDailyLimit);
  expect(find.text(l10n.meetPaywallGoldHeadline), findsNothing);
  expect(_path(app), profile);
  await app.dispose(tester);
}

/// Tiles in Explore's lists, built or not.
Finder get _exploreTiles => find.byWidgetPredicate(
  (w) =>
      w.key is ValueKey<String> &&
      (w.key! as ValueKey<String>).value.startsWith('meet.tile.'),
  skipOffstage: false,
);

/// Without Gold, Explore shows a day's allowance of new people: the list
/// stops there, says when new people come, and offers Gold for more now.
Future<void> _meetExploreDailyLimit(WidgetTester tester) async {
  final app = await _meetApp(tester);
  app.database.meet
    ..features.add(MeetFeature.vip)
    ..nearbyMaxPerDay = 2;
  await _tap(tester, find.byKey(const ValueKey<String>('home.suskiiMeet')));
  await settle(tester);
  await _go(tester, app, AppRoutes.meetExplore);
  expect(_exploreTiles, findsNWidgets(2));
  await _reveal(
    tester,
    find.byKey(const ValueKey<String>('meet.explore.refreshes')),
  );
  expect(find.text(l10n.meetExploreMoreTitle), findsOneWidget);
  await _tap(tester, find.byKey(const ValueKey<String>('meet.upsell.open')));
  expect(find.text(l10n.meetPaywallGoldHeadline), findsOneWidget);
  await app.dispose(tester);
}

/// At the limit with nobody already shown left to show (all liked or
/// passed), the server sends no one and a refresh time. That is not an empty
/// Explore: it says when new people come and offers Gold, as above.
Future<void> _meetExploreLimitNobodyLeft(WidgetTester tester) async {
  final app = await _meetApp(tester);
  app.database.meet
    ..features.add(MeetFeature.vip)
    ..nearbyMaxPerDay = 0
    ..boosts.clear();
  await _tap(tester, find.byKey(const ValueKey<String>('home.suskiiMeet')));
  await settle(tester);
  await _go(tester, app, AppRoutes.meetExplore);
  expect(_exploreTiles, findsNothing);
  expect(
    find.byKey(const ValueKey<String>('meet.explore.empty')),
    findsNothing,
  );
  expect(
    find.byKey(const ValueKey<String>('meet.explore.refreshes')),
    findsOneWidget,
  );
  await _tap(tester, find.byKey(const ValueKey<String>('meet.upsell.open')));
  expect(find.text(l10n.meetPaywallGoldHeadline), findsOneWidget);
  await app.dispose(tester);
}

/// With no plans on sale (`meet.vip` off) the paywall would not open, so a
/// like over the allowance is said rather than lost, and Explore's limit
/// says when new people come without a Gold offer that leads nowhere.
Future<void> _meetLimitsWithoutPlans(WidgetTester tester) async {
  final app = await _meetApp(tester);
  app.database.meet
    ..likesPerDay = 0
    ..nearbyMaxPerDay = 2;
  await _tap(tester, find.byKey(const ValueKey<String>('home.suskiiMeet')));
  await settle(tester);
  final card = _topCard(tester);
  await tester.tap(find.byKey(const ValueKey<String>('meet.like')));
  await settle(tester);
  _expectToast(l10n.errMeetDailyLimit);
  expect(_path(app), AppRoutes.meetDiscover);
  expect(_topCard(tester), card);

  await _go(tester, app, AppRoutes.meetExplore);
  await _reveal(
    tester,
    find.byKey(const ValueKey<String>('meet.explore.refreshes')),
  );
  expect(find.text(l10n.meetExploreMoreTitle), findsNothing);
  expect(find.byKey(const ValueKey<String>('meet.upsell.open')), findsNothing);
  await app.dispose(tester);
}

/// Gold's extra tabs lift the limit: the same allowance of none still lists
/// people, with no refresh time and nothing to buy.
Future<void> _meetExploreGoldNoLimit(WidgetTester tester) async {
  final app = await _meetApp(tester);
  final meet = app.database.meet..nearbyMaxPerDay = 0;
  meet.features.add(MeetFeature.vip);
  meet.heldTiers[app.behavior.currentUserId] = <String, DateTime>{
    'gold': DateTime.now().toUtc().add(const Duration(days: 30)),
  };
  await _tap(tester, find.byKey(const ValueKey<String>('home.suskiiMeet')));
  await settle(tester);
  await _go(tester, app, AppRoutes.meetExplore);
  expect(_exploreTiles, findsWidgets);
  expect(
    find.byKey(
      const ValueKey<String>('meet.explore.refreshes'),
      skipOffstage: false,
    ),
    findsNothing,
  );
  expect(
    find.text(l10n.meetExploreMoreTitle, skipOffstage: false),
    findsNothing,
  );
  await app.dispose(tester);
}

/// With Meet v5 off, /meet is today's meet-ups page and a v5 route leads
/// back to it.
Future<void> _meetOffKeepsMeetups(WidgetTester tester) async {
  final app = await _signedInApp(
    tester,
    overrides: <Override>[
      deviceLocationProvider.overrideWithValue(const _FixedLocation()),
    ],
  );
  await _tap(tester, find.byKey(const ValueKey<String>('home.suskiiMeet')));
  expect(find.text(l10n.meetSafetyTitle), findsOneWidget);
  await _go(tester, app, AppRoutes.meetDiscover);
  expect(_path(app), AppRoutes.meet);
  // The 1.4.0 address of a meet-up opens it under Events.
  const meetup = '/meet/6f1c2a9e-1b2c-4d3e-8f90-123456789abc';
  const moved = '/meet/events/6f1c2a9e-1b2c-4d3e-8f90-123456789abc';
  await _go(tester, app, meetup);
  expect(_path(app), moved);
  // The same link as an App Link, two moves in one.
  await _go(tester, app, AppRoutes.meet);
  await _go(tester, app, '/app$meetup');
  expect(_path(app), moved);
  await app.dispose(tester);
}

/// A link from outside the app to somebody's Meet profile or status opens a
/// holding screen: the profile is not loaded (opening it records a visit its
/// owner sees) and the status is not marked as seen until the person taps.
Future<void> _meetLinkWaits(WidgetTester tester) async {
  final app = await _meetApp(tester);
  const open = ValueKey<String>('link.open');
  final profileMenu = find.byKey(
    const ValueKey<String>('meet.menu.meet-p-tobi'),
  );
  await _go(tester, app, '/app${AppRoutes.meetProfilePath('meet-p-tobi')}');
  expect(find.byKey(open), findsOneWidget);
  expect(profileMenu, findsNothing);
  await _tap(tester, find.byKey(open));
  expect(find.byKey(open), findsNothing);
  expect(profileMenu, findsOneWidget);

  bool seen() => app.database.meet.statuses
      .where((s) => s.profileId == 'meet-p-chidi')
      .any((s) => s.viewers.contains('meet-p-ada'));
  expect(seen(), isFalse);
  await _go(tester, app, '/app${AppRoutes.meetStatusPath('meet-p-chidi')}');
  expect(find.byKey(open), findsOneWidget);
  expect(seen(), isFalse);
  await _tap(tester, find.byKey(open));
  expect(seen(), isTrue);
  await app.dispose(tester);
}

/// Report from a profile in two taps, blocking too by default.
Future<void> _meetReportAndBlock(WidgetTester tester) async {
  final app = await _meetApp(tester);
  // From inside Meet, as a person opening a profile is. Before Meet has
  // loaded, a route redirects through /meet and arrives as a link would,
  // behind the View profile tap.
  await _tap(tester, find.byKey(const ValueKey<String>('home.suskiiMeet')));
  await _go(
    tester,
    app,
    AppRoutes.meetProfilePath('meet-p-tobi'),
    extra: const InAppLaunch(),
  );
  await tester.tap(find.byKey(const ValueKey<String>('meet.menu.meet-p-tobi')));
  await settle(tester);
  await tester.tap(find.byKey(const ValueKey<String>('meet.menu.report')));
  await settle(tester);
  await tester.tap(find.byKey(const ValueKey<String>('meet.report.spam')));
  await settle(tester);
  await _tap(tester, find.byKey(const ValueKey<String>('meet.report.send')));
  await settle(tester);
  _expectToast(l10n.meetReportSent);
  expect(app.database.meet.isBlockedPair('meet-p-ada', 'meet-p-tobi'), isTrue);
  await app.dispose(tester);
}

/// Nearby groups people by distance band (never metres); Events are the
/// meet-ups as tickets.
Future<void> _meetNearbyBands(WidgetTester tester) async {
  final app = await _meetApp(tester);
  await _go(tester, app, AppRoutes.meetNearby);
  expect(find.text(l10n.meetBandUnder5), findsWidgets);
  await _tapText(tester, l10n.meetEvents);
  expect(
    find.byKey(const ValueKey<String>('meet.card.meet-1')),
    findsOneWidget,
  );
  await app.dispose(tester);
}

/// A match's status opens in the viewer.
Future<void> _meetStatusView(WidgetTester tester) async {
  final app = await _meetApp(tester);
  await _go(tester, app, AppRoutes.meetChats);
  await _tap(
    tester,
    find.byKey(const ValueKey<String>('meet.status.meet-p-chidi')),
  );
  expect(
    find.text('Who else is at the Lekki food fair this weekend?'),
    findsOneWidget,
  );
  await app.dispose(tester);
}

/// Deleting the Meet profile sends the person back to onboarding.
Future<void> _meetDeleteProfile(WidgetTester tester) async {
  final app = await _meetApp(tester);
  await _go(tester, app, AppRoutes.meetMeSettings);
  await _tap(tester, find.byKey(const ValueKey<String>('meet.me.delete')));
  await tester.tap(find.byKey(const ValueKey<String>('meet.delete.confirm')));
  await settle(tester);
  expect(_path(app), AppRoutes.meetOnboarding);
  await app.dispose(tester);
}

/// "Use my approximate area" (found on a phone, 1.5.0 build 30): Continue on
/// the disclosure is the consent, so it records `location` before the area is
/// sent. The mock refuses an area without that consent, as `meet_set_area`
/// does; before the fix the step never completed.
Future<void> _meetAreaRecordsLocationConsent(WidgetTester tester) async {
  final app = await _meetApp(tester);
  final uid = app.behavior.currentUserId;
  final meet = app.database.meet;
  meet.people[meet.profileOf[uid]]!.areaLabel = null;
  expect(meet.locationConsent, isNot(contains(uid)));
  await _go(tester, app, AppRoutes.meetOnboarding);
  final next = find.byKey(const ValueKey<String>('meet.onboarding.next'));
  // Name, photos, intent, you: already filled in for Ada.
  for (var i = 0; i < 4; i++) {
    await _tap(tester, next);
  }
  expect(find.text(l10n.meetAreaUseMine), findsOneWidget);
  expect(tester.widget<SButton>(next).onPressed, isNull);

  // Arriving at the step opens the disclosure by itself.
  await _tap(tester, find.byKey(const ValueKey<String>('meet.area.continue')));
  expect(meet.locationConsent, contains(uid));
  expect(
    find.byKey(const ValueKey<String>('meet.onboarding.areaSet')),
    findsOneWidget,
  );
  expect(find.text('Lekki, Lagos'), findsOneWidget);
  expect(find.text(l10n.errConsentRequired), findsNothing);

  await _tap(tester, next);
  expect(
    find.byKey(const ValueKey<String>('meet.onboarding.hideErrands')),
    findsOneWidget,
  );
  await app.dispose(tester);
}

/// Explore's spotlight keeps each boosted person in front for 30 seconds
/// (owner, 2026-12-06), and See all asks somebody with no subscription for
/// Gold rather than listing everyone.
Future<void> _meetExploreSpotlight(WidgetTester tester) async {
  final app = await _meetApp(tester);
  // Subscriptions exist (`meet.vip`), and this member holds none.
  app.database.meet.features.add(MeetFeature.vip);
  await _tap(tester, find.byKey(const ValueKey<String>('home.suskiiMeet')));
  await settle(tester);
  await _go(tester, app, AppRoutes.meetExplore);
  final spotlight = find.byKey(
    const ValueKey<String>('meet.explore.spotlight'),
  );
  expect(spotlight, findsOneWidget);
  // Rounded: the last card stops at the screen's edge, short of a whole page.
  int front() => tester.widget<PageView>(spotlight).controller!.page!.round();
  expect(front(), 0);

  await tester.pump(const Duration(seconds: 29));
  await settle(tester);
  expect(front(), 0, reason: 'still the first person after 29 seconds');
  await tester.pump(const Duration(seconds: 1));
  await settle(tester);
  expect(front(), 1, reason: 'the next person at 30 seconds');

  await tester.tap(find.byKey(const ValueKey<String>('meet.explore.seeAll')));
  await settle(tester);
  expect(find.text(l10n.meetPaywallGoldHeadline), findsOneWidget);
  await app.dispose(tester);
}

/// Send message on a profile goes by what is already between the two
/// (phone, 2026-12-06): a shared chat opens, their request opens Requests,
/// and once ours is sent the button says so and a second tap explains,
/// where the server's refusal had read "This profile isn't available".
Future<void> _meetProfileSendMessage(WidgetTester tester) async {
  final app = await _meetApp(tester);
  final meet = app.database.meet;
  meet.features.add(MeetFeature.vip);
  meet.heldTiers[app.behavior.currentUserId] = <String, DateTime>{
    'premium': DateTime.now().toUtc().add(const Duration(days: 30)),
  };
  final send = find.byKey(const ValueKey<String>('meet.profile.message'));
  await _tap(tester, find.byKey(const ValueKey<String>('home.suskiiMeet')));
  await settle(tester);

  // Kofi and Ada already talk.
  await _go(
    tester,
    app,
    AppRoutes.meetProfilePath('meet-p-kofi'),
    extra: const InAppLaunch(),
  );
  await _tap(tester, send);
  expect(_path(app), AppRoutes.meetChatPath('meet-c-2'));

  // Amaka has asked Ada (the fixture's request).
  await _go(
    tester,
    app,
    AppRoutes.meetProfilePath('meet-p-amaka'),
    extra: const InAppLaunch(),
  );
  expect(find.text(l10n.meetReachSeeTheirs), findsOneWidget);
  await _tap(tester, send);
  expect(_path(app), AppRoutes.meetRequests);

  // Tobi: write, send, and the button says it is waiting.
  await _go(
    tester,
    app,
    AppRoutes.meetProfilePath('meet-p-tobi'),
    extra: const InAppLaunch(),
  );
  await _tap(tester, send);
  await tester.enterText(
    find.byKey(const ValueKey<String>('meet.reach.text')),
    'Hello Tobi',
  );
  await _tap(tester, find.byKey(const ValueKey<String>('meet.reach.send')));
  expect(find.text(l10n.meetReachSentLabel), findsOneWidget);
  await _tap(tester, send);
  _expectToast(l10n.meetReachWaiting('Tobi'));
  expect(find.text(l10n.meetProfileUnavailable), findsNothing);
  await app.dispose(tester);
}

Future<void> _meetAreaLocationRefused(WidgetTester tester) async {
  final app = await _meetApp(
    tester,
    overrides: <Override>[
      deviceLocationProvider.overrideWithValue(const _FakeLocation()),
    ],
  );
  final uid = app.behavior.currentUserId;
  final meet = app.database.meet;
  meet.people[meet.profileOf[uid]]!.areaLabel = null;
  await _go(tester, app, AppRoutes.meetOnboarding);
  final next = find.byKey(const ValueKey<String>('meet.onboarding.next'));
  for (var i = 0; i < 4; i++) {
    await _tap(tester, next);
  }
  await _tap(tester, find.byKey(const ValueKey<String>('meet.area.continue')));
  final needed = find.byKey(const ValueKey<String>('meet.area.locationNeeded'));
  expect(needed, findsOneWidget);
  expect(find.text(l10n.meetLocationDenied), findsOneWidget);
  // Try again asks once more and, still refused, explains again.
  await _tap(tester, find.byKey(const ValueKey<String>('meet.area.tryAgain')));
  expect(needed, findsOneWidget);
  await _tap(tester, find.text(l10n.actionCancel));
  expect(needed, findsNothing);
  expect(
    find.byKey(const ValueKey<String>('meet.onboarding.areaSet')),
    findsNothing,
  );
  await app.dispose(tester);
}

/// The area step offers the country switch first when the phone is in
/// another country. "Not now" is told the area must be in Suskii's country.
/// A switch the server refuses (Ada has errands under way) keeps the
/// refusal's own reason on screen: before, that advice replaced it at once.
Future<void> _meetAreaCountrySwitchRefused(WidgetTester tester) async {
  final app = await _meetApp(
    tester,
    overrides: <Override>[
      deviceLocationProvider.overrideWithValue(const _InRwanda()),
    ],
  );
  final uid = app.behavior.currentUserId;
  final meet = app.database.meet;
  meet.people[meet.profileOf[uid]]!.areaLabel = null;
  await _go(tester, app, AppRoutes.meetOnboarding);
  final next = find.byKey(const ValueKey<String>('meet.onboarding.next'));
  for (var i = 0; i < 4; i++) {
    await _tap(tester, next);
  }
  final disclosure = find.byKey(const ValueKey<String>('meet.area.continue'));
  final offer = find.text(l10n.countryFollowTitle(l10n.countryRw));

  // A message on screen would hold the next one back in the queue, so each
  // is let go before the next step.
  Future<void> letTheMessageGo() async {
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
  }

  await _tap(tester, disclosure);
  expect(offer, findsOneWidget);
  await _tap(
    tester,
    find.byKey(const ValueKey<String>('country.follow.notNow')),
  );
  _expectToast(l10n.meetAreaOtherCountry);
  await letTheMessageGo();
  expect(find.text(l10n.meetAreaOtherCountry), findsNothing);

  await _tapText(tester, l10n.meetAreaUseMine);
  await _tap(tester, disclosure);
  expect(offer, findsOneWidget);
  await _tap(
    tester,
    find.byKey(const ValueKey<String>('country.follow.switch')),
  );
  _expectToast(l10n.errCountryChangeBlocked);
  expect(find.text(l10n.meetAreaOtherCountry), findsNothing);
  // Nor is the advice waiting behind the refusal.
  await letTheMessageGo();
  expect(find.text(l10n.meetAreaOtherCountry), findsNothing);
  expect(
    find.byKey(const ValueKey<String>('meet.onboarding.areaSet')),
    findsNothing,
  );
  await app.dispose(tester);
}

// ---------------------------------------------------------------------------
// Sign in with email and password, the role choice and the address step
// (2026-12-01)
// ---------------------------------------------------------------------------

Future<TestApp> _atSignIn(
  WidgetTester tester, {
  Map<String, Object> prefs = const <String, Object>{},
  List<Override> overrides = const <Override>[],
}) => TestApp.pump(tester, prefs: prefs, overrides: overrides);

Future<void> _type(WidgetTester tester, String key, String value) async {
  await tester.enterText(find.byKey(ValueKey<String>(key)), value);
  await settle(tester);
}

Future<void> _passwordSignInRules(WidgetTester tester) async {
  final app = await _atSignIn(tester);
  expect(find.byKey(const ValueKey<String>('auth.google')), findsOneWidget);
  expect(find.byKey(const ValueKey<String>('auth.forgot')), findsOneWidget);
  expect(find.byKey(const ValueKey<String>('auth.phoneEnded')), findsNothing);
  expect(
    find.textContaining(RegExp('phone', caseSensitive: false)),
    findsNothing,
  );

  // An email that is not one: said before any round trip.
  await _type(tester, 'auth.email', 'not-an-email');
  await _type(tester, 'auth.password', 'errands2026');
  await _tap(tester, find.byKey(const ValueKey<String>('auth.signIn')));
  expect(find.text(l10n.authEmailInvalid), findsOneWidget);

  // A wrong password: the same words whether or not the email has an
  // account, so the screen never tells anybody which emails are registered.
  await _type(tester, 'auth.email', 'someone@example.com');
  await _type(tester, 'auth.password', 'short');
  await _tap(tester, find.byKey(const ValueKey<String>('auth.signIn')));
  expect(find.text(l10n.errInvalidCredentials), findsOneWidget);
  expect(app.container.read(routerProvider).state.uri.path, AppRoutes.auth);
  await app.dispose(tester);
}

Future<void> _createAccount(WidgetTester tester) async {
  final app = await _atSignIn(tester);
  await _tap(tester, find.byKey(const ValueKey<String>('auth.toCreate')));
  expect(find.text(l10n.authCreateTitle), findsOneWidget);
  await _type(tester, 'auth.email', 'new.customer@example.com');

  await _type(tester, 'auth.password', 'letters');
  await _tap(tester, find.byKey(const ValueKey<String>('auth.create')));
  expect(find.text(l10n.errWeakPassword), findsOneWidget);

  await _type(tester, 'auth.password', 'errands2026');
  await _type(tester, 'auth.passwordAgain', 'errands2025');
  await _tap(tester, find.byKey(const ValueKey<String>('auth.create')));
  expect(find.text(l10n.authPasswordMismatch), findsOneWidget);

  await _type(tester, 'auth.passwordAgain', 'errands2026');
  await _tap(tester, find.byKey(const ValueKey<String>('auth.create')));
  expect(find.text(l10n.authConfirmTitle), findsOneWidget);
  expect(
    find.text(l10n.authConfirmSentNote('new.customer@example.com')),
    findsOneWidget,
  );
  await _type(tester, 'auth.code', '123456');
  await _tap(tester, find.byKey(const ValueKey<String>('auth.confirm')));
  expect(find.byKey(const ValueKey<String>('home.newRequest')), findsOneWidget);

  // The password the account was made with is the one that signs in.
  await _signOutThroughRepository(tester, app);
  await _type(tester, 'auth.email', 'new.customer@example.com');
  await _type(tester, 'auth.password', 'errands2025');
  await _tap(tester, find.byKey(const ValueKey<String>('auth.signIn')));
  expect(find.text(l10n.errInvalidCredentials), findsOneWidget);
  await _type(tester, 'auth.password', 'errands2026');
  await _tap(tester, find.byKey(const ValueKey<String>('auth.signIn')));
  expect(find.byKey(const ValueKey<String>('home.newRequest')), findsOneWidget);
  await app.dispose(tester);
}

Future<void> _signOutThroughRepository(WidgetTester tester, TestApp app) async {
  await app.run(
    tester,
    () => app.container.read(authRepositoryProvider).signOut(),
  );
  await settle(tester);
  expect(find.byKey(const ValueKey<String>('auth.email')), findsOneWidget);
}

Future<void> _resetPassword(WidgetTester tester) async {
  final app = await _atSignIn(tester);
  await _tap(tester, find.byKey(const ValueKey<String>('auth.forgot')));
  expect(find.text(l10n.authResetSubtitle), findsOneWidget);
  await _type(tester, 'auth.email', 'ada@example.com');
  await _tap(tester, find.byKey(const ValueKey<String>('auth.sendReset')));
  // Worded for an email with or without an account.
  expect(find.text(l10n.authResetSentNote('ada@example.com')), findsOneWidget);
  await _type(tester, 'auth.code', '123456');
  await _type(tester, 'auth.newPassword', 'weak');
  await _tap(tester, find.byKey(const ValueKey<String>('auth.savePassword')));
  expect(find.text(l10n.errWeakPassword), findsOneWidget);
  await _type(tester, 'auth.newPassword', 'newpass2026');
  // The code signs in, then saving the password fails: the page stays, says
  // so, and Save tries the password again without the spent code.
  app.behavior.failNextPasswordUpdate = true;
  await _tap(tester, find.byKey(const ValueKey<String>('auth.savePassword')));
  expect(find.text(l10n.errNetwork), findsOneWidget);
  expect(find.byKey(const ValueKey<String>('home.newRequest')), findsNothing);
  await _tap(tester, find.byKey(const ValueKey<String>('auth.savePassword')));
  expect(find.byKey(const ValueKey<String>('home.newRequest')), findsOneWidget);

  await _signOutThroughRepository(tester, app);
  await _type(tester, 'auth.email', 'ada@example.com');
  await _type(tester, 'auth.password', 'newpass2026');
  await _tap(tester, find.byKey(const ValueKey<String>('auth.signIn')));
  expect(find.byKey(const ValueKey<String>('home.newRequest')), findsOneWidget);
  await app.dispose(tester);
}

Future<void> _chooseCustomer(WidgetTester tester) async {
  final app = await _atSignIn(
    tester,
    prefs: const <String, Object>{'address_prompt_seen': false},
    overrides: <Override>[
      deviceLocationProvider.overrideWithValue(const _FakeLocation()),
    ],
  );
  final me = app.behavior.currentUserId;
  app.database.users[me] = app.database.users[me]!.copyWith(
    roleSelected: false,
  );
  await signInThroughUi(tester);
  expect(find.text(l10n.roleTitle), findsOneWidget);
  await _tap(tester, find.byKey(const Key('role-customer')));
  await _tap(tester, find.byKey(const Key('role-continue')));
  // Straight to the address step, which never blocks the way home.
  expect(find.text(l10n.addressTitle), findsOneWidget);
  await _tap(tester, find.byKey(const ValueKey<String>('address.skip')));
  expect(find.byKey(const ValueKey<String>('home.newRequest')), findsOneWidget);
  expect(app.database.users[me]!.signupRole, UserMode.customer);
  expect(
    find.byKey(const ValueKey<String>('home.providerReminder')),
    findsNothing,
  );
  // Asked once.
  await _go(tester, app, AppRoutes.customerRequests);
  await _go(tester, app, AppRoutes.customerHome);
  expect(find.text(l10n.addressTitle), findsNothing);
  await app.dispose(tester);
}

Future<void> _chooseProviderSkipDocs(WidgetTester tester) async {
  final app = await _atSignIn(tester);
  final me = app.behavior.currentUserId;
  // A new account: no role chosen, no provider verification.
  app.database.users[me] = app.database.users[me]!.copyWith(
    roleSelected: false,
    providerVerification: VerificationStatus.unverified,
  );
  _neverSetUp(app);
  await signInThroughUi(tester);
  await _tap(tester, find.byKey(const Key('role-provider')));
  await _tap(tester, find.byKey(const Key('role-continue')));
  expect(
    app.container.read(routerProvider).state.uri.path,
    AppRoutes.providerOnboarding,
  );
  // The services, from the searchable list of every service.
  await _tap(tester, find.byKey(const Key('service-picker-field')));
  await _tap(tester, find.byKey(const Key('service-option-errands_delivery')));
  await _tap(tester, find.byKey(const Key('service-option-shopping')));
  await _tap(tester, find.byKey(const Key('service-picker-done')));
  expect(find.text(l10n.servicePickerSelectedCount(2)), findsOneWidget);
  final state = find.byKey(const ValueKey<String>('onboarding.state'));
  await _reveal(tester, state);
  await tester.tap(state);
  await settle(tester);
  await tester.enterText(
    find.descendant(of: state, matching: find.byType(TextField)),
    'Lag',
  );
  await settle(tester);
  await tester.tap(find.widgetWithText(MenuItemButton, 'Lagos').last);
  await settle(tester);
  await _tapText(tester, l10n.actionContinue);
  await settle(tester, timeout: const Duration(seconds: 5));
  // The documents, with a way past them.
  expect(
    app.container.read(routerProvider).state.uri.path,
    AppRoutes.providerKyc,
  );
  expect(
    find.byKey(const ValueKey<String>('kyc.firstRunIntro')),
    findsOneWidget,
  );
  await _tap(tester, find.byKey(const ValueKey<String>('kyc.skip')));
  // In, as a customer for now, and reminded.
  expect(find.byKey(const ValueKey<String>('home.newRequest')), findsOneWidget);
  expect(
    find.byKey(const ValueKey<String>('home.providerReminder')),
    findsOneWidget,
  );
  await _tap(
    tester,
    find.byKey(const ValueKey<String>('home.providerReminder.open')),
  );
  // Back into the provider set up: onboarding or the documents, whichever
  // the server says comes next.
  expect(
    app.container.read(routerProvider).state.uri.path,
    anyOf(AppRoutes.providerOnboarding, AppRoutes.providerKyc),
  );
  await app.dispose(tester);
}

class _LekkiLocation extends _FakeLocation {
  const _LekkiLocation();

  @override
  Future<LocationReading> current({bool allowLastKnown = false}) async =>
      const LocationReading.fix(GeoPoint(latitude: 6.4459, longitude: 3.4750));
}

Future<void> _addressAllowed(WidgetTester tester) async {
  final app = await _atSignIn(
    tester,
    prefs: const <String, Object>{'address_prompt_seen': false},
    overrides: <Override>[
      deviceLocationProvider.overrideWithValue(const _LekkiLocation()),
    ],
  );
  await signInThroughUi(tester);
  expect(find.text(l10n.addressTitle), findsOneWidget);
  await _tap(tester, find.byKey(const ValueKey<String>('map.useMyLocation')));
  // Shown for confirmation, already filled in from Google's geocoder.
  expect(find.text('12 Admiralty Way, Lekki Phase 1, Lagos'), findsOneWidget);
  // The customer corrects it before saving.
  await _type(
    tester,
    'address.label',
    '12 Admiralty Way, Lekki Phase 1, Lagos, blue gate',
  );
  await _tap(tester, find.byKey(const ValueKey<String>('address.save')));
  expect(find.byKey(const ValueKey<String>('home.newRequest')), findsOneWidget);
  final saved = app.database.homePlaces[app.behavior.currentUserId]!;
  expect(saved.label, '12 Admiralty Way, Lekki Phase 1, Lagos, blue gate');
  expect(saved.point.latitude, 6.4459);

  // The request form starts from it.
  await tester.tap(find.byKey(const ValueKey<String>('home.newRequest')));
  await settle(tester);
  expect(
    find.text('12 Admiralty Way, Lekki Phase 1, Lagos, blue gate'),
    findsOneWidget,
  );
  expect(find.text(l10n.mapPickupSet), findsOneWidget);

  // And the profile shows it, with the way back to change it.
  await _go(tester, app, AppRoutes.customerProfile);
  await _reveal(
    tester,
    find.byKey(const ValueKey<String>('profile.homeAddress')),
  );
  expect(
    find.text('12 Admiralty Way, Lekki Phase 1, Lagos, blue gate'),
    findsOneWidget,
  );
  await app.dispose(tester);
}

Future<void> _addressDenied(WidgetTester tester) async {
  final app = await _atSignIn(
    tester,
    prefs: const <String, Object>{'address_prompt_seen': false},
    overrides: <Override>[
      deviceLocationProvider.overrideWithValue(const _FakeLocation()),
    ],
  );
  await signInThroughUi(tester);
  await _tap(tester, find.byKey(const ValueKey<String>('map.useMyLocation')));
  expect(find.text(l10n.addressDenied), findsOneWidget);
  expect(find.text(l10n.addressOpenSettings), findsOneWidget);
  // The address can be searched for instead; until the pin is somewhere
  // there is nothing to save, and the app goes on regardless.
  expect(find.byKey(const ValueKey<String>('map.search')), findsOneWidget);
  expect(find.byKey(const ValueKey<String>('address.label')), findsNothing);
  await _tap(tester, find.byKey(const ValueKey<String>('address.skip')));
  expect(find.byKey(const ValueKey<String>('home.newRequest')), findsOneWidget);
  expect(app.database.homePlaces, isEmpty);

  // "Use my location" on the request form says why it did not work, under
  // the map too, instead of doing nothing.
  await tester.tap(find.byKey(const ValueKey<String>('home.newRequest')));
  await settle(tester);
  await _tap(tester, find.byKey(const ValueKey<String>('map.useMyLocation')));
  expect(
    find.byKey(const ValueKey<String>('map.locationError')),
    findsOneWidget,
  );
  expect(find.text(l10n.addressDenied), findsOneWidget);
  await app.dispose(tester);
}

/// Sends [text] to Ask Suskii and waits for the reply to be written.
Future<void> _ask(WidgetTester tester, String text) async {
  await tester.enterText(
    find.widgetWithText(TextField, l10n.conciergeHint),
    text,
  );
  await tester.tap(find.byTooltip(l10n.conciergeSend));
  await settle(tester, timeout: const Duration(seconds: 5));
}

Future<void> _conciergeOpensForm(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  await _go(tester, app, AppRoutes.customerConcierge);
  expect(find.text(l10n.conciergeTitle), findsWidgets);
  await _ask(tester, 'Deliver a package to my sister');
  await _ask(tester, 'Let me use the form');
  await _tap(
    tester,
    find.byKey(const ValueKey<String>('concierge.action.form')),
  );
  expect(find.text(l10n.createTitle), findsOneWidget);
  // What Ask Suskii gathered is on the form: the service and the words.
  expect(find.text('Deliver a package to my sister'), findsOneWidget);
  expect(find.byKey(const Key('service-picker-field')), findsOneWidget);
  expect(find.text(l10n.servicePickerPlaceholder), findsNothing);
  await app.dispose(tester);
}

/// Whether the publish card's Post request button can be tapped.
bool _publishEnabled(WidgetTester tester) =>
    tester
        .widget<SButton>(
          find.byKey(const ValueKey<String>('concierge.publish')),
        )
        .onPressed !=
    null;

/// The card starts its pin on the saved home address, whatever the pickup
/// is called (it used to need the labels to match, and otherwise sat on the
/// map's default centre, B2), and Post request counts that pin without the
/// map being touched.
Future<void> _conciergePostsFromHome(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  const home = GeoPoint(latitude: 6.5095, longitude: 3.3711);
  app.database.homePlaces[app.behavior.currentUserId] = const HomePlace(
    id: 'home-1',
    label: '4 Allen Avenue, Ikeja',
    point: home,
  );
  app.container.invalidate(homePlaceProvider);
  await _go(tester, app, AppRoutes.customerConcierge);
  await _ask(tester, 'Deliver a parcel for me');
  final before = app.database.requests.length;
  await _ask(tester, 'Yaba market, by the bus stop');
  expect(_publishEnabled(tester), isTrue);
  expect(
    find.byKey(const ValueKey<String>('concierge.pinChoose')),
    findsNothing,
  );
  expect(
    find.text(l10n.conciergePinAt('4 Allen Avenue, Ikeja')),
    findsOneWidget,
  );
  await _tap(tester, find.byKey(const ValueKey<String>('concierge.publish')));
  await settle(tester, timeout: const Duration(seconds: 5));
  expect(find.text(l10n.conciergePinNeeded), findsNothing);
  expect(app.database.requests.length, before + 1);
  final created = app.database.requests.values.last;
  expect(created.status, JobStatus.published);
  expect(created.pickup.point, home);
  expect(created.pickup.label, 'Yaba market, by the bus stop');
  await app.dispose(tester);
}

/// No saved home, but location is already allowed: the card's pin starts
/// on the phone's last known position without asking, and that counts.
Future<void> _conciergePostsFromLastKnown(WidgetTester tester) async {
  const here = GeoPoint(latitude: 6.2104, longitude: 7.0741);
  final app = await _signedInApp(
    tester,
    overrides: <Override>[
      deviceLocationProvider.overrideWithValue(
        const _FakeLocation(lastKnown: here),
      ),
    ],
  );
  await _go(tester, app, AppRoutes.customerConcierge);
  await _ask(tester, 'Deliver a parcel for me');
  final before = app.database.requests.length;
  await _ask(tester, 'Yaba market, by the bus stop');
  expect(_publishEnabled(tester), isTrue);
  await _tap(tester, find.byKey(const ValueKey<String>('concierge.publish')));
  await settle(tester, timeout: const Duration(seconds: 5));
  expect(app.database.requests.length, before + 1);
  expect(app.database.requests.values.last.pickup.point, here);
  await app.dispose(tester);
}

Future<void> _conciergePostsOnce(WidgetTester tester) async {
  final app = await _signedInApp(
    tester,
    overrides: <Override>[
      deviceLocationProvider.overrideWithValue(const _FixedLocation()),
    ],
  );
  await _go(tester, app, AppRoutes.customerConcierge);
  await _ask(tester, 'Deliver a parcel for me');
  final before = app.database.requests.length;
  expect(find.byKey(const ValueKey<String>('concierge.publish')), findsNothing);
  await _ask(tester, 'Yaba market, by the bus stop');
  // Complete: the card, nothing posted yet.
  expect(
    find.byKey(const ValueKey<String>('concierge.publish')),
    findsOneWidget,
  );
  expect(app.database.requests.length, before);

  // No pin, no post: matching needs the point. No home and no position,
  // so the map has nothing but its default centre, which is nobody's
  // pickup: Post request is disabled and the card says what to do.
  expect(_publishEnabled(tester), isFalse);
  expect(
    find.byKey(const ValueKey<String>('concierge.pinChoose')),
    findsOneWidget,
  );
  await tester.tap(
    find.byKey(const ValueKey<String>('concierge.publish')),
    warnIfMissed: false,
  );
  await settle(tester);
  expect(app.database.requests.length, before);

  await _tap(tester, find.byKey(const ValueKey<String>('map.useMyLocation')));
  expect(_publishEnabled(tester), isTrue);
  expect(
    find.byKey(const ValueKey<String>('concierge.pinChoose')),
    findsNothing,
  );
  // The address where the pin landed is shown, so a pin that is not at the
  // pickup Ask Suskii gathered is visible before posting.
  expect(
    find.text(l10n.conciergePinAt('12 Admiralty Way, Lekki Phase 1, Lagos')),
    findsOneWidget,
  );
  await _tap(tester, find.byKey(const ValueKey<String>('concierge.publish')));
  await settle(tester, timeout: const Duration(seconds: 5));
  expect(app.database.requests.length, before + 1);
  final created = app.database.requests.values.last;
  expect(created.status, JobStatus.published);
  expect(created.categoryId, 'errands_delivery');
  expect(created.pickup.label, 'Yaba market, by the bus stop');
  expect(created.pickup.point, isNotNull);
  expect(
    app.container.read(routerProvider).state.uri.path,
    AppRoutes.customerRequestDetailPath(created.id),
  );

  // Back on Ask Suskii the card now opens that request, and posts nothing.
  app.container.read(routerProvider).pop();
  await settle(tester);
  expect(find.text(l10n.conciergeViewRequest), findsOneWidget);
  await _tap(tester, find.byKey(const ValueKey<String>('concierge.publish')));
  await settle(tester, timeout: const Duration(seconds: 5));
  expect(app.database.requests.length, before + 1);
  expect(
    app.container.read(routerProvider).state.uri.path,
    AppRoutes.customerRequestDetailPath(created.id),
  );
  await app.dispose(tester);
}

Future<void> _conciergePages(WidgetTester tester) async {
  final app = await _signedInApp(tester);
  final router = app.container.read(routerProvider);
  final mine =
      app.database.requests.values
          .where((r) => r.customerId == app.behavior.currentUserId)
          .toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

  await _go(tester, app, AppRoutes.customerConcierge);
  await _ask(tester, 'Where is my delivery?');
  await _tap(
    tester,
    find.byKey(const ValueKey<String>('concierge.action.request')),
  );
  expect(
    router.state.uri.path,
    AppRoutes.customerRequestDetailPath(mine.first.id),
  );

  await _go(tester, app, AppRoutes.customerConcierge);
  await _ask(tester, 'I want to complain about a provider');
  await _tap(
    tester,
    find.byKey(const ValueKey<String>('concierge.action.support')),
  );
  expect(router.state.uri.path, AppRoutes.customerSupport);

  await _go(tester, app, AppRoutes.customerConcierge);
  await _ask(tester, 'Change my password in settings');
  await _tap(
    tester,
    find.byKey(const ValueKey<String>('concierge.action.settings')),
  );
  expect(router.state.uri.path, AppRoutes.customerSettings);
  await app.dispose(tester);
}

/// A phone with location switched off.
class _LocationOff extends _FakeLocation {
  const _LocationOff();

  @override
  Future<LocationReading> current({bool allowLastKnown = false}) async =>
      const LocationReading.missing('location_off');
}

Future<void> _useMyLocation(WidgetTester tester) async {
  Future<TestApp> openForm(DeviceLocation location) async {
    final app = await _signedInApp(
      tester,
      overrides: <Override>[deviceLocationProvider.overrideWithValue(location)],
    );
    await _go(tester, app, AppRoutes.customerRequestsNew);
    await _tap(tester, find.byKey(const ValueKey<String>('map.useMyLocation')));
    // The address lookup answers after the pin has moved.
    await tester.pump(const Duration(seconds: 1));
    await settle(tester);
    return app;
  }

  // Allowed: the pin is set and the address is filled in from Google.
  var app = await openForm(const _LekkiLocation());
  expect(find.text(l10n.mapPickupSet), findsOneWidget);
  // The pickup field is above the map: scroll back up to it.
  await tester.scrollUntilVisible(
    find.text(l10n.createPickupLabel),
    -200,
    scrollable: _mainList,
  );
  expect(find.text('12 Admiralty Way, Lekki Phase 1, Lagos'), findsOneWidget);
  expect(find.byKey(const ValueKey<String>('map.locationError')), findsNothing);
  await app.dispose(tester);

  // Off on the phone: says so, with the way to turn it on.
  app = await openForm(const _LocationOff());
  expect(find.text(l10n.mapLocationOff), findsOneWidget);
  expect(find.text(l10n.mapTurnOnLocation), findsOneWidget);
  expect(find.text(l10n.mapPickupNeeded), findsOneWidget);
  await app.dispose(tester);

  // Refused: says so, with the way to the app's settings.
  app = await openForm(const _FakeLocation());
  expect(find.text(l10n.addressDenied), findsOneWidget);
  expect(find.text(l10n.addressOpenSettings), findsOneWidget);
  await app.dispose(tester);
}

/// At the end of Explore the list starts again from the top (owner,
/// 2026-12-10) instead of stopping, so the same people come round again.
Future<void> _meetExploreLoops(WidgetTester tester) async {
  final app = await _meetApp(tester);
  await _tap(tester, find.byKey(const ValueKey<String>('home.suskiiMeet')));
  await settle(tester);
  await _go(tester, app, AppRoutes.meetExplore);
  final tiles = find.byWidgetPredicate(
    (w) =>
        w.key is ValueKey<String> &&
        (w.key! as ValueKey<String>).value.startsWith('meet.tile.'),
    skipOffstage: false,
  );
  final scroll = find.byType(CustomScrollView).first;
  final seen = <String>[];
  for (var i = 0; i < 40; i++) {
    for (final e in tiles.evaluate()) {
      seen.add((e.widget.key! as ValueKey<String>).value);
    }
    await tester.drag(scroll, const Offset(0, -600));
    await settle(tester);
  }
  final ids = seen.toSet();
  final pass = <String>[];
  for (final id in seen) {
    if (pass.isEmpty || pass.last != id) pass.add(id);
  }
  expect(
    pass.length,
    greaterThan(ids.length),
    reason: 'a tile seen again after scrolling past the end',
  );
  await app.dispose(tester);
}
