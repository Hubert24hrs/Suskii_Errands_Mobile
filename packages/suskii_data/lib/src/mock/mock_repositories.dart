import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';

import '../media_object_names.dart';
import '../meet_conversation_pages.dart';
import 'fixtures.dart';
import 'fixtures_meet.dart';
import 'mock_behavior.dart';
import 'mock_subscription_store.dart';
import 'server_sim.dart';

part 'mock_meet_repositories.dart';
part 'mock_meet_explore.dart';
part 'mock_meet_subscription.dart';

/// Mock record ids. The millisecond clock alone is not unique: two records
/// minted in the same millisecond collide, and because these ids key the
/// in-memory maps, a collision silently overwrites the earlier record. The
/// sequence makes them unique without changing the readable `prefix-…` shape.
int _mockIdSeq = 0;

/// Metres to the server's display distance: half-kilometre steps, never
/// below 0.5 (`rank_offers.distance_km`).
double _halfKm(int metres) {
  final halves = (metres / 500).round();
  return (halves < 1 ? 1 : halves) * 0.5;
}

String _mockId(String prefix) =>
    '$prefix-${DateTime.now().millisecondsSinceEpoch}-${++_mockIdSeq}';

/// Base class wiring the shared behavior gate (latency/offline/failure).
abstract class _MockRepo {
  _MockRepo(this.db, this.behavior);

  final MockDatabase db;
  final MockBehavior behavior;

  Future<void> gate() => behavior.gate();

  /// Mirrors the backend's idempotency layer (spike S-10,
  /// `private.idempotency_claim`): a key belongs to one user and names one
  /// operation. The same key again for the same operation with the SAME
  /// payload replays the first result without re-executing the side effect;
  /// the same key with a different payload, or for a different operation, is
  /// refused with ERR_IDEMPOTENCY_KEY_REUSED. Only successes are stored — a
  /// failed intent may be retried with the same key. The store is the
  /// database's, so it spans repositories as the server's does.
  Future<T> idempotent<T extends Object>(
    String operation,
    String key,
    Future<T> Function() run, {
    String argsHash = '',
  }) async {
    final answer = await _once(operation, key, run, argsHash);
    if (behavior.answersLost) throw const AppError(ErrorCodes.network);
    return answer;
  }

  Future<T> _once<T extends Object>(
    String operation,
    String key,
    Future<T> Function() run,
    String argsHash,
  ) async {
    final storageKey = '${behavior.currentUserId}:$key';
    final cached = db.idempotentResults[storageKey];
    if (cached != null) {
      if (cached.$1 != operation || cached.$2 != argsHash) {
        throw const AppError(ErrorCodes.idempotencyKeyReused);
      }
      return cached.$3 as T;
    }
    final result = await run();
    db.idempotentResults[storageKey] = (operation, argsHash, result);
    if (behavior.loseNextAnswer) {
      behavior.loseNextAnswer = false;
      throw const AppError(ErrorCodes.network);
    }
    return result;
  }

  /// The simulated server clock: device time plus a configurable skew.
  /// TTLs (offers, requests, sessions) are always computed and evaluated
  /// against this, never raw device time.
  DateTime serverNow() => clock.now().toUtc().add(behavior.serverClockSkew);

  /// Per-category offer TTL (behavior override wins, else the category's
  /// `offerTtlSeconds`). Shared by the offer repo and the provider repo's
  /// submitOffer so both mint offers with identical expiry semantics.
  Duration offerTtlFor(String categoryId) =>
      behavior.offerTtlOverride ??
      Duration(
        seconds: db.categories
            .firstWhere(
              (ServiceCategory c) => c.id == categoryId,
              orElse: () => db.categories.last,
            )
            .offerTtlSeconds,
      );

  AppUser get currentUser {
    final user = db.users[behavior.currentUserId];
    if (user == null) throw const AppError(ErrorCodes.unauthenticated);
    return user;
  }
}

class MockBootstrapRepository extends _MockRepo implements BootstrapRepository {
  MockBootstrapRepository(super.db, super.behavior);

  @override
  Future<AppBootstrap> getBootstrap({String? countryCode}) async {
    await gate();
    final user = db.users[behavior.currentUserId];
    final pack =
        db.countryPacks[user?.countryCode ?? countryCode ?? 'NG'] ??
        db.countryPacks['NG']!;
    if (pack.status == CountryStatus.disabled) {
      throw const AppError(ErrorCodes.countryDisabled);
    }
    final asked = countryCode?.toUpperCase();
    final activeJob = db.requests.values
        .where(
          (JobRequest r) =>
              (r.customerId == user?.id || r.providerId == user?.id) &&
              r.status.needsAttention,
        )
        .firstOrNull;
    return AppBootstrap(
      user: user,
      countryPack: pack,
      featureFlags: <String, bool>{
        'aiConcierge': true,
        'voiceConcierge': true,
        'inAppCalls': true,
        'referrals': true,
        'scheduledErrands': true,
        // 'referrals' above and these are the flags the app reads
        // (apps/mobile feature_switches.dart).
        'concierge.text': true,
        'promos': true,
        'trip_share': true,
        'kyc.id_details': behavior.idDetailsAsked,
      },
      voiceLanguages: kMockVoiceLanguages,
      minSupportedAppVersion: '0.1.0',
      serverTime: serverNow(),
      accountDeletionScheduledFor: user == null
          ? null
          : db.deletionScheduled[user.id],
      // Whoever is signed in: this answers with the demo user, session or
      // not, and the server leaves it out for an account with a country.
      closedCountry: db.openCountries.contains(asked) ? null : asked,
      openCountries: List<String>.unmodifiable(db.openCountries),
      unreadNotifications: db.notifications
          .where((AppNotification n) => !n.read)
          .length,
      activeJobBanner: activeJob == null
          ? null
          : ActiveJobBanner(
              jobId: activeJob.id,
              status: activeJob.status,
              otherPartyName: activeJob.providerId == null
                  ? 'Suskii'
                  : db.providers[activeJob.providerId]?.displayName ??
                        'Provider',
              categoryLabelKey: db.categories
                  .firstWhere(
                    (ServiceCategory c) => c.id == activeJob.categoryId,
                    orElse: () => db.categories.last,
                  )
                  .labelKey,
              agreedPrice: activeJob.agreedPrice,
            ),
    );
  }

  @override
  Stream<AppNotification> watchNotifications() => db.notificationEvents.stream;
}

class MockAuthRepository extends _MockRepo implements AuthRepository {
  MockAuthRepository(super.db, super.behavior);

  final StreamController<AuthState> _controller =
      StreamController<AuthState>.broadcast();
  AuthState _state = const AuthState(status: AuthStatus.signedOut);

  @override
  Stream<AuthState> authStateChanges() async* {
    // Listening again reads the profile again, as the real repository does.
    final user = _state.user;
    yield user == null
        ? _state
        : AuthState(status: _state.status, user: db.users[user.id] ?? user);
    yield* _controller.stream;
  }

  @override
  Future<void> requestEmailOtp(
    String email, {
    String? countryCode,
    String? language,
  }) => gate();

  @override
  Future<AppUser> verifyEmailOtp(String email, String code) async {
    await gate();
    if (code.length != 6) {
      throw const AppError(ErrorCodes.otpInvalid);
    }
    final user = db.users[behavior.currentUserId]!;
    final updated = user.copyWith(email: user.email ?? email);
    db.users[user.id] = updated;
    _state = AuthState(status: AuthStatus.signedIn, user: updated);
    _controller.add(_state);
    return updated;
  }

  /// Passwords set in this session, by email. An email without one signs
  /// the demo user in with any password of 8 or more characters.
  final Map<String, String> _passwords = <String, String>{};
  String? _resetEmail;

  static bool _strong(String password) =>
      password.length >= 8 &&
      RegExp('[A-Za-z]').hasMatch(password) &&
      RegExp('[0-9]').hasMatch(password);

  AppUser _signInAs(String email) {
    final user = db.users[behavior.currentUserId]!;
    final updated = user.copyWith(email: user.email ?? email);
    db.users[user.id] = updated;
    _state = AuthState(status: AuthStatus.signedIn, user: updated);
    _controller.add(_state);
    return updated;
  }

  @override
  Future<AppUser> signInWithPassword(String email, String password) async {
    await gate();
    final key = email.trim().toLowerCase();
    final known = _passwords[key];
    if (password.length < 8 || (known != null && known != password)) {
      throw const AppError(ErrorCodes.invalidCredentials);
    }
    return _signInAs(key);
  }

  @override
  Future<void> signUpWithPassword(
    String email,
    String password, {
    String? countryCode,
    String? language,
  }) async {
    await gate();
    if (!_strong(password)) throw const AppError(ErrorCodes.weakPassword);
    _passwords.putIfAbsent(email.trim().toLowerCase(), () => password);
  }

  @override
  Future<AppUser> confirmSignUp(String email, String code) async {
    await gate();
    if (code.length != 6) throw const AppError(ErrorCodes.otpInvalid);
    return _signInAs(email.trim().toLowerCase());
  }

  @override
  Future<void> resendSignUpCode(String email) => gate();

  @override
  Future<void> requestPasswordReset(String email) => gate();

  @override
  Future<AppUser> verifyPasswordReset(String email, String code) async {
    await gate();
    if (code.length != 6) throw const AppError(ErrorCodes.otpInvalid);
    _resetEmail = email.trim().toLowerCase();
    return _signInAs(_resetEmail!);
  }

  @override
  Future<void> updatePassword(String newPassword) async {
    await gate();
    if (behavior.failNextPasswordUpdate) {
      behavior.failNextPasswordUpdate = false;
      throw const AppError(ErrorCodes.network);
    }
    if (!_strong(newPassword)) throw const AppError(ErrorCodes.weakPassword);
    final email = (_resetEmail ?? _state.user?.email)?.toLowerCase();
    if (email == null) return;
    if (_passwords[email] == newPassword) {
      throw const AppError(ErrorCodes.samePassword);
    }
    _passwords[email] = newPassword;
  }

  /// Any non-empty token signs the demo user in: the mock has no provider to
  /// verify it against. A profile without a country takes [countryCode].
  @override
  Future<AppUser> signInWithIdToken(
    SocialProvider provider, {
    required String idToken,
    String? accessToken,
    String? rawNonce,
    String? countryCode,
    String? language,
  }) async {
    await gate();
    if (idToken.isEmpty) throw const AppError(ErrorCodes.unauthenticated);
    var user = db.users[behavior.currentUserId]!;
    if (user.countryCode.isEmpty && countryCode != null) {
      user = user.copyWith(countryCode: countryCode.toUpperCase());
      db.users[user.id] = user;
    }
    _state = AuthState(status: AuthStatus.signedIn, user: user);
    _controller.add(_state);
    return user;
  }

  @override
  Future<void> signOut() async {
    await gate();
    _state = const AuthState(status: AuthStatus.signedOut);
    _controller.add(_state);
  }
}

class MockUserRepository extends _MockRepo implements UserRepository {
  MockUserRepository(super.db, super.behavior);

  final StreamController<AppUser> _controller =
      StreamController<AppUser>.broadcast();

  @override
  Future<AppUser> getProfile() async {
    await gate();
    return currentUser;
  }

  @override
  Stream<AppUser> watchProfile() async* {
    yield currentUser;
    yield* _controller.stream;
  }

  @override
  Future<UserMode> setActiveMode(
    UserMode mode, {
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('setActiveMode', idempotencyKey, () async {
      final user = currentUser;
      if (mode == UserMode.provider &&
          user.providerVerification != VerificationStatus.verified) {
        throw const AppError(ErrorCodes.providerNotVerified);
      }
      final updated = user.copyWith(activeMode: mode);
      db.users[user.id] = updated;
      _controller.add(updated);
      return mode;
    }, argsHash: '$mode');
  }

  @override
  Future<AppUser> updateDisplayName(String displayName) async {
    await gate();
    final name = displayName.trim();
    if (name.isEmpty || name.length > 80) {
      throw const AppError(ErrorCodes.invalidArgument);
    }
    final updated = currentUser.copyWith(displayName: name);
    db.users[updated.id] = updated;
    _controller.add(updated);
    return updated;
  }

  @override
  Future<AppUser> selectInitialRole(
    UserMode role, {
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('selectInitialRole', idempotencyKey, () async {
      final user = currentUser;
      // Answered once, like select_initial_role: a second answer is ignored.
      if (user.roleSelected) return user;
      final updated = user.copyWith(roleSelected: true, signupRole: role);
      db.users[user.id] = updated;
      _controller.add(updated);
      return updated;
    }, argsHash: '$role');
  }

  @override
  Future<ContactPhone> setContactPhone(
    String phoneE164, {
    required String idempotencyKey,
  }) async {
    await gate();
    final user = currentUser;
    final e164 = simulateContactPhoneInput(
      phoneE164,
      callingCode: _mockCallingCodes[user.countryCode],
    );
    if (e164 == null) throw const AppError(ErrorCodes.invalidArgument);
    // Keyed on the number, as the server's claim is on its blind index.
    return idempotent('setContactPhone', idempotencyKey, () async {
      final previous = db.contactPhones[user.id];
      final phone = ContactPhone(
        masked: simulateMaskPhone(e164),
        // A confirmation belongs to the number it confirmed.
        verified:
            previous != null &&
            previous.e164 == e164 &&
            previous.phone.verified,
        setAt: serverNow(),
      );
      db.contactPhones[user.id] = (e164: e164, phone: phone);
      final updated = currentUser.copyWith(hasContactPhone: true);
      db.users[user.id] = updated;
      _controller.add(updated);
      return phone;
    }, argsHash: e164);
  }

  @override
  Future<ContactPhone?> myContactPhone() async {
    await gate();
    return db.contactPhones[currentUser.id]?.phone;
  }

  @override
  Future<AppUser> changeCountry(
    String countryCode, {
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('changeCountry', idempotencyKey, () async {
      final code = countryCode.trim().toUpperCase();
      if (!db.openCountries.contains(code)) {
        throw const AppError(ErrorCodes.countryDisabled);
      }
      final user = currentUser;
      if (user.countryCode == code) return user;
      final busy = db.requests.values.any(
        (r) =>
            r.customerId == user.id &&
            r.status != JobStatus.draft &&
            !r.status.isTerminal,
      );
      if (busy) throw const AppError(ErrorCodes.countryChangeBlocked);
      final updated = user.copyWith(countryCode: code);
      db.users[user.id] = updated;
      _controller.add(updated);
      return updated;
    }, argsHash: countryCode);
  }

  @override
  Future<String?> countryAtPoint(double latitude, double longitude) async {
    await gate();
    // Rough boxes around the two launch countries; enough for the mock.
    String? country;
    if (latitude > -3 && latitude < -1 && longitude > 28.8 && longitude < 31) {
      country = 'RW';
    }
    if (latitude > 4 && latitude < 14 && longitude > 2.6 && longitude < 14.7) {
      country = 'NG';
    }
    // Like the server, which names only a country that is open.
    return db.openCountries.contains(country) ? country : null;
  }
}

/// `countries.calling_code` of the countries with a pack, as stored: no `+`.
const Map<String, String> _mockCallingCodes = <String, String>{
  'NG': '234',
  'KE': '254',
  'GH': '233',
  'ZA': '27',
  'UG': '256',
  'RW': '250',
  'CI': '225',
};

class MockRequestRepository extends _MockRepo implements RequestRepository {
  MockRequestRepository(super.db, super.behavior);

  @override
  Future<List<JobRequest>> getMyActiveJobs() async {
    await gate();
    return db.requests.values
        .where(
          (JobRequest r) =>
              r.customerId == currentUser.id && r.showsAmongActive(clock.now()),
        )
        .toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }

  @override
  Future<List<JobRequest>> getMyRequestHistory({
    String? cursor,
    int limit = 20,
  }) async {
    await gate();
    final history =
        db.requests.values
            .where(
              (JobRequest r) =>
                  r.customerId == currentUser.id &&
                  !r.showsAmongActive(clock.now()),
            )
            .toList()
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final start = cursor == null
        ? 0
        : history.indexWhere((JobRequest r) => r.id == cursor) + 1;
    return history.skip(start).take(limit).toList();
  }

  @override
  Stream<JobRequest> watchJob(String jobId) async* {
    final current = db.requests[jobId];
    if (current != null && _mayRead(current)) {
      yield current;
    } else {
      // Not thrown, which would end the stream.
      yield* Stream<JobRequest>.error(
        const AppError(ErrorCodes.requestNotFound),
      );
    }
    yield* db.jobEvents.stream.where(
      (JobRequest r) => r.id == jobId && _mayRead(r),
    );
  }

  /// A provider reads the request only once the customer has paid (R-05).
  bool _mayRead(JobRequest r) =>
      !r.status.awaitsPayment ||
      r.customerId == currentUser.id ||
      !r.isRunBy(currentUser.id);

  @override
  Future<JobRequest> createRequest(
    CreateRequestInput input, {
    required String idempotencyKey,
  }) async {
    await gate();
    // Asked again under its key nothing is done, but the errand is read back
    // as it is now.
    final written = await idempotent(
      'createRequest',
      idempotencyKey,
      () async {
        // As the server: a time that has passed, or is over 92 days ahead, is
        // refused.
        final ahead = input.scheduledAt?.difference(serverNow());
        if (ahead != null &&
            (ahead <= Duration.zero || ahead > const Duration(days: 92))) {
          throw const AppError(ErrorCodes.invalidArgument);
        }
        final user = currentUser;
        // Drafts are free: unverified customers may create them (and use the
        // concierge). Verification gates publishRequest, not create.
        final id = _mockId('req');
        final request = JobRequest(
          id: id,
          customerId: user.id,
          categoryId: input.categoryId,
          isCustomCategory: input.isCustomCategory,
          description: input.description,
          mediaPaths: input.mediaPaths,
          pickup: input.pickup,
          destination: input.destination,
          urgency: input.urgency,
          status: JobStatus.draft,
          createdAt: serverNow(),
          scheduledAt: input.scheduledAt,
          preferredPrice: input.preferredPrice,
          itemFloat: input.itemFloat,
          declaredValue: input.declaredValue,
        );
        db.requests[id] = request;
        db.jobEvents.add(request);
        return id;
      },
      argsHash:
          '${input.categoryId}|${input.isCustomCategory}'
          '|${input.customCategoryLabel}|${input.description}'
          '|${input.mediaPaths.join(',')}'
          '|${input.pickup.label}|${input.pickup.landmarkNote}'
          '|${input.destination?.label}|${input.destination?.landmarkNote}'
          '|${input.scheduledAt?.toIso8601String()}|${input.urgency}'
          '|${input.preferredPrice?.minorUnits} '
          '${input.preferredPrice?.currencyCode}'
          '|${input.itemFloat?.minorUnits} ${input.itemFloat?.currencyCode}'
          '|${input.declaredValue?.minorUnits} '
          '${input.declaredValue?.currencyCode}',
    );
    return db.requests[written]!;
  }

  @override
  Future<JobRequest> publishRequest(
    String jobId, {
    required String idempotencyKey,
  }) async {
    await gate();
    await idempotent('publishRequest:$jobId', idempotencyKey, () async {
      final user = currentUser;
      final request = db.requests[jobId];
      if (request == null || request.customerId != user.id) {
        throw const AppError(ErrorCodes.requestNotFound);
      }
      if (request.status != JobStatus.draft) {
        throw const AppError(ErrorCodes.invalidState);
      }
      if (behavior.customerVerificationRequired &&
          user.customerVerification != VerificationStatus.verified) {
        throw const AppError(ErrorCodes.verificationRequired);
      }
      final updated = request.copyWith(
        status: JobStatus.published,
        expiresAt: serverNow().add(const Duration(hours: 4)),
      );
      db.requests[jobId] = updated;
      db.jobEvents.add(updated);
      return jobId;
    });
    return db.requests[jobId]!;
  }

  @override
  Future<RequestBusinessDetails?> getRequestBusinessDetails(
    String jobId,
  ) async {
    await gate();
    final details = db.requestBusinessDetails[jobId];
    if (details == null) return null;
    return details.copyWith(
      organizationName: db.organizations[details.organizationId]?.name,
    );
  }

  @override
  Future<void> setRequestBusinessDetails(
    String jobId,
    RequestBusinessDetails details, {
    required String idempotencyKey,
  }) async {
    await gate();
    await idempotent('requestBusiness:$jobId', idempotencyKey, () async {
      final user = currentUser;
      final request = db.requests[jobId];
      if (request == null || request.customerId != user.id) {
        throw const AppError(ErrorCodes.requestNotFound);
      }
      if (request.status != JobStatus.draft) {
        throw const AppError('ERR_ILLEGAL_TRANSITION');
      }
      final orgId = details.organizationId;
      if (orgId == null) {
        db.requestBusinessDetails.remove(jobId);
        return jobId;
      }
      if (!db.organizations.containsKey(orgId)) {
        throw const AppError('ERR_ORGANIZATION_NOT_FOUND');
      }
      final role = (db.orgMembers[orgId] ?? const <OrgMember>[])
          .where((OrgMember m) => m.userId == user.id)
          .firstOrNull
          ?.role;
      if (role != BusinessRole.owner && role != BusinessRole.dispatcher) {
        throw const AppError('ERR_ORG_ROLE_REQUIRED');
      }
      if (db.suspendedOrganizations.contains(orgId)) {
        throw const AppError('ERR_ORGANIZATION_SUSPENDED');
      }
      final phone = details.onsiteContactPhone?.replaceAll(
        RegExp('[^0-9+]'),
        '',
      );
      if ((details.poReference?.length ?? 0) > 60 ||
          (details.costCenter?.length ?? 0) > 60 ||
          (details.onsiteContactName?.length ?? 0) > 80 ||
          (phone != null &&
              phone.isNotEmpty &&
              !RegExp(r'^\+?[0-9]{7,15}$').hasMatch(phone))) {
        throw const AppError(ErrorCodes.invalidArgument);
      }
      db.requestBusinessDetails[jobId] = details;
      return jobId;
    }, argsHash: details.toString());
  }

  @override
  Future<JobRequest> cancelRequest(
    String jobId,
    String reasonKey, {
    required String idempotencyKey,
  }) async {
    await gate();
    await idempotent('cancelRequest:$jobId', idempotencyKey, () async {
      final request = db.requests[jobId];
      if (request == null || request.customerId != currentUser.id) {
        throw const AppError(ErrorCodes.requestNotFound);
      }
      // As `cancel_request`: not while a payment is open, and one that is only
      // replaced not once a provider has answered to it.
      final cancellable = <JobStatus>{
        JobStatus.draft,
        JobStatus.published,
        if (reasonKey != 'replaced') ...<JobStatus>[
          JobStatus.offersReceived,
          JobStatus.negotiating,
          JobStatus.agreed,
        ],
      };
      if (!cancellable.contains(request.status)) {
        throw const AppError(ErrorCodes.jobNotCancellable);
      }
      final updated = request.copyWith(status: JobStatus.cancelled);
      db.requests[jobId] = updated;
      db.jobEvents.add(updated);
      return jobId;
    }, argsHash: reasonKey);
    return db.requests[jobId]!;
  }
}

class MockOfferRepository extends _MockRepo implements OfferRepository {
  MockOfferRepository(super.db, super.behavior);

  final List<Timer> _timers = <Timer>[];

  int _maxRounds(String categoryId) => db.categories
      .firstWhere(
        (ServiceCategory c) => c.id == categoryId,
        orElse: () => db.categories.last,
      )
      .maxCounterRounds;

  @override
  Stream<List<Offer>> watchOffers(String requestId) {
    late StreamController<List<Offer>> controller;
    controller = StreamController<List<Offer>>(
      onListen: () {
        void emit() => controller.add(
          List<Offer>.unmodifiable(<Offer>[
            for (final o in db.offers[requestId] ?? const <Offer>[])
              o.copyWith(
                providerJobsCompleted:
                    db.providers[o.providerId]?.completedJobs,
                // The jobs stand in for the ratings, as in the ranking.
                providerRatingCount: db.providers[o.providerId]?.completedJobs,
              ),
          ]),
        );
        emit();
        final request = db.requests[requestId];
        // Simulated realtime: while the request is collecting offers, 2–3
        // incoming offers arrive staggered from fixture providers (varied
        // amounts, ratings, distances, ETAs).
        if (request != null &&
            (request.status == JobStatus.published ||
                request.status == JobStatus.negotiating ||
                request.status == JobStatus.offersReceived)) {
          final existing = db.offers[requestId] ?? const <Offer>[];
          final base = request.preferredPrice ?? const Money(400000, 'NGN');
          final candidates =
              <(String, String, double, TrustLevel, double, int, int)>[
                    (
                      'provider-ngozi',
                      'Ngozi Adeyemi',
                      4.9,
                      TrustLevel.elite,
                      1.05,
                      1500,
                      9,
                    ),
                    (
                      'provider-kwame',
                      'Kwame Asante',
                      4.6,
                      TrustLevel.verified,
                      0.92,
                      3100,
                      18,
                    ),
                    (
                      'provider-musa',
                      'Musa Bello',
                      4.7,
                      TrustLevel.verified,
                      1.18,
                      800,
                      6,
                    ),
                  ]
                  .where(
                    (c) => !existing.any((Offer o) => o.providerId == c.$1),
                  )
                  .toList();
          const delays = <Duration>[
            Duration(seconds: 5),
            Duration(seconds: 9),
            Duration(seconds: 13),
          ];
          for (var i = 0; i < candidates.length && i < delays.length; i++) {
            final c = candidates[i];
            _timers.add(
              Timer(delays[i], () {
                final current = db.requests[requestId];
                if (current == null ||
                    !(current.status == JobStatus.published ||
                        current.status == JobStatus.negotiating ||
                        current.status == JobStatus.offersReceived)) {
                  return;
                }
                final amount = Money(
                  (base.minorUnits * c.$5).round(),
                  base.currencyCode,
                );
                final offer = Offer(
                  id: 'offer-live-${DateTime.now().millisecondsSinceEpoch}-$i',
                  requestId: requestId,
                  providerId: c.$1,
                  providerName: c.$2,
                  providerRating: c.$3,
                  providerTrustLevel: c.$4,
                  providerVerified:
                      db.providers[c.$1]?.verificationStatus ==
                      VerificationStatus.verified,
                  amount: amount,
                  status: OfferStatus.pending,
                  round: 1,
                  createdAt: serverNow(),
                  message: 'I can start immediately.',
                  distanceMeters: c.$6,
                  etaMinutes: c.$7,
                  payoutEstimate: simulateQuote(
                    amount,
                    estimatedGatewayFee: Money(
                      roundHalfEven(amount.minorUnits * 15, 1000),
                      amount.currencyCode,
                    ),
                  ),
                  expiresAt: serverNow().add(offerTtlFor(current.categoryId)),
                );
                db.offers.putIfAbsent(requestId, () => <Offer>[]).add(offer);
                db.offerEvents.add(offer);
                // State machine: first offer moves PUBLISHED → OFFERS_RECEIVED.
                if (current.status == JobStatus.published) {
                  final updated = current.copyWith(
                    status: JobStatus.offersReceived,
                  );
                  db.requests[requestId] = updated;
                  db.jobEvents.add(updated);
                }
                emit();
              }),
            );
          }
        }
        // TTL worker: pending offers past expiresAt (server clock) flip to
        // expired; a countered row is history and stays as it is. Expiry has no client entry point — this plays the
        // scheduled worker.
        _timers.add(
          Timer.periodic(const Duration(milliseconds: 500), (_) {
            final list = db.offers[requestId];
            if (list == null) return;
            var changed = false;
            for (var i = 0; i < list.length; i++) {
              final o = list[i];
              if (o.status == OfferStatus.pending &&
                  o.expiresAt != null &&
                  o.expiresAt!.isBefore(serverNow())) {
                list[i] = o.copyWith(status: OfferStatus.expired);
                db.offerEvents.add(list[i]);
                changed = true;
              }
            }
            if (changed) emit();
          }),
        );
      },
      onCancel: () {
        for (final t in _timers) {
          t.cancel();
        }
        _timers.clear();
        unawaited(controller.close());
      },
    );
    return controller.stream;
  }

  @override
  Future<List<RankedOffer>> getRankedOffers(String requestId) async {
    await gate();
    final request = db.requests[requestId];
    // Same answer the wire gives for somebody else's request: their offers
    // are not admitted to exist.
    if (request == null || request.customerId != currentUser.id) {
      throw const AppError(ErrorCodes.requestNotFound);
    }
    // One row per thread: a countered row has been answered by a newer one.
    final live = (db.offers[requestId] ?? const <Offer>[])
        .where((Offer o) => o.status == OfferStatus.pending)
        .toList();
    if (live.isEmpty) return const <RankedOffer>[];
    final minMinor = live
        .map((Offer o) => o.amount.minorUnits)
        .reduce((int a, int b) => a < b ? a : b);
    // Server-style deterministic stand-in: half the weight is the price
    // relative to the offers on the table, the rest reputation; an unrated
    // provider scores a neutral 0.6 rather than zero.
    final ranked = <RankedOffer>[
      for (final o in live)
        () {
          final profile = db.providers[o.providerId];
          final ratingAvg = profile?.rating ?? o.providerRating;
          // The fixtures carry no separate rating count — the provider's
          // completed-jobs count stands in for it.
          final ratingCount = profile?.completedJobs ?? 0;
          final isNew = ratingCount == 0;
          final priceScore = minMinor / o.amount.minorUnits;
          final reputation = isNew ? 0.6 : ratingAvg / 5;
          return RankedOffer(
            offerId: o.id,
            providerId: o.providerId,
            displayName: o.providerName,
            amount: o.amount,
            score: 0.5 * priceScore + 0.5 * reputation,
            ratingAvg: ratingAvg,
            ratingCount: ratingCount,
            completionRate: profile == null ? 0 : 1 - profile.cancellationRate,
            factors: RankedOfferFactors(
              cheapest: o.amount.minorUnits == minMinor,
              newProvider: isNew,
              offersCompared: live.length,
            ),
            // The offer's own distance when the fixture has one, else a
            // stable stand-in, in the server's half-kilometre steps.
            distanceKm: _halfKm(
              o.distanceMeters ?? 800 + (o.providerId.hashCode.abs() % 7000),
            ),
          );
        }(),
    ];
    // Server order: score desc; ties broken for the veteran, then the
    // cheaper offer, so the order is fully deterministic.
    ranked.sort((RankedOffer a, RankedOffer b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      final byRating = b.ratingAvg.compareTo(a.ratingAvg);
      if (byRating != 0) return byRating;
      return a.amount.minorUnits.compareTo(b.amount.minorUnits);
    });
    return List<RankedOffer>.unmodifiable(ranked);
  }

  @override
  Future<Offer> acceptOffer(
    String offerId, {
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('acceptOffer:$offerId', idempotencyKey, () async {
      final (requestId, index, offer) = _find(offerId);
      _checkAnswerable(offer);
      // One transaction: accept this offer, expire all siblings, agree the job.
      final list = db.offers[requestId]!;
      final accepted = offer.copyWith(status: OfferStatus.accepted);
      list[index] = accepted;
      for (var i = 0; i < list.length; i++) {
        if (i != index && list[i].status == OfferStatus.pending) {
          list[i] = list[i].copyWith(status: OfferStatus.expired);
        }
      }
      final request = db.requests[requestId]!;
      final updated = request.copyWith(
        status: JobStatus.agreed,
        agreedPrice: accepted.amount,
        agreedBreakdown: simulateQuote(accepted.amount),
        providerId: accepted.providerId,
      );
      db.requests[requestId] = updated;
      db.jobEvents.add(updated);
      db.offerEvents.add(accepted);
      return accepted;
    });
  }

  @override
  Future<Offer> declineOffer(
    String offerId, {
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('declineOffer:$offerId', idempotencyKey, () async {
      final (requestId, index, offer) = _find(offerId);
      _checkAnswerable(offer);
      final declined = offer.copyWith(status: OfferStatus.declined);
      db.offers[requestId]![index] = declined;
      db.offerEvents.add(declined);
      return declined;
    });
  }

  @override
  Future<Offer> withdrawOffer(
    String offerId, {
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('withdrawOffer:$offerId', idempotencyKey, () async {
      final (requestId, index, offer) = _find(offerId);
      // Only the author may withdraw a row, and only while it is pending.
      if (_callerSide(offer) != offer.authorSide) {
        throw const AppError(ErrorCodes.offerNotYourTurn);
      }
      if (offer.status != OfferStatus.pending) {
        throw const AppError(ErrorCodes.offerNotActive);
      }
      final withdrawn = offer.copyWith(status: OfferStatus.withdrawn);
      db.offers[requestId]![index] = withdrawn;
      db.offerEvents.add(withdrawn);
      return withdrawn;
    });
  }

  @override
  Future<bool> releasePick(
    String requestId, {
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('releasePick:$requestId', idempotencyKey, () async {
      final offers = db.offers[requestId] ?? <Offer>[];
      var released = false;
      for (var i = 0; i < offers.length; i++) {
        final offer = offers[i];
        if (offer.status == OfferStatus.pending &&
            offer.authorSide == UserMode.customer) {
          offers[i] = offer.copyWith(status: OfferStatus.withdrawn);
          db.offerEvents.add(offers[i]);
          released = true;
        }
      }
      return released;
    });
  }

  @override
  Future<Offer> counterOffer({
    required String offerId,
    required Money amount,
    required String idempotencyKey,
    String? message,
  }) async {
    await gate();
    return idempotent(
      'counterOffer:$offerId',
      idempotencyKey,
      () async {
        final (requestId, index, offer) = _find(offerId);
        _checkAnswerable(offer);
        if (db.areBlocked(
          db.requests[requestId]!.customerId,
          offer.providerId,
        )) {
          throw const AppError('ERR_BLOCKED');
        }
        final categoryId = db.requests[requestId]!.categoryId;
        if (offer.round >= _maxRounds(categoryId)) {
          throw const AppError(ErrorCodes.offerRoundsExhausted);
        }
        // The server model (counter_offer): the answered row is marked
        // `countered` and keeps its amount; the counter is a NEW pending row
        // authored by the countering side, one round higher. The TTL restarts
        // so the other side has time to answer.
        final list = db.offers[requestId]!;
        final answered = offer.copyWith(status: OfferStatus.countered);
        list[index] = answered;
        final counter = offer.copyWith(
          id: '${offer.id}-r${offer.round + 1}',
          status: OfferStatus.pending,
          authorSide: _callerSide(offer),
          amount: amount,
          message: message,
          round: offer.round + 1,
          createdAt: serverNow(),
          expiresAt: serverNow().add(offerTtlFor(categoryId)),
        );
        list.add(counter);
        db.offerEvents
          ..add(answered)
          ..add(counter);
        return counter;
      },
      argsHash:
          '${amount.minorUnits} ${amount.currencyCode}'
          '|${message ?? ''}',
    );
  }

  /// The side the signed-in user plays on this offer's thread.
  UserMode _callerSide(Offer offer) => offer.providerId == currentUser.id
      ? UserMode.provider
      : UserMode.customer;

  /// Accept, counter and decline answer the other side's pending row, as the
  /// server's turn rule does (ERR_OFFER_NOT_YOUR_TURN before status checks).
  void _checkAnswerable(Offer offer) {
    if (_callerSide(offer) == offer.authorSide) {
      throw const AppError(ErrorCodes.offerNotYourTurn);
    }
    if (offer.status == OfferStatus.expired ||
        (offer.expiresAt != null && offer.expiresAt!.isBefore(serverNow()))) {
      throw const AppError(ErrorCodes.offerExpired);
    }
    if (offer.status != OfferStatus.pending) {
      throw const AppError(ErrorCodes.offerNotActive);
    }
  }

  (String, int, Offer) _find(String offerId) {
    for (final entry in db.offers.entries) {
      final index = entry.value.indexWhere((Offer o) => o.id == offerId);
      if (index >= 0) return (entry.key, index, entry.value[index]);
    }
    throw const AppError(ErrorCodes.unknown);
  }
}

class MockProviderRepository extends _MockRepo implements ProviderRepository {
  MockProviderRepository(super.db, super.behavior);

  bool _online = false;

  /// The real feed is country- and city-scoped server-side (Phase 3
  /// matching); the mock keeps one country per signed-in provider by matching
  /// the requesting customer's country.
  bool _inProviderCountry(JobRequest r) =>
      db.users[r.customerId]?.countryCode == currentUser.countryCode;

  @override
  Future<ProviderHomeSummary> getHomeSummary() async {
    await gate();
    final user = currentUser;
    return ProviderHomeSummary(
      online: _online,
      verificationStatus: user.providerVerification,
      todayEarnings: const Money(1260000, 'NGN'),
      completedToday: 3,
      nearbyOpenRequests: db.requests.values
          .where(
            (JobRequest r) =>
                r.status == JobStatus.published && _inProviderCountry(r),
          )
          .length,
      documentWarnings: const <DocumentExpiryWarning>[
        DocumentExpiryWarning(
          documentTypeKey: 'docPoliceClearance',
          daysRemaining: 14,
        ),
      ],
    );
  }

  /// A request as `provider_feed` hands it out before the payment: points
  /// rounded to about a kilometre, no names of places, and not whose it is.
  JobRequest _asFeedCard(JobRequest r) {
    double rounded(double degrees) => (degrees * 100).round() / 100;
    PlaceRef area(PlaceRef place) => PlaceRef(
      label: '',
      point: switch (place.point) {
        final GeoPoint at => GeoPoint(
          latitude: rounded(at.latitude),
          longitude: rounded(at.longitude),
        ),
        null => null,
      },
    );
    return r.copyWith(
      customerId: '',
      pickup: area(r.pickup),
      destination: switch (r.destination) {
        final PlaceRef to => area(to),
        null => null,
      },
    );
  }

  @override
  Stream<List<JobRequest>> watchNearbyRequests() {
    late StreamController<List<JobRequest>> controller;
    Timer? timer;
    controller = StreamController<List<JobRequest>>(
      onListen: () {
        List<JobRequest> snapshot() => db.requests.values
            .where(
              (JobRequest r) =>
                  r.status == JobStatus.published &&
                  _inProviderCountry(r) &&
                  !db.areBlocked(r.customerId, currentUser.id),
            )
            .map(_asFeedCard)
            .toList();
        controller.add(snapshot());
        // Simulated realtime: a new nearby request appears periodically, in
        // the provider's own country/currency like the server-side feed.
        timer = Timer.periodic(const Duration(seconds: 25), (_) {
          final user = currentUser;
          final pack = db.countryPacks[user.countryCode];
          final currency = pack?.currencyCode ?? 'NGN';
          final city = pack != null && pack.launchCities.isNotEmpty
              ? pack.launchCities.first
              : 'downtown';
          final customer = db.users.values.firstWhere(
            (AppUser u) => u.countryCode == user.countryCode,
            orElse: () => db.users['user-chidi']!,
          );
          final id = _mockId('req-live');
          final request = JobRequest(
            id: id,
            customerId: customer.id,
            categoryId: 'errands_delivery',
            isCustomCategory: false,
            description: 'Pick up a cake from a bakery in $city.',
            mediaPaths: const <String>[],
            pickup: PlaceRef(
              label: 'Bakery, $city',
              point: const GeoPoint(latitude: 6.4281, longitude: 3.4219),
            ),
            urgency: Urgency.standard,
            status: JobStatus.published,
            createdAt: clock.now(),
            preferredPrice: Money(300000, currency),
          );
          db.requests[id] = request;
          db.jobEvents.add(request);
          controller.add(snapshot());
        });
      },
      onCancel: () {
        timer?.cancel();
        unawaited(controller.close());
      },
    );
    return controller.stream;
  }

  List<Offer> _myOffers() => List<Offer>.unmodifiable(
    db.offers.values
        .expand((List<Offer> l) => l)
        .where((Offer o) => o.providerId == currentUser.id)
        .toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt)),
  );

  @override
  Stream<List<Offer>> watchMyOffers() {
    late StreamController<List<Offer>> controller;
    StreamSubscription<Offer>? offerEvents;
    controller = StreamController<List<Offer>>(
      onListen: () {
        controller.add(_myOffers());
        offerEvents = db.offerEvents.stream.listen(
          (_) => controller.add(_myOffers()),
        );
      },
      onCancel: () {
        unawaited(offerEvents?.cancel());
        unawaited(controller.close());
      },
    );
    return controller.stream;
  }

  @override
  Future<List<OfferRequest>> getMyOfferRequests() async {
    await gate();
    final me = currentUser.id;
    final offers =
        db.offers.values
            .expand((list) => list)
            .where((o) => o.providerId == me)
            .toList()
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return <OfferRequest>[
      for (final requestId in <String>{for (final o in offers) o.requestId})
        if (db.requests[requestId] case final JobRequest r
            when r.providerId == me || !db.areBlocked(r.customerId, me))
          _errandOf(r),
    ];
  }

  /// A row of `my_offer_requests`: the errand as the feed told it, while it is
  /// in the feed and to the provider who was chosen. To the others it is the
  /// service they offered on, and closed.
  OfferRequest _errandOf(JobRequest r) {
    final told =
        const <JobStatus>{
          JobStatus.published,
          JobStatus.offersReceived,
          JobStatus.negotiating,
        }.contains(r.status) ||
        r.isRunBy(currentUser.id);
    return OfferRequest(
      threadId: '${r.id}:${currentUser.id}',
      requestId: r.id,
      categoryId: r.categoryId,
      isCustomCategory: r.isCustomCategory,
      description: told ? r.description : null,
      urgency: r.urgency,
      status: told ? r.status : JobStatus.closed,
      hasDestination: told && r.destination != null,
      area: told ? _asFeedCard(r).pickup.point : null,
      scheduledAt: told ? r.scheduledAt : null,
      itemFloat: told ? r.itemFloat : null,
    );
  }

  List<JobRequest> _myActiveJobs() =>
      db.requests.values
          .where(
            (JobRequest r) =>
                r.isRunBy(currentUser.id) && r.showsAmongActive(clock.now()),
          )
          .map(
            (JobRequest r) => r.status.awaitsPayment
                ? _errandOf(r).asUnpaidJob(
                    providerId: currentUser.id,
                    createdAt: r.createdAt,
                    agreedPrice: r.agreedPrice,
                  )
                : r,
          )
          .toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

  @override
  Stream<List<JobRequest>> watchMyJobs() {
    late StreamController<List<JobRequest>> controller;
    StreamSubscription<JobRequest>? jobEvents;
    controller = StreamController<List<JobRequest>>(
      onListen: () {
        void emit() => controller.add(List.unmodifiable(_myActiveJobs()));
        emit();
        jobEvents = db.jobEvents.stream.listen((_) => emit());
      },
      onCancel: () {
        unawaited(jobEvents?.cancel());
        unawaited(controller.close());
      },
    );
    return controller.stream;
  }

  @override
  Future<List<JobRequest>> getMyJobsHistory({
    String? cursor,
    int limit = 20,
  }) async {
    await gate();
    final history =
        db.requests.values
            .where(
              (JobRequest r) =>
                  r.isRunBy(currentUser.id) && !r.showsAmongActive(clock.now()),
            )
            .toList()
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final start = cursor == null
        ? 0
        : history.indexWhere((JobRequest r) => r.id == cursor) + 1;
    return history.skip(start).take(limit).toList();
  }

  @override
  Future<Offer> submitOffer({
    required String requestId,
    required Money amount,
    required String idempotencyKey,
    String? message,
  }) async {
    await gate();
    return idempotent(
      'submitOffer:$requestId',
      idempotencyKey,
      () async {
        final request = db.requests[requestId];
        if (request == null) throw const AppError(ErrorCodes.unknown);
        if (request.customerId == currentUser.id) {
          throw const AppError(ErrorCodes.selfDealingBlocked);
        }
        if (db.areBlocked(request.customerId, currentUser.id)) {
          throw const AppError('ERR_BLOCKED');
        }
        final user = currentUser;
        final now = serverNow();
        final offer = Offer(
          id: _mockId('offer'),
          requestId: requestId,
          providerId: user.id,
          providerName: user.displayName,
          providerRating: 4.5,
          providerTrustLevel: user.trustLevel,
          providerVerified:
              user.providerVerification == VerificationStatus.verified,
          amount: amount,
          status: OfferStatus.pending,
          round: 1,
          createdAt: now,
          message: message,
          payoutEstimate: simulateQuote(amount),
          // Server clock + the request's own category TTL — never a
          // hardcoded device-side duration.
          expiresAt: now.add(offerTtlFor(request.categoryId)),
        );
        db.offers.putIfAbsent(requestId, () => <Offer>[]).add(offer);
        db.offerEvents.add(offer);
        return offer;
      },
      argsHash:
          '${amount.minorUnits} ${amount.currencyCode}'
          '|${message ?? ''}',
    );
  }

  @override
  Future<bool> setOnline(bool online, {required String idempotencyKey}) async {
    await gate();
    return idempotent('setOnline', idempotencyKey, () async {
      final user = currentUser;
      if (online) {
        if (user.providerVerification != VerificationStatus.verified) {
          throw const AppError(ErrorCodes.providerNotVerified);
        }
        if (db.providerBusyRuleEnabled) {
          final busy = db.requests.values.any(
            (JobRequest r) =>
                r.customerId == user.id &&
                (r.status == JobStatus.paymentPending ||
                    r.status == JobStatus.disputed),
          );
          if (busy) throw const AppError(ErrorCodes.providerBusyAsCustomer);
        }
      }
      _online = online;
      return online;
    }, argsHash: '$online');
  }
}

class MockJobProgressRepository extends _MockRepo
    implements JobProgressRepository {
  MockJobProgressRepository(super.db, super.behavior);

  /// Provider-settable targets (server: `set_job_status` accepts en_route,
  /// arrived, completed_by_provider only — in_progress is reached through the
  /// pickup PIN, never set directly).
  static const Map<JobStatus, Set<JobStatus>> _allowed =
      <JobStatus, Set<JobStatus>>{
        JobStatus.assigned: <JobStatus>{JobStatus.enRoute},
        JobStatus.enRoute: <JobStatus>{JobStatus.arrived},
        JobStatus.inProgress: <JobStatus>{JobStatus.completedByProvider},
      };

  @override
  Future<JobRequest> requestStatusChange(
    String jobId,
    JobStatus target, {
    required String idempotencyKey,
    GeoPoint? location,
    String? reasonCode,
  }) async {
    await gate();
    return idempotent('requestStatusChange:$jobId', idempotencyKey, () async {
      final request = db.requests[jobId];
      if (request == null) throw const AppError(ErrorCodes.unknown);
      // Mirrors set_job_status: arrival needs a position inside the pickup
      // geofence (150 m, the server's default) or a manual reason.
      if (target == JobStatus.arrived && reasonCode == null) {
        final pickup = request.pickup.point;
        final near =
            location != null &&
            (pickup == null || _metersBetween(pickup, location) <= 150);
        if (!near) throw const AppError(ErrorCodes.notAtPickup);
      }
      final allowedTargets = _allowed[request.status] ?? const <JobStatus>{};
      if (!allowedTargets.contains(target)) {
        throw const AppError(ErrorCodes.permissionDenied);
      }
      if (target == JobStatus.completedByProvider) {
        _requireCompletionProofs(request);
      }
      final updated = request.copyWith(status: target);
      db.requests[jobId] = updated;
      // `jobs.completed_at`: the goods receipt's auto-approval clock.
      final goods = _itemFloatOf(db, updated);
      if (target == JobStatus.completedByProvider && goods != null) {
        db.itemFloats[jobId] = goods.copyWith(completedAt: serverNow());
        db.itemFloatEvents.add(jobId);
      }
      db.jobEvents.add(updated);
      return updated;
    }, argsHash: '$target');
  }

  /// Mirrors `get_job_earnings`: the people who run the job see the price,
  /// the commission and the net; anybody else, the customer included, nothing.
  @override
  Future<PriceBreakdown?> getJobEarnings(String jobId) async {
    await gate();
    final job = db.requests[jobId];
    final agreed = job?.agreedPrice;
    if (job == null || agreed == null || !job.isRunBy(currentUser.id)) {
      return null;
    }
    return job.agreedBreakdown ?? simulateQuote(agreed);
  }

  /// Completion gate (spec: job_lifecycle.proof, mirrors the backend's
  /// `submit_proof` rules): every proof kind the category requires must have
  /// enough submissions, and a job with a destination needs its delivery PIN
  /// verified. Anything missing raises ERR_PROOF_REQUIRED.
  void _requireCompletionProofs(JobRequest request) {
    final requirements = db.categories
        .firstWhere(
          (ServiceCategory c) => c.id == request.categoryId,
          orElse: () => db.categories.last,
        )
        .proofRequirements;
    final submitted = db.proofs[request.id] ?? const <Proof>[];
    final missing = <String>[];
    requirements.forEach((String kind, int requiredCount) {
      final have = submitted
          .where((Proof p) => _proofKindWire(p.kind) == kind)
          .length;
      if (have < requiredCount) missing.add(kind);
    });
    if (request.destination != null &&
        !_verifiedPins.contains('${request.id}:delivery')) {
      missing.add('delivery_pin');
    }
    if (missing.isNotEmpty) {
      throw AppError(ErrorCodes.proofRequired, details: missing);
    }
    // `requests_require_float_receipt`: the provider says what the goods
    // cost before saying the job is done. An open or paid top-up carries its
    // own receipt.
    final goods = _itemFloatOf(db, request);
    final topUp = goods?.topUp;
    if (goods != null &&
        !goods.receiptFiled &&
        !(topUp != null &&
            (topUp.isOpen || topUp.status == FloatTopUpStatus.paid))) {
      throw const AppError(ErrorCodes.proofRequired, details: 'float_receipt');
    }
  }

  /// ProofKind → wire value without depending on generated JSON helpers.
  static String _proofKindWire(ProofKind kind) => switch (kind) {
    ProofKind.photo => 'photo',
    ProofKind.receipt => 'receipt',
    ProofKind.signature => 'signature',
  };

  @override
  Future<Proof> submitProof({
    required String jobId,
    required ProofKind kind,
    required String storagePath,
    required String idempotencyKey,
    DateTime? capturedAt,
    double? lat,
    double? lng,
  }) async {
    await gate();
    return idempotent('submitProof:$jobId', idempotencyKey, () async {
      final request = db.requests[jobId];
      if (request == null) throw const AppError(ErrorCodes.unknown);
      if (!request.isRunBy(currentUser.id)) {
        throw const AppError(ErrorCodes.permissionDenied);
      }
      if (request.status != JobStatus.inProgress &&
          request.status != JobStatus.completedByProvider) {
        throw const AppError(ErrorCodes.invalidState);
      }
      // Storage objects are namespaced per job; the server signs uploads
      // only into the job's own prefix.
      if (!storagePath.startsWith('$jobId/')) {
        throw const AppError(ErrorCodes.permissionDenied);
      }
      final proof = Proof(
        id: _mockId('proof'),
        jobId: jobId,
        providerId: currentUser.id,
        kind: kind,
        storagePath: storagePath,
        createdAt: serverNow(),
        capturedAt: capturedAt,
        lat: lat,
        lng: lng,
      );
      db.proofs.putIfAbsent(jobId, () => <Proof>[]).add(proof);
      return proof;
    }, argsHash: '${_proofKindWire(kind)}|$storagePath');
  }

  @override
  Future<List<Proof>> getProofs(String jobId) async {
    await gate();
    final request = db.requests[jobId];
    if (request == null) throw const AppError(ErrorCodes.unknown);
    final me = currentUser.id;
    if (request.customerId != me && !request.isRunBy(me)) {
      throw const AppError(ErrorCodes.permissionDenied);
    }
    return List.unmodifiable(db.proofs[jobId] ?? const <Proof>[]);
  }

  @override
  Future<JobRequest> confirmCompletion(
    String jobId, {
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('confirmCompletion:$jobId', idempotencyKey, () async {
      final request = db.requests[jobId];
      if (request == null) throw const AppError(ErrorCodes.unknown);
      if (request.status != JobStatus.completedByProvider) {
        throw const AppError(ErrorCodes.permissionDenied);
      }
      final updated = request.copyWith(
        status: JobStatus.confirmed,
        finishedAt: clock.now(),
      );
      db.requests[jobId] = updated;
      db.jobEvents.add(updated);
      return updated;
    });
  }

  /// PIN attempt counters, keyed '$jobId:<kind>' — pickup and delivery are
  /// two different PINs with two different limits (mirrors verify_pin).
  final Map<String, int> _pinAttempts = <String, int>{};

  /// '$jobId:<kind>' entries whose PIN verified. The completion gate checks
  /// the delivery entry for jobs with a destination (delivery PIN gate).
  final Set<String> _verifiedPins = <String>{};

  @override
  Future<String> revealHandoverPin(
    String jobId, {
    required HandoverPinKind kind,
  }) async {
    await gate();
    final request = db.requests[jobId];
    if (request == null) throw const AppError(ErrorCodes.unknown);
    // As `private.issue_pin`: a new PIN, and all the tries back.
    _pinAttempts.remove('$jobId:${kind.name}');
    // The mock's known PIN for both kinds (mirrors verifyHandoverPin).
    return '428135';
  }

  @override
  Future<PinVerificationResult> verifyHandoverPin(
    String jobId,
    String pin, {
    required HandoverPinKind kind,
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent(
      'verifyHandoverPin:$jobId:${kind.name}',
      idempotencyKey,
      () async {
        final scope = '$jobId:${kind.name}';
        final attempts = _pinAttempts[scope] ?? 0;
        // Terminal: the attempt limit is its own error, not a denial.
        if (attempts >= 5) {
          throw const AppError(ErrorCodes.pinAttemptsExceeded);
        }
        final request = db.requests[jobId];
        if (request == null) throw const AppError(ErrorCodes.unknown);
        // A wrong PIN spends an attempt; replaying the same intent key does
        // not.
        final ok = pin == '428135';
        if (ok) {
          _verifiedPins.add(scope);
        } else {
          _pinAttempts[scope] = attempts + 1;
        }
        var status = request.status;
        if (ok &&
            kind == HandoverPinKind.pickup &&
            request.status == JobStatus.arrived) {
          // The pickup PIN is what starts the work (job lifecycle transition
          // 14): arrived → in_progress happens inside verify_pin; it is not a
          // settable target of requestStatusChange.
          final updated = request.copyWith(status: JobStatus.inProgress);
          db.requests[jobId] = updated;
          db.jobEvents.add(updated);
          status = JobStatus.inProgress;
        }
        return PinVerificationResult(
          verified: ok,
          status: status,
          attemptsRemaining: 5 - (ok ? attempts : attempts + 1),
        );
      },
      argsHash: '${kind.name}:$pin',
    );
  }
}

class MockTrackingRepository extends _MockRepo implements TrackingRepository {
  MockTrackingRepository(super.db, super.behavior);

  static const _start = GeoPoint(latitude: 6.4281, longitude: 3.4219);
  static const _end = GeoPoint(latitude: 6.4311, longitude: 3.4359);

  @override
  Stream<LivePosition> watchProviderLocation(String jobId) {
    var step = 0;
    const totalSteps = 30;
    return Stream<LivePosition>.periodic(const Duration(seconds: 2), (_) {
      step = (step + 1).clamp(0, totalSteps);
      final t = step / totalSteps;
      return LivePosition(
        point: GeoPoint(
          latitude: _start.latitude + (_end.latitude - _start.latitude) * t,
          longitude: _start.longitude + (_end.longitude - _start.longitude) * t,
        ),
        at: DateTime.now(),
      );
    });
  }

  @override
  Future<void> publishProviderLocation(String jobId, LiveFix fix) async {
    await gate();
    (db.liveFixes[jobId] ??= <LiveFix>[]).add(fix);
  }

  @override
  Future<void> reportPosition(LiveFix fix) async {
    await gate();
    db.reportedPositions.add(fix);
  }
}

class MockChatRepository extends _MockRepo implements ChatRepository {
  MockChatRepository(super.db, super.behavior);

  final Map<String, StreamController<List<ChatMessage>>> _controllers =
      <String, StreamController<List<ChatMessage>>>{};

  @override
  Stream<List<ChatMessage>> watchMessages(String jobId) {
    final controller = _controllers.putIfAbsent(
      jobId,
      StreamController<List<ChatMessage>>.broadcast,
    );
    unawaited(
      Future<void>.microtask(
        () => controller.add(List.unmodifiable(db.chats[jobId] ?? const [])),
      ),
    );
    return controller.stream;
  }

  @override
  Future<ChatMessage> sendMessage({
    required String jobId,
    required ChatMessageType type,
    required String idempotencyKey,
    String? text,
    String? mediaPath,
    GeoPoint? location,
  }) async {
    await gate();
    return idempotent('chatSend:$jobId', idempotencyKey, () async {
      final job = db.requests[jobId];
      if (job != null && !job.contactIsOpen(serverNow())) {
        throw const AppError('ERR_CHAT_CLOSED');
      }
      // As the trigger on `messages`: between these two nobody writes, not
      // even a worker the provider sent.
      if (db.areBlocked(job?.customerId, job?.providerId)) {
        throw const AppError('ERR_BLOCKED');
      }
      // As `send_message`: a photo or a voice note is a file uploaded into
      // this job's chat folder, and no other kind of message carries one.
      if (type == ChatMessageType.image || type == ChatMessageType.voiceNote) {
        if (mediaPath == null || !mediaPath.startsWith('$jobId/')) {
          throw const AppError(ErrorCodes.invalidArgument);
        }
        if (!db.uploadedObjects.containsKey(mediaPath)) {
          throw const AppError(ErrorCodes.uploadNotFound);
        }
      } else if (mediaPath != null) {
        throw const AppError(ErrorCodes.invalidArgument);
      }
      final message = ChatMessage(
        id: _mockId('msg'),
        jobId: jobId,
        senderId: currentUser.id,
        type: type,
        text: text,
        mediaPath: mediaPath,
        location: location,
        createdAt: clock.now(),
      );
      db.chats.putIfAbsent(jobId, () => <ChatMessage>[]).add(message);
      final controller = _controllers[jobId];
      if (controller != null) {
        controller.add(List.unmodifiable(db.chats[jobId]!));
      }
      return message;
    }, argsHash: '$type|${text ?? ''}|${mediaPath ?? ''}');
  }

  @override
  Future<void> markMessagesRead(String jobId) async {
    await gate();
    final messages = db.chats[jobId];
    if (messages == null) return;
    final now = serverNow();
    var changed = false;
    for (var i = 0; i < messages.length; i++) {
      final message = messages[i];
      if (message.senderId != currentUser.id && message.readAt == null) {
        messages[i] = message.copyWith(readAt: now);
        changed = true;
      }
    }
    if (changed) _controllers[jobId]?.add(List.unmodifiable(messages));
  }
}

class MockPaymentRepository extends _MockRepo implements PaymentRepository {
  MockPaymentRepository(super.db, super.behavior);

  static const Duration _paymentTtl = Duration(minutes: 30);

  final List<Timer> _timers = <Timer>[];

  @override
  Future<Payment?> getPaymentForJob(String jobId) async {
    await gate();
    return db.payments[db.paymentByJob[jobId]];
  }

  @override
  Stream<Payment?> watchPaymentForJob(String jobId) {
    late StreamController<Payment?> controller;
    StreamSubscription<Payment>? sub;
    controller = StreamController<Payment?>(
      onListen: () {
        controller.add(db.payments[db.paymentByJob[jobId]]);
        sub = db.paymentEvents.stream
            .where((Payment p) => p.jobId == jobId)
            .listen(controller.add);
      },
      onCancel: () {
        unawaited(sub?.cancel());
        unawaited(controller.close());
      },
    );
    return controller.stream;
  }

  /// The discount [code] gives on [agreed]: percent off, capped. Unknown or
  /// expired codes fail with the one error, as on the server.
  Money _promoDiscount(String code, Money agreed) {
    final promo = db.promos[code.trim().toUpperCase()];
    if (promo == null || promo.expiresAt.isBefore(serverNow())) {
      throw const AppError(ErrorCodes.promoInvalid);
    }
    var minor = agreed.minorUnits * promo.percentOff ~/ 100;
    final cap = promo.maxDiscount;
    if (cap != null && cap.currencyCode == agreed.currencyCode) {
      minor = minor > cap.minorUnits ? cap.minorUnits : minor;
    }
    return Money(minor, agreed.currencyCode);
  }

  @override
  Future<Money> previewPromo({
    required String jobId,
    required String code,
  }) async {
    await gate();
    final job = db.requests[jobId];
    final agreed = job?.agreedPrice;
    if (job == null || agreed == null) {
      throw const AppError(ErrorCodes.invalidState);
    }
    return _promoDiscount(code, agreed);
  }

  @override
  Future<PaymentQuote> getPaymentQuote({
    required String jobId,
    String? promoCode,
  }) async {
    await gate();
    final job = db.requests[jobId];
    final agreed = job?.agreedPrice;
    if (job == null || agreed == null) {
      throw const AppError(ErrorCodes.invalidState);
    }
    if (job.customerId != currentUser.id) {
      throw const AppError(ErrorCodes.permissionDenied);
    }
    if (behavior.providerMayNotWork) {
      throw const AppError(ErrorCodes.offerNotActive);
    }
    return simulatePaymentQuote(
      agreed,
      discount: promoCode == null || promoCode.trim().isEmpty
          ? null
          : _promoDiscount(promoCode, agreed),
      itemFloat: job.itemFloat,
    );
  }

  @override
  Future<PaymentSession> initializePayment({
    required String jobId,
    required PaymentMethod method,
    required String idempotencyKey,
    String? promoCode,
  }) async {
    await gate();
    return idempotent('initializePayment:$jobId', idempotencyKey, () async {
      final user = currentUser;
      final job = db.requests[jobId];
      if (job == null) throw const AppError(ErrorCodes.unknown);
      if (job.customerId != user.id) {
        throw const AppError(ErrorCodes.permissionDenied);
      }
      final agreed = job.agreedPrice;
      if (agreed == null ||
          (job.status != JobStatus.agreed &&
              job.status != JobStatus.paymentPending)) {
        throw const AppError(ErrorCodes.invalidState);
      }
      final existing = db.payments[db.paymentByJob[jobId]];
      if (existing != null && existing.status == PaymentStatus.held) {
        throw const AppError(ErrorCodes.invalidState);
      }
      // Retry within the TTL: return the in-flight payment (same as the
      // server returning the existing pending attempt).
      if (existing != null && existing.status == PaymentStatus.pending) {
        return PaymentSession(
          payment: existing,
          ussdCode: method == PaymentMethod.ussd ? '*737*000#...' : null,
          reference: method == PaymentMethod.bankTransfer
              ? existing.gatewayReference
              : null,
        );
      }
      final discount = promoCode == null || promoCode.trim().isEmpty
          ? null
          : _promoDiscount(promoCode, agreed);
      // What the customer was shown is what they are charged (ADR-0040).
      final quote = simulatePaymentQuote(
        agreed,
        discount: discount,
        itemFloat: job.itemFloat,
      );
      final id = _mockId('pay');
      final payment = Payment(
        id: id,
        jobId: jobId,
        amount: quote.total,
        jobAmount: quote.price - quote.discount,
        discount: quote.discount,
        itemFloat: quote.itemFloat,
        floatSurcharge: quote.floatSurcharge,
        serviceCharge: quote.serviceCharge,
        serviceChargeBps: quote.serviceChargeBps,
        method: method,
        status: PaymentStatus.pending,
        createdAt: serverNow(),
        gatewayReference: 'FLW-MOCK-$id',
        expiresAt: serverNow().add(_paymentTtl),
      );
      db.payments[id] = payment;
      db.paymentByJob[jobId] = id;
      final pendingJob = job.copyWith(
        status: JobStatus.paymentPending,
        expiresAt: payment.expiresAt,
      );
      db.requests[jobId] = pendingJob;
      db.jobEvents.add(pendingJob);
      db.paymentEvents.add(payment);

      // Simulated gateway webhook + server-side verify: the payment flips to
      // HELD (or FAILED with failure injection) and the job follows. The
      // client never marks anything itself — it watches these events.
      _timers.add(
        Timer(behavior.paymentConfirmDelay, () {
          final failure = behavior.takePaymentFailure();
          if (failure != null) {
            final failed = payment.copyWith(
              status: PaymentStatus.failed,
              failureReasonKey: failure,
            );
            db.payments[id] = failed;
            db.paymentEvents.add(failed);
            // Back to AGREED so the customer can re-attempt payment.
            final back = (db.requests[jobId] ?? pendingJob).copyWith(
              status: JobStatus.agreed,
            );
            db.requests[jobId] = back;
            db.jobEvents.add(back);
            return;
          }
          final held = payment.copyWith(
            status: PaymentStatus.held,
            paidAt: serverNow(),
          );
          db.payments[id] = held;
          db.paymentEvents.add(held);
          final paidJob = (db.requests[jobId] ?? pendingJob).copyWith(
            status: JobStatus.paidHeld,
          );
          db.requests[jobId] = paidJob;
          db.jobEvents.add(paidJob);
        }),
      );

      return PaymentSession(
        payment: payment,
        ussdCode: method == PaymentMethod.ussd ? '*737*000#...' : null,
        reference: method == PaymentMethod.bankTransfer
            ? payment.gatewayReference
            : null,
      );
    }, argsHash: '$method');
  }

  /// The mock gateway has no hosted page: there is nothing to reopen.
  @override
  Future<String?> getCheckoutUrl({
    required String paymentId,
    required String jobId,
  }) async {
    await gate();
    final payment = db.payments[paymentId];
    if (payment == null || payment.jobId != jobId) {
      throw const AppError(ErrorCodes.paymentNotFound);
    }
    if (payment.status != PaymentStatus.pending) {
      throw const AppError(ErrorCodes.invalidState);
    }
    return null;
  }

  /// The simulated webhook above is what moves the payment; verifying only
  /// reports where it is, as the server does inside its throttle window.
  @override
  Future<PaymentVerification> verifyPayment(String paymentId) async {
    await gate();
    final payment = db.payments[paymentId];
    if (payment == null) throw const AppError(ErrorCodes.paymentNotFound);
    return PaymentVerification(status: payment.status);
  }
}

/// Statuses in which a job's money is held, so its item float exists.
const Set<JobStatus> _floatHeldStates = <JobStatus>{
  JobStatus.paidHeld,
  JobStatus.assigned,
  JobStatus.enRoute,
  JobStatus.arrived,
  JobStatus.inProgress,
  JobStatus.completedByProvider,
  JobStatus.confirmed,
  JobStatus.disputed,
};

/// The goods money of [job] as the server holds it: null when it has none.
ItemFloat? _itemFloatOf(MockDatabase db, JobRequest job) {
  final float = job.itemFloat;
  if (float == null || float.minorUnits <= 0) return null;
  return db.itemFloats[job.id] ?? ItemFloat(jobId: job.id, float: float);
}

/// Goods money (OD-04), mirroring `submit_float_receipt`,
/// `approve_float_receipt` (`private.release_item_float`),
/// `request_float_top_up`, `respond_float_top_up` and the top-up payment's
/// confirmation. The checks run in the server's order, so the same mistake
/// fails with the same code.
class MockItemFloatRepository extends _MockRepo implements ItemFloatRepository {
  MockItemFloatRepository(super.db, super.behavior);

  static const Duration _paymentTtl = Duration(minutes: 30);
  static const Duration _respondWithin = Duration(hours: 24);

  /// `float_top_up_max_bps`: a top-up covers at most the float again.
  static const int _topUpMaxBps = 10000;

  static const String _jobNotFound = 'ERR_JOB_NOT_FOUND';
  static const String _noItemFloat = 'ERR_NO_ITEM_FLOAT';
  static const String _topUpExists = 'ERR_FLOAT_TOP_UP_EXISTS';
  static const String _topUpTooLarge = 'ERR_FLOAT_TOP_UP_TOO_LARGE';
  static const String _topUpNotFound = 'ERR_FLOAT_TOP_UP_NOT_FOUND';

  final List<Timer> _timers = <Timer>[];

  ItemFloat? _visible(String jobId) {
    final job = db.requests[jobId];
    final me = behavior.currentUserId;
    if (job == null || (job.customerId != me && !job.isRunBy(me))) {
      return null;
    }
    return _itemFloatOf(db, job);
  }

  void _save(ItemFloat state) {
    db.itemFloats[state.jobId] = state;
    db.itemFloatEvents.add(state.jobId);
  }

  @override
  Stream<ItemFloat?> watchItemFloat(String jobId) {
    late StreamController<ItemFloat?> controller;
    final subscriptions = <StreamSubscription<Object?>>[];
    void emit() {
      if (!controller.isClosed) controller.add(_visible(jobId));
    }

    controller = StreamController<ItemFloat?>(
      onListen: () {
        emit();
        subscriptions
          ..add(
            db.itemFloatEvents.stream
                .where((String id) => id == jobId)
                .listen((_) => emit()),
          )
          ..add(
            db.jobEvents.stream
                .where((JobRequest job) => job.id == jobId)
                .listen((_) => emit()),
          );
      },
      onCancel: () async {
        for (final subscription in subscriptions) {
          await subscription.cancel();
        }
        await controller.close();
      },
    );
    return controller.stream.distinct();
  }

  /// The provider's own job, in a status that takes a receipt: in progress
  /// or completed by the provider, or confirmed with no receipt yet (a first
  /// one, never a second), and for a [receipt] also disputed with none.
  (JobRequest, ItemFloat) _providerJob(String jobId, {bool receipt = false}) {
    final job = db.requests[jobId];
    if (job == null || !job.isRunBy(currentUser.id)) {
      throw const AppError(_jobNotFound);
    }
    final state = _itemFloatOf(db, job);
    final open =
        job.status == JobStatus.inProgress ||
        job.status == JobStatus.completedByProvider ||
        ((job.status == JobStatus.confirmed ||
                (receipt && job.status == JobStatus.disputed)) &&
            state?.spent == null);
    if (!open || (state?.isReleased ?? false)) {
      throw const AppError(ErrorCodes.invalidState);
    }
    if (state == null || !_floatHeldStates.contains(job.status)) {
      throw const AppError(_noItemFloat);
    }
    return (job, state);
  }

  @override
  Future<void> submitReceipt({
    required String jobId,
    required Money spent,
    required String? receiptPath,
    required String idempotencyKey,
  }) async {
    await gate();
    await idempotent('submitFloatReceipt:$jobId', idempotencyKey, () async {
      final (_, state) = _providerJob(jobId, receipt: true);
      final topUp = state.topUp;
      if (topUp != null &&
          (topUp.isOpen || topUp.status == FloatTopUpStatus.paid)) {
        throw const AppError(ErrorCodes.invalidState);
      }
      if (spent.currencyCode != state.float.currencyCode ||
          spent.isNegative ||
          spent > state.float) {
        throw const AppError(ErrorCodes.invalidArgument);
      }
      // A photo in the job's own folder, as the server requires, unless
      // nothing was bought.
      if (receiptPath == null
          ? spent.minorUnits > 0
          : !receiptPath.startsWith('$jobId/')) {
        throw const AppError(ErrorCodes.invalidArgument);
      }
      _save(
        state.copyWith(
          spent: spent,
          receiptPath: receiptPath,
          submittedAt: serverNow(),
        ),
      );
      return true;
    }, argsHash: '${spent.minorUnits}');
  }

  @override
  Future<void> approveReceipt(
    String jobId, {
    required String idempotencyKey,
  }) async {
    await gate();
    await idempotent('approveFloatReceipt:$jobId', idempotencyKey, () async {
      final job = db.requests[jobId];
      if (job == null || job.customerId != currentUser.id) {
        throw const AppError(ErrorCodes.requestNotFound);
      }
      _release(job);
      return true;
    });
  }

  /// `private.release_item_float`: the provider is reimbursed what they
  /// spent and the rest is owed back to the customer. Not while a top-up is
  /// still waiting, and never before a receipt.
  void _release(JobRequest job) {
    final state = _itemFloatOf(db, job);
    if (state == null || !_floatHeldStates.contains(job.status)) {
      throw const AppError(ErrorCodes.paymentNotFound);
    }
    final spent = state.spent;
    if (state.isReleased || (state.topUp?.isOpen ?? false) || spent == null) {
      throw const AppError(ErrorCodes.invalidState);
    }
    _save(state.copyWith(approvedAt: serverNow(), reimbursed: spent));
  }

  @override
  Future<String> requestTopUp({
    required String jobId,
    required Money spent,
    required String receiptPath,
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('requestFloatTopUp:$jobId', idempotencyKey, () async {
      final (_, state) = _providerJob(jobId);
      if (state.topUp != null) throw const AppError(_topUpExists);
      if (spent.currencyCode != state.float.currencyCode ||
          spent <= state.float) {
        throw const AppError(ErrorCodes.invalidArgument);
      }
      final maxTopUp = state.float.minorUnits * _topUpMaxBps ~/ 10000;
      if (spent.minorUnits - state.float.minorUnits > maxTopUp) {
        throw const AppError(_topUpTooLarge);
      }
      if (!receiptPath.startsWith('$jobId/')) {
        throw const AppError(ErrorCodes.invalidArgument);
      }
      final now = serverNow();
      final topUp = FloatTopUp(
        id: _mockId('topup'),
        jobId: jobId,
        float: state.float,
        spent: spent,
        amount: spent - state.float,
        status: FloatTopUpStatus.requested,
        respondBy: now.add(_respondWithin),
        createdAt: now,
        receiptPath: receiptPath,
      );
      _save(state.copyWith(topUp: topUp));
      return topUp.id;
    }, argsHash: '${spent.minorUnits}');
  }

  @override
  Future<String?> respondToTopUp({
    required String topUpId,
    required bool approve,
    required String idempotencyKey,
  }) async {
    await gate();
    // The idempotency store keeps non-null results: '' stands for "declined,
    // no payment".
    final paymentId = await idempotent(
      'respondFloatTopUp:$topUpId',
      idempotencyKey,
      () async {
        ItemFloat? state;
        for (final candidate in db.itemFloats.values) {
          if (candidate.topUp?.id == topUpId) state = candidate;
        }
        final job = state == null ? null : db.requests[state.jobId];
        final topUp = state?.topUp;
        if (state == null ||
            topUp == null ||
            job == null ||
            job.customerId != currentUser.id) {
          throw const AppError(_topUpNotFound);
        }
        if (topUp.status != FloatTopUpStatus.requested ||
            !topUp.respondBy.isAfter(serverNow()) ||
            !const <JobStatus>{
              JobStatus.inProgress,
              JobStatus.completedByProvider,
              JobStatus.confirmed,
            }.contains(job.status)) {
          throw const AppError(ErrorCodes.invalidState);
        }
        if (!approve) {
          _settleUnpaid(state, FloatTopUpStatus.declined);
          return '';
        }
        return _startTopUpPayment(job, state, topUp);
      },
      argsHash: '$approve',
    );
    return paymentId.isEmpty ? null : paymentId;
  }

  /// No top-up money arrived: the provider is reimbursed the whole float
  /// against the top-up's receipt, and what they spent beyond it is theirs to
  /// dispute.
  void _settleUnpaid(ItemFloat state, FloatTopUpStatus status) {
    final topUp = state.topUp!;
    _save(
      state.copyWith(
        spent: state.isReleased ? state.spent : state.float,
        receiptPath: state.isReleased ? state.receiptPath : topUp.receiptPath,
        submittedAt: state.isReleased ? state.submittedAt : serverNow(),
        topUp: topUp.copyWith(
          status: status,
          respondedAt: topUp.respondedAt ?? serverNow(),
        ),
      ),
    );
  }

  /// The top-up payment, as `respond_float_top_up` writes it: the top-up and
  /// no fee (the platform bears the gateway's fees), paid on the payment page.
  /// The simulated gateway then confirms it, as for a job payment.
  String _startTopUpPayment(JobRequest job, ItemFloat state, FloatTopUp topUp) {
    final now = serverNow();
    final currency = topUp.amount.currencyCode;
    final id = _mockId('pay');
    final payment = Payment(
      id: id,
      jobId: job.id,
      amount: topUp.amount,
      method: PaymentMethod.card,
      status: PaymentStatus.pending,
      createdAt: now,
      gatewayReference: 'FLW-MOCK-$id',
      expiresAt: now.add(_paymentTtl),
      jobAmount: Money(0, currency),
      itemFloat: topUp.amount,
      floatSurcharge: Money(0, currency),
      kind: PaymentKind.floatTopUp,
    );
    db.payments[id] = payment;
    db.paymentByJob[job.id] = id;
    db.paymentEvents.add(payment);
    _save(
      state.copyWith(
        topUp: topUp.copyWith(
          status: FloatTopUpStatus.approved,
          paymentId: id,
          respondedAt: now,
        ),
      ),
    );
    _timers.add(
      Timer(behavior.paymentConfirmDelay, () {
        final current = db.itemFloats[job.id];
        if (current?.topUp?.paymentId != id ||
            current?.topUp?.status != FloatTopUpStatus.approved) {
          return;
        }
        final failure = behavior.takePaymentFailure();
        if (failure != null) {
          final failed = payment.copyWith(
            status: PaymentStatus.failed,
            failureReasonKey: failure,
          );
          db.payments[id] = failed;
          db.paymentEvents.add(failed);
          // `expire_float_top_ups`: a failed top-up payment is not retried.
          _settleUnpaid(current!, FloatTopUpStatus.expired);
          return;
        }
        final held = payment.copyWith(
          status: PaymentStatus.held,
          paidAt: serverNow(),
        );
        db.payments[id] = held;
        db.paymentEvents.add(held);
        final paid = current!.topUp!;
        // The top-up's receipt becomes the job's, to be approved as any is.
        _save(
          current.copyWith(
            spent: paid.spent,
            receiptPath: paid.receiptPath,
            submittedAt: serverNow(),
            topUp: paid.copyWith(
              status: FloatTopUpStatus.paid,
              paidAt: serverNow(),
            ),
          ),
        );
      }),
    );
    return id;
  }
}

class MockRatingRepository extends _MockRepo implements RatingRepository {
  MockRatingRepository(super.db, super.behavior);

  static const Set<JobStatus> _rateable = <JobStatus>{
    JobStatus.confirmed,
    JobStatus.settled,
    JobStatus.closed,
  };

  @override
  Future<Rating?> getMyRatingForJob(String jobId) async {
    await gate();
    final user = currentUser;
    for (final rating in db.ratings[jobId] ?? const <Rating>[]) {
      if (rating.raterId == user.id) return rating;
    }
    return null;
  }

  @override
  Future<Rating> submitRating({
    required String jobId,
    required int stars,
    required String idempotencyKey,
    List<String> tagKeys = const <String>[],
    String? comment,
  }) async {
    await gate();
    return idempotent('submitRating:$jobId', idempotencyKey, () async {
      final user = currentUser;
      final job = db.requests[jobId];
      if (job == null) throw const AppError(ErrorCodes.unknown);
      final isCustomer = job.customerId == user.id;
      if (!isCustomer && !job.isRunBy(user.id)) {
        throw const AppError(ErrorCodes.permissionDenied);
      }
      if (!_rateable.contains(job.status) || stars < 1 || stars > 5) {
        throw const AppError(ErrorCodes.invalidState);
      }
      final list = db.ratings.putIfAbsent(jobId, () => <Rating>[]);
      if (list.any((Rating r) => r.raterId == user.id)) {
        throw const AppError(ErrorCodes.invalidState);
      }
      final rating = Rating(
        id: _mockId('rating'),
        jobId: jobId,
        raterId: user.id,
        rateeId: isCustomer ? job.atTheDoorId! : job.customerId,
        stars: stars,
        tagKeys: tagKeys,
        comment: comment,
        createdAt: serverNow(),
      );
      list.add(rating);
      return rating;
    }, argsHash: '$stars|${tagKeys.join(',')}|${comment ?? ''}');
  }
}

class MockSafetyRepository extends _MockRepo implements SafetyRepository {
  MockSafetyRepository(super.db, super.behavior);

  /// The states `create_trip_share` makes a link in.
  static const Set<JobStatus> _sharedTripStates = <JobStatus>{
    JobStatus.paidHeld,
    JobStatus.assigned,
    JobStatus.enRoute,
    JobStatus.arrived,
    JobStatus.inProgress,
  };

  JobRequest _participantJob(String jobId) {
    final user = currentUser;
    final job = db.requests[jobId];
    if (job == null) throw const AppError(ErrorCodes.unknown);
    if (job.customerId != user.id && !job.isRunBy(user.id)) {
      throw const AppError(ErrorCodes.permissionDenied);
    }
    return job;
  }

  @override
  Future<SosAlert> triggerSos({
    required String jobId,
    required String idempotencyKey,
    GeoPoint? location,
  }) async {
    await gate();
    // The server's claim hashes only the errand, so a retry under the same
    // key that sends another position replays the first answer.
    final alert = await idempotent(
      'triggerSos:$jobId',
      idempotencyKey,
      () async {
        final user = currentUser;
        // As `raise_sos`: anybody on the errand, whatever its state.
        _participantJob(jobId);
        // A second press while this person's alert is open joins it, as
        // raise_sos does. The other participant's alert is not theirs.
        final key = MockDatabase.sosAlertKey(jobId, user.id);
        final existing = db.sosAlerts[key];
        if (existing != null && existing.status == SosStatus.active) {
          return existing;
        }
        final alert = SosAlert(
          id: _mockId('sos'),
          jobId: jobId,
          triggeredBy: user.id,
          status: SosStatus.active,
          createdAt: serverNow(),
          location: location,
          // No `trustedContactsNotified`: as the server (20261220170000),
          // nothing sends to a trusted contact, so none is recorded.
        );
        db.sosAlerts[key] = alert;
        db.sosEvents.add(alert);
        return alert;
      },
    );
    // A replay answers with the alert as it is now, as the Supabase
    // repository does by reading the row raise_sos names: closed, if staff
    // have closed it since. A later alert replaces it only once it is closed.
    final current =
        db.sosAlerts[MockDatabase.sosAlertKey(jobId, behavior.currentUserId)];
    if (current?.id == alert.id) return current!;
    return alert.status == SosStatus.active
        ? alert.copyWith(status: SosStatus.resolved)
        : alert;
  }

  /// The signed-in person's own alert only: the server shows an alert to
  /// the person who raised it and to staff, never to the other participant.
  @override
  Stream<SosAlert?> watchActiveSos(String jobId) {
    late StreamController<SosAlert?> controller;
    StreamSubscription<SosAlert>? sub;
    final uid = behavior.currentUserId;
    controller = StreamController<SosAlert?>(
      onListen: () {
        final current = db.sosAlerts[MockDatabase.sosAlertKey(jobId, uid)];
        controller.add(
          current != null && current.status == SosStatus.active
              ? current
              : null,
        );
        sub = db.sosEvents.stream
            .where((SosAlert a) => a.jobId == jobId && a.triggeredBy == uid)
            .listen(
              (SosAlert a) =>
                  controller.add(a.status == SosStatus.active ? a : null),
            );
      },
      onCancel: () {
        unawaited(sub?.cancel());
        unawaited(controller.close());
      },
    );
    return controller.stream;
  }

  @override
  Future<TripShare> createTripShareLink(
    String jobId, {
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('tripShare:$jobId', idempotencyKey, () async {
      if (!_sharedTripStates.contains(_participantJob(jobId).status)) {
        throw const AppError(ErrorCodes.invalidState);
      }
      return TripShare(
        id: _mockId('share'),
        url: 'https://track.suskii.invalid/t/$jobId',
        expiresAt: serverNow().add(const Duration(hours: 1)),
      );
    });
  }

  @override
  Future<void> stopTripShare(String shareId) => gate();

  @override
  Future<void> reportUser({
    required String userId,
    required String requestId,
    required UserReportReason reason,
    required String idempotencyKey,
    String? details,
  }) async {
    await gate();
    if (userId == currentUser.id) {
      throw const AppError(ErrorCodes.invalidArgument);
    }
    await idempotent('reportUser', idempotencyKey, () async {
      final written = details?.trim() ?? '';
      db.userReports.add((
        reporterId: currentUser.id,
        userId: userId,
        requestId: requestId,
        reason: reason,
        details: written.isEmpty ? null : written,
      ));
      return true;
      // As the server's claim: the words are not part of it.
    }, argsHash: '$userId|$requestId|${reason.wire}');
  }

  @override
  Future<void> blockUser(String userId, {UserReportReason? reason}) async {
    await gate();
    if (userId == currentUser.id) {
      throw const AppError(ErrorCodes.invalidArgument);
    }
    db.blocks.add((currentUser.id, userId));
  }

  @override
  Future<void> unblockUser(String userId) async {
    await gate();
    db.blocks.remove((currentUser.id, userId));
  }

  @override
  Future<bool> hasBlocked(String userId) async {
    await gate();
    return db.blocks.contains((currentUser.id, userId));
  }
}

class MockCallAdapter extends _MockRepo implements CallAdapter {
  MockCallAdapter(super.db, super.behavior);

  final Map<String, StreamController<CallEvent>> _controllers =
      <String, StreamController<CallEvent>>{};
  final Map<String, CallState> _states = <String, CallState>{};
  final Map<String, String> _sessionJobs = <String, String>{};
  final Set<String> _jobsInCall = <String>{};
  final List<Timer> _timers = <Timer>[];

  void _emit(String sessionId, CallState state) {
    _states[sessionId] = state;
    _controllers[sessionId]?.add(CallEvent(state: state));
  }

  @override
  Future<CallSession> startCall(
    String jobId, {
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('startCall:$jobId', idempotencyKey, () async {
      final user = currentUser;
      final job = db.requests[jobId];
      if (job == null) throw const AppError(ErrorCodes.unknown);
      if (job.customerId != user.id && !job.isRunBy(user.id)) {
        throw const AppError(ErrorCodes.permissionDenied);
      }
      if (!job.contactIsOpen(serverNow())) {
        throw const AppError('ERR_CALL_WINDOW_CLOSED');
      }
      // One active call per job (resolved server-side).
      if (_jobsInCall.contains(jobId)) {
        throw const AppError(ErrorCodes.callInProgress);
      }
      final sessionId = _mockId('call');
      _jobsInCall.add(jobId);
      _sessionJobs[sessionId] = jobId;
      _states[sessionId] = CallState.connecting;
      _controllers[sessionId] = StreamController<CallEvent>.broadcast();
      _timers.add(
        Timer(
          const Duration(milliseconds: 800),
          () => _emit(sessionId, CallState.ringing),
        ),
      );
      _timers.add(
        Timer(
          const Duration(seconds: 2),
          () => _emit(sessionId, CallState.active),
        ),
      );
      return CallSession(
        sessionId: sessionId,
        jobId: jobId,
        expiresAt: serverNow().add(const Duration(minutes: 5)),
      );
    });
  }

  @override
  Stream<CallEvent> events(String sessionId) {
    late StreamController<CallEvent> controller;
    StreamSubscription<CallEvent>? sub;
    controller = StreamController<CallEvent>(
      onListen: () {
        controller.add(
          CallEvent(state: _states[sessionId] ?? CallState.connecting),
        );
        sub = _controllers[sessionId]?.stream.listen(controller.add);
      },
      onCancel: () {
        unawaited(sub?.cancel());
        unawaited(controller.close());
      },
    );
    return controller.stream;
  }

  @override
  Future<void> setMuted(String sessionId, {required bool muted}) async {
    // Mute is local audio state on the real adapter; nothing to simulate.
  }

  @override
  Future<void> endCall(String sessionId) async {
    final jobId = _sessionJobs.remove(sessionId);
    if (jobId != null) _jobsInCall.remove(jobId);
    _emit(sessionId, CallState.ended);
  }
}

class MockWalletRepository extends _MockRepo implements WalletRepository {
  MockWalletRepository(super.db, super.behavior);

  @override
  Future<WalletSummary> getSummary() async {
    await gate();
    return db.wallets[currentUser.id] ??
        WalletSummary(
          available: Money(0, _currency()),
          pending: Money(0, _currency()),
        );
  }

  @override
  Future<List<WalletTransaction>> getTransactions({
    String? cursor,
    int limit = 20,
  }) async {
    await gate();
    final all = List<WalletTransaction>.of(
      db.walletTransactions[currentUser.id] ?? const <WalletTransaction>[],
    )..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final start = cursor == null
        ? 0
        : all.indexWhere((WalletTransaction t) => t.id == cursor) + 1;
    return all.skip(start).take(limit).toList();
  }

  @override
  Future<WalletTransaction> requestWithdrawal(
    Money amount, {
    required String idempotencyKey,
  }) async {
    await gate();
    // Paid to the default account, which must be verified (server rule).
    final payoutTo =
        (db.payoutAccounts[currentUser.id] ?? const <PayoutAccount>[])
            .where((PayoutAccount a) => a.isDefault && a.isUsable)
            .firstOrNull;
    return idempotent('walletWithdrawal', idempotencyKey, () async {
      if (payoutTo == null) {
        throw const AppError(ErrorCodes.payoutAccountNotFound);
      }
      final summary = await getSummary();
      final pack = db.countryPacks[currentUser.countryCode]!;
      final min = pack.minWithdrawal;
      if (min != null && amount < min) {
        throw const AppError(ErrorCodes.withdrawalBelowMinimum);
      }
      if (amount > summary.available) {
        throw const AppError(ErrorCodes.insufficientBalance);
      }
      // Above the finance-approval threshold the withdrawal still succeeds —
      // it is created with an awaiting-approval status (contracts:
      // withdrawal_status = 'awaiting_approval'), it is NOT an error.
      final threshold = Money.fromMajorUnits(500, 'USD');
      final needsApproval =
          amount.minorUnits > threshold.minorUnits &&
          amount.currencyCode == 'USD';
      final txn = WalletTransaction(
        id: _mockId('txn'),
        kind: WalletTransactionKind.payout,
        status: WalletTransactionStatus.pending,
        // Money going out: negative, which is how the screens draw it.
        amount: Money(-amount.minorUnits, amount.currencyCode),
        descriptionKey: needsApproval
            ? 'txnWithdrawalAwaitingApproval'
            : 'txnWithdrawal',
        createdAt: clock.now(),
      );
      db.walletTransactions
          .putIfAbsent(currentUser.id, () => <WalletTransaction>[])
          .add(txn);
      return txn;
      // The server ties the key to the account as well.
    }, argsHash: '${amount.minorUnits} ${amount.currencyCode} ${payoutTo?.id}');
  }

  String _currency() =>
      db.countryPacks[currentUser.countryCode]?.currencyCode ?? 'NGN';
}

class MockReferralRepository extends _MockRepo implements ReferralRepository {
  MockReferralRepository(super.db, super.behavior);

  @override
  Future<ReferralSummary> getSummary() async {
    await gate();
    final me = currentUser.id;
    final code = codeOf(me);
    final summary =
        db.referrals[me] ??
        ReferralSummary(
          code: code,
          shareLink: referralShareLink(code),
          invitedCount: 0,
          activeReferrals: 0,
          earnedTotal: Money(0, _currency()),
          holding: Money(0, _currency()),
          available: Money(0, _currency()),
        );
    final joined = db.referredBy.values.where((id) => id == me).length;
    return summary.copyWith(
      invitedCount: summary.invitedCount + joined,
      activeReferrals: summary.activeReferrals + joined,
      hasReferrer: db.referredBy.containsKey(me),
    );
  }

  /// The code of the person [userId]: the fixtures', else eight of the
  /// server's letters and digits, always the same ones for one person.
  String codeOf(String userId) {
    final given = db.referrals[userId]?.code;
    if (given != null) return given;
    const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    var mix = userId.codeUnits.fold(
      7,
      (int sum, int unit) => (sum * 31 + unit) & 0x7fffffff,
    );
    final code = StringBuffer();
    for (var i = 0; i < 8; i++) {
      mix = (mix * 31 + i) & 0x7fffffff;
      code.write(alphabet[mix % alphabet.length]);
    }
    return code.toString();
  }

  /// The server's checks, in its order.
  @override
  Future<void> claimCode(String code, {required String idempotencyKey}) async {
    await gate();
    final wanted = code.trim().toUpperCase();
    await idempotent('claimReferralCode', idempotencyKey, () async {
      final me = currentUser.id;
      if (referralCodeFrom(wanted) != wanted) {
        throw const AppError(ErrorCodes.referralCodeNotFound);
      }
      if (db.referredBy.containsKey(me)) {
        throw const AppError(ErrorCodes.referralAlreadyAttributed);
      }
      final hasWorked = db.requests.values.any(
        (JobRequest r) =>
            (r.customerId == me && r.status != JobStatus.draft) ||
            r.providerId == me,
      );
      if (hasWorked) throw const AppError(ErrorCodes.referralTooLate);
      final friend = db.users.keys
          .where((String id) => codeOf(id) == wanted)
          .firstOrNull;
      if (friend == null) {
        throw const AppError(ErrorCodes.referralCodeNotFound);
      }
      if (friend == me) throw const AppError(ErrorCodes.referralSelf);
      db.referredBy[me] = friend;
      return friend;
    }, argsHash: wanted);
  }

  @override
  Future<WalletTransaction> requestWithdrawal(
    Money amount, {
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('referralWithdrawal', idempotencyKey, () async {
      final summary = await getSummary();
      if (amount > summary.available) {
        throw const AppError(ErrorCodes.insufficientBalance);
      }
      return WalletTransaction(
        id: _mockId('txn-ref'),
        kind: WalletTransactionKind.payout,
        status: WalletTransactionStatus.pending,
        amount: Money(-amount.minorUnits, amount.currencyCode),
        descriptionKey: 'txnReferralWithdrawal',
        createdAt: clock.now(),
      );
    }, argsHash: '${amount.minorUnits} ${amount.currencyCode}');
  }

  String _currency() =>
      db.countryPacks[currentUser.countryCode]?.currencyCode ?? 'NGN';
}

/// Payout accounts on the mock "server": the same normalization, limits and
/// duplicate rule as `add_payout_account`, and a simulated name enquiry that
/// answers after [MockBehavior.paymentConfirmDelay] (Rwanda has none, so its
/// accounts verify with the name unchecked, as the gateway reports).
class MockPayoutAccountRepository extends _MockRepo
    implements PayoutAccountRepository {
  MockPayoutAccountRepository(super.db, super.behavior);

  static const Map<String, List<PayoutInstitution>> institutionsByCountry =
      <String, List<PayoutInstitution>>{
        'NG': <PayoutInstitution>[
          PayoutInstitution(
            code: '044',
            name: 'Access Bank',
            rail: PayoutRail.bank,
          ),
          PayoutInstitution(
            code: '011',
            name: 'First Bank',
            rail: PayoutRail.bank,
          ),
          PayoutInstitution(code: '058', name: 'GTBank', rail: PayoutRail.bank),
          PayoutInstitution(code: '033', name: 'UBA', rail: PayoutRail.bank),
          PayoutInstitution(
            code: '057',
            name: 'Zenith Bank',
            rail: PayoutRail.bank,
          ),
        ],
        'RW': <PayoutInstitution>[
          PayoutInstitution(
            code: 'MTN',
            name: 'MTN MoMo',
            rail: PayoutRail.mobileMoney,
          ),
          PayoutInstitution(
            code: 'MPS',
            name: 'Airtel Money',
            rail: PayoutRail.mobileMoney,
          ),
          PayoutInstitution(
            code: '040',
            name: 'Bank of Kigali',
            rail: PayoutRail.bank,
          ),
          PayoutInstitution(
            code: '070',
            name: 'Equity Bank',
            rail: PayoutRail.bank,
          ),
        ],
      };

  final List<Timer> _timers = <Timer>[];

  List<PayoutAccount> _mine() =>
      db.payoutAccounts.putIfAbsent(currentUser.id, () => <PayoutAccount>[]);

  void _replace(PayoutAccount account) {
    final list = _mine();
    final index = list.indexWhere((PayoutAccount a) => a.id == account.id);
    if (index >= 0) list[index] = account;
  }

  void _setDefault(String id) {
    final list = _mine();
    for (var i = 0; i < list.length; i++) {
      list[i] = list[i].copyWith(isDefault: list[i].id == id);
    }
  }

  @override
  Future<List<PayoutAccount>> getMyAccounts() async {
    await gate();
    final live =
        _mine().where((PayoutAccount a) => a.archivedAt == null).toList()
          ..sort((PayoutAccount a, PayoutAccount b) {
            if (a.isDefault != b.isDefault) return a.isDefault ? -1 : 1;
            return b.createdAt.compareTo(a.createdAt);
          });
    return live;
  }

  @override
  Future<List<PayoutInstitution>> getInstitutions(String countryCode) async {
    await gate();
    return institutionsByCountry[countryCode.toUpperCase()] ??
        const <PayoutInstitution>[];
  }

  @override
  Future<String> addAccount(
    NewPayoutAccount input, {
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('addPayoutAccount', idempotencyKey, () async {
      final country = currentUser.countryCode.toUpperCase();
      final number = canonicalPayoutAccountNumber(
        countryCode: country,
        rail: input.rail,
        input: input.accountNumber,
      );
      final code = input.institutionCode.toUpperCase();
      if (number == null ||
          !isValidPayoutInstitutionCode(code) ||
          !isValidPayoutHolderName(input.holderName)) {
        throw const AppError(ErrorCodes.invalidArgument);
      }
      if (input.rail == PayoutRail.mobileMoney &&
          !(institutionsByCountry[country] ?? const <PayoutInstitution>[]).any(
            (PayoutInstitution i) =>
                i.rail == PayoutRail.mobileMoney && i.code == code,
          )) {
        throw const AppError(ErrorCodes.invalidArgument);
      }
      final now = serverNow();
      final mine = _mine();
      final liveCount = mine.where((a) => a.archivedAt == null).length;
      final today = mine
          .where(
            (a) => a.createdAt.isAfter(now.subtract(const Duration(days: 1))),
          )
          .length;
      if (liveCount >= 5 || today >= 3) {
        throw const AppError(ErrorCodes.rateLimited);
      }
      PayoutAccount? same;
      for (final a in mine) {
        if (a.countryCode == country &&
            a.institutionCode == code &&
            db.payoutAccountNumbers[a.id] == number) {
          same = a;
        }
      }
      if (same != null && same.archivedAt == null) {
        throw const AppError(ErrorCodes.invalidArgument);
      }
      final account = PayoutAccount(
        id: same?.id ?? _mockId('pa'),
        countryCode: country,
        rail: input.rail,
        institutionCode: code,
        institutionName: input.institutionName.trim().isEmpty
            ? null
            : input.institutionName.trim(),
        holderName: input.holderName.trim(),
        accountMasked:
            '${'•' * (number.length - 4)}${number.substring(number.length - 4)}',
        isDefault: false,
        createdAt: same?.createdAt ?? now,
      );
      if (same != null) {
        mine.removeWhere((PayoutAccount a) => a.id == same!.id);
      }
      mine.add(account);
      db.payoutAccountNumbers[account.id] = number;
      if (input.makeDefault || !mine.any((PayoutAccount a) => a.isDefault)) {
        _setDefault(account.id);
      }
      _timers.add(
        Timer(behavior.paymentConfirmDelay, () {
          final current = _mine().where((a) => a.id == account.id).firstOrNull;
          if (current == null || current.archivedAt != null) return;
          _replace(
            current.copyWith(
              verifiedAt: serverNow(),
              nameCheck: country == 'RW'
                  ? PayoutNameCheck.notAvailable
                  : PayoutNameCheck.matched,
            ),
          );
        }),
      );
      return account.id;
    }, argsHash: '${input.rail} ${input.institutionCode}');
  }

  @override
  Future<void> archiveAccount(String accountId) async {
    await gate();
    final account = _mine()
        .where((a) => a.id == accountId && a.archivedAt == null)
        .firstOrNull;
    if (account == null) {
      throw const AppError(ErrorCodes.payoutAccountNotFound);
    }
    final archived = PayoutAccount(
      id: account.id,
      countryCode: account.countryCode,
      rail: account.rail,
      institutionCode: account.institutionCode,
      institutionName: account.institutionName,
      holderName: account.holderName,
      accountMasked: account.accountMasked,
      isDefault: false,
      nameCheck: account.nameCheck,
      archivedAt: serverNow(),
      createdAt: account.createdAt,
    );
    _replace(archived);
    if (!_mine().any((PayoutAccount a) => a.isDefault)) {
      final live = _mine().where((a) => a.archivedAt == null).toList()
        ..sort((a, b) {
          if ((a.verifiedAt == null) != (b.verifiedAt == null)) {
            return a.verifiedAt == null ? 1 : -1;
          }
          return b.createdAt.compareTo(a.createdAt);
        });
      if (live.isNotEmpty) _setDefault(live.first.id);
    }
  }

  @override
  Future<void> setDefaultAccount(String accountId) async {
    await gate();
    final exists = _mine().any(
      (PayoutAccount a) => a.id == accountId && a.archivedAt == null,
    );
    if (!exists) throw const AppError(ErrorCodes.payoutAccountNotFound);
    _setDefault(accountId);
  }
}

class MockCatalogRepository extends _MockRepo implements CatalogRepository {
  MockCatalogRepository(super.db, super.behavior);

  /// A stand-in for `nearby_providers`: a count and two blurred areas around
  /// the point, the shape the server returns. Never a provider position.
  @override
  Future<NearbyProviders> getNearbyProviders({
    required GeoPoint at,
    String? categoryId,
  }) async {
    await gate();
    final online = db.providers.values.where((p) => p.online).length;
    final total = online + 4;
    return NearbyProviders(
      total: total,
      radiusMeters: 5000,
      areas: <NearbyArea>[
        NearbyArea(
          center: GeoPoint(
            latitude: (at.latitude * 100).floorToDouble() / 100 + 0.015,
            longitude: (at.longitude * 100).floorToDouble() / 100 + 0.005,
          ),
          providers: 3,
        ),
        NearbyArea(
          center: GeoPoint(
            latitude: (at.latitude * 100).floorToDouble() / 100 - 0.005,
            longitude: (at.longitude * 100).floorToDouble() / 100 - 0.015,
          ),
          providers: total - 3,
        ),
      ],
    );
  }

  /// Simulated price-intelligence bands (minor units, NGN scale; the mock
  /// returns them in the current user's country-pack currency).
  static const Map<String, (int, int, int, int, PriceBandConfidence)> _bands =
      <String, (int, int, int, int, PriceBandConfidence)>{
        'errands_delivery': (
          150000,
          300000,
          500000,
          214,
          PriceBandConfidence.high,
        ),
        'shopping': (250000, 500000, 900000, 187, PriceBandConfidence.high),
        'cleaning_laundry': (
          1500000,
          2500000,
          4000000,
          96,
          PriceBandConfidence.medium,
        ),
        'moving': (4000000, 7500000, 12000000, 61, PriceBandConfidence.medium),
        'food_pickup': (100000, 200000, 350000, 243, PriceBandConfidence.high),
        'document_delivery': (
          200000,
          400000,
          650000,
          74,
          PriceBandConfidence.medium,
        ),
      };

  @override
  Future<List<ServiceCategory>> getCategories() async {
    await gate();
    return List<ServiceCategory>.unmodifiable(db.categories);
  }

  @override
  Future<CountryPack> getCountryPack(String countryCode) async {
    await gate();
    final pack = db.countryPacks[countryCode];
    if (pack == null) throw const AppError(ErrorCodes.countryDisabled);
    return pack;
  }

  @override
  Future<PriceBand?> getPriceBand({
    required String categoryId,
    Urgency urgency = Urgency.standard,
    String? cityId,
  }) async {
    await gate();
    final currency =
        db.countryPacks[currentUser.countryCode]?.currencyCode ?? 'NGN';
    final band =
        _bands[categoryId] ??
        (200000, 450000, 800000, 12, PriceBandConfidence.low);
    return PriceBand(
      p25: Money(band.$1, currency),
      p50: Money(band.$2, currency),
      p75: Money(band.$3, currency),
      sampleSize: band.$4,
      confidence: band.$5,
      // Cold start: only categories with completed-job history get a
      // history-based band; everything else is a rules-based rough guide.
      basis: _bands.containsKey(categoryId)
          ? PriceBandBasis.history
          : PriceBandBasis.rules,
    );
  }
}

/// Deterministic slot-filling concierge simulation. Turn 1 classifies the
/// category from keywords and takes the text as the description; turn 2
/// fills the pickup; turn 3 parses a price. The underlying draft [JobRequest]
/// is created from the first saved slot (same path as
/// [RequestRepository.createRequest]) and kept in sync as slots fill, so
/// `ConciergeDraft.requestId` is set early and half-finished drafts are
/// resumable (M3.10). When the draft is complete the assistant reply carries
/// `proposedAction: showPublishCard` — publishing then goes through
/// [RequestRepository.publishRequest], never through the concierge
/// (review M3.1). The full assistant message (with the updated draft) is
/// appended to the conversation after the streamed chunks complete.
class MockConciergeRepository extends _MockRepo implements ConciergeRepository {
  MockConciergeRepository(super.db, super.behavior);

  static const List<String> _allSlots = <String>[
    'category_key',
    'description',
    'pickup_label',
  ];

  final Map<String, List<ConciergeMessage>> _messages =
      <String, List<ConciergeMessage>>{};

  /// Concierge replies by intent key, with the message that produced each.
  final Map<String, (String, String)> _conciergeReplies =
      <String, (String, String)>{};
  final Map<String, ConciergeDraft> _drafts = <String, ConciergeDraft>{};
  final Map<String, StreamController<List<ConciergeMessage>>> _controllers =
      <String, StreamController<List<ConciergeMessage>>>{};
  final Map<String, int> _turns = <String, int>{};

  static const ConciergeDraft _emptyDraft = ConciergeDraft(
    isCustomCategory: false,
    missingSlots: _allSlots,
  );

  @override
  Future<ConciergeConversation> startConversation({
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('startConversation', idempotencyKey, () async {
      final conversation = ConciergeConversation(
        id: _mockId('conv'),
        createdAt: serverNow(),
        language: currentUser.preferredLanguage,
      );
      _messages[conversation.id] = <ConciergeMessage>[
        ConciergeMessage(
          id: 'cmsg-${conversation.id}-0',
          conversationId: conversation.id,
          role: ConciergeRole.assistant,
          text: 'Welcome! Tell me what you need done, in your own words.',
          createdAt: serverNow(),
          structuredDraft: _emptyDraft,
        ),
      ];
      _drafts[conversation.id] = _emptyDraft;
      _turns[conversation.id] = 0;
      return conversation;
    });
  }

  @override
  Stream<List<ConciergeMessage>> watchMessages(String conversationId) {
    final controller = _controllers.putIfAbsent(
      conversationId,
      StreamController<List<ConciergeMessage>>.broadcast,
    );
    unawaited(
      Future<void>.microtask(
        () => controller.add(
          List.unmodifiable(
            _messages[conversationId] ?? const <ConciergeMessage>[],
          ),
        ),
      ),
    );
    return controller.stream;
  }

  void _emit(String conversationId) {
    _controllers[conversationId]?.add(
      List.unmodifiable(
        _messages[conversationId] ?? const <ConciergeMessage>[],
      ),
    );
  }

  static const List<(String, String)> _keywords = <(String, String)>[
    ('clean', 'cleaning_laundry'),
    ('laundry', 'cleaning_laundry'),
    ('move', 'moving'),
    ('food', 'food_pickup'),
    ('order', 'food_pickup'),
    ('deliver', 'errands_delivery'),
    ('parcel', 'errands_delivery'),
    ('package', 'errands_delivery'),
    ('buy', 'shopping'),
    ('shop', 'shopping'),
    ('groceries', 'shopping'),
    ('document', 'document_delivery'),
  ];

  (String, bool) _classify(String text) {
    final lower = text.toLowerCase();
    for (final (keyword, categoryId) in _keywords) {
      if (lower.contains(keyword)) return (categoryId, false);
    }
    return ('custom', true);
  }

  @override
  Stream<String> sendMessage(
    String conversationId,
    String text, {
    required String idempotencyKey,
  }) async* {
    await gate();
    final messages = _messages[conversationId];
    final draft = _drafts[conversationId];
    if (messages == null || draft == null) {
      throw const AppError(ErrorCodes.unknown);
    }
    // Replay: the same intent key re-yields the stored assistant reply
    // without re-running slot filling or appending messages. The same key
    // carrying a DIFFERENT message is refused, like the backend.
    final cacheKey = 'conciergeSend:$idempotencyKey';
    final cached = _conciergeReplies[cacheKey];
    if (cached != null) {
      if (cached.$1 != text) {
        throw const AppError(ErrorCodes.idempotencyKeyReused);
      }
      for (final word in cached.$2.split(' ')) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
        yield '$word ';
      }
      return;
    }
    final turn = (_turns[conversationId] ?? 0) + 1;
    _turns[conversationId] = turn;
    messages.add(
      ConciergeMessage(
        id: 'cmsg-$conversationId-u$turn',
        conversationId: conversationId,
        role: ConciergeRole.user,
        text: text,
        createdAt: serverNow(),
      ),
    );

    // Like the concierge function with `client_actions: 2`: the reply may
    // open a page, and a complete errand comes back as the publish card. The
    // card's own tap creates and publishes the request; nothing here does,
    // and nothing here ever sets money (A.2).
    var updated = draft;
    var action = ConciergeProposedAction.none;
    String? target;
    final String reply;
    final lower = text.toLowerCase();
    final mine =
        db.requests.values.where((r) => r.customerId == currentUser.id).toList()
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    if (lower.contains('where is my') && mine.isNotEmpty) {
      action = ConciergeProposedAction.openRequest;
      target = mine.first.id;
      reply = 'Here is your latest request. Tap to open it.';
    } else if (lower.contains('my requests') || lower.contains('where is my')) {
      action = ConciergeProposedAction.openRequests;
      reply = 'Your requests are all in one place. Tap to open them.';
    } else if (lower.contains('support') || lower.contains('complain')) {
      action = ConciergeProposedAction.openSupport;
      reply = 'Our support team can help with that. Tap to open support.';
    } else if (lower.contains('settings') || lower.contains('password')) {
      action = ConciergeProposedAction.openSettings;
      reply = 'You can change that in settings. Tap to open them.';
    } else if (lower.contains('the form')) {
      action = ConciergeProposedAction.handoffToForm;
      reply = 'Sure. The form has what we have so far.';
    } else if (draft.categoryId == null) {
      final (categoryId, isCustom) = _classify(text);
      updated = draft.copyWith(
        categoryId: categoryId,
        isCustomCategory: isCustom,
        customCategoryLabel: isCustom
            ? (text.length > 40 ? text.substring(0, 40) : text)
            : null,
        description: text,
        missingSlots: const <String>['pickup_label'],
      );
      reply =
          'Got it. Where should this happen? Tell me the pickup or '
          'service location.';
    } else if (draft.pickup == null) {
      updated = draft.copyWith(
        pickup: PlaceRef(label: text),
        missingSlots: const <String>[],
      );
      action = ConciergeProposedAction.showPublishCard;
      reply =
          'All set. Check the card, put the pin on the pickup point and '
          'tap Post request.';
    } else {
      action = ConciergeProposedAction.showPublishCard;
      reply = 'Your request is ready. Check the card and tap Post request.';
    }
    final finalDraft = updated;
    _drafts[conversationId] = finalDraft;

    for (final word in reply.split(' ')) {
      await Future<void>.delayed(const Duration(milliseconds: 40));
      yield '$word ';
    }
    messages.add(
      ConciergeMessage(
        id: 'cmsg-$conversationId-a$turn',
        conversationId: conversationId,
        role: ConciergeRole.assistant,
        text: reply,
        createdAt: serverNow(),
        structuredDraft: finalDraft,
        proposedAction: action,
        actionTarget: target,
      ),
    );
    _emit(conversationId);
    _conciergeReplies[cacheKey] = (text, reply);
  }

  /// The free allowance the server starts everybody on, counted from the
  /// turns this mock has answered.
  static const int _dailyLimit = 10;
  static const int _monthlyLimit = 150;

  @override
  Future<AiUsage> getUsage() async {
    await gate();
    final used = _turns.values.fold<int>(0, (sum, n) => sum + n);
    final now = serverNow().toUtc();
    return AiUsage(
      dailyLimit: _dailyLimit,
      usedToday: used,
      remainingToday: (_dailyLimit - used).clamp(0, _dailyLimit),
      monthlyLimit: _monthlyLimit,
      usedThisMonth: used,
      remainingThisMonth: (_monthlyLimit - used).clamp(0, _monthlyLimit),
      dayResetsAt: DateTime.utc(now.year, now.month, now.day + 1),
      monthResetsAt: DateTime.utc(now.year, now.month + 1),
    );
  }
}

/// Voice concierge placeholder. Gemini Live / LiveKit plug in behind
/// [VoiceConciergeAdapter] later. OD-17: per-language availability comes from
/// [_voiceLanguages] — the same fixture the mock bootstrap serves as
/// `AppBootstrap.voiceLanguages`. A language without voice throws
/// ERR_UNSUPPORTED_LANGUAGE so the UI falls back to the text concierge.
class MockVoiceConciergeAdapter extends _MockRepo
    implements VoiceConciergeAdapter {
  MockVoiceConciergeAdapter(
    super.db,
    super.behavior, {
    Map<String, bool> voiceLanguages = kMockVoiceLanguages,
  }) : _voiceLanguages = voiceLanguages;

  final Map<String, bool> _voiceLanguages;

  @override
  Future<VoiceSession> startSession(
    String conversationId, {
    String language = 'en',
  }) async {
    await gate();
    if (!(_voiceLanguages[language] ?? false)) {
      throw const AppError(ErrorCodes.unsupportedLanguage);
    }
    return VoiceSession(
      sessionId: _mockId('voice'),
      conversationId: conversationId,
      language: language,
    );
  }

  @override
  Stream<VoiceEvent> events(String sessionId) async* {
    await gate();
    yield const VoiceEvent(
      kind: VoiceEventKind.sessionState,
      state: VoiceSessionState.connecting,
    );
    await Future<void>.delayed(const Duration(milliseconds: 300));
    yield const VoiceEvent(
      kind: VoiceEventKind.sessionState,
      state: VoiceSessionState.listening,
    );
  }

  /// No-op until the vendor SDK lands.
  @override
  Future<void> sendAudio(String sessionId, List<int> audioChunk) => gate();

  @override
  Future<void> endSession(String sessionId) => gate();
}

/// Simulated identity-verification vendor. Stands in for the Smile ID SDK
/// until spike S-05 picks the version; [MockBehavior.failLiveness] forces the
/// failure path with a localizable reason key.
class MockIdentityVerificationAdapter extends _MockRepo
    implements IdentityVerificationAdapter {
  MockIdentityVerificationAdapter(super.db, super.behavior);

  @override
  Future<LivenessSession> startLivenessSession() async {
    await gate();
    return LivenessSession(
      sessionId: _mockId('liveness'),
      expiresAt: clock.now().add(const Duration(minutes: 10)),
    );
  }

  @override
  Future<LivenessResult> captureLiveness(String sessionId) async {
    await gate();
    if (behavior.failLiveness) {
      return const LivenessResult(
        outcome: IdentityCheckOutcome.failed,
        reasonKey: 'livenessCheckFailed',
      );
    }
    return const LivenessResult(outcome: IdentityCheckOutcome.success);
  }
}

/// Customer facial-verification flow. Consent is gated server-side:
/// [startFacialVerification] throws ERR_CONSENT_REQUIRED until
/// [giveBiometricConsent] has been called. [submitIdLookup] moves the session
/// to in-review and flips it to verified after [MockBehavior.kycReviewDelay]
/// so the UI can demo the in-review → verified transition.
class MockVerificationRepository extends _MockRepo
    implements VerificationRepository {
  MockVerificationRepository(super.db, super.behavior);

  final StreamController<VerificationSession?> _controller =
      StreamController<VerificationSession?>.broadcast();
  Timer? _reviewTimer;

  @override
  Future<VerificationSession?> getCustomerVerification() async {
    await gate();
    return db.verificationSessions[behavior.currentUserId];
  }

  @override
  Stream<VerificationSession?> watchCustomerVerification() async* {
    yield db.verificationSessions[behavior.currentUserId];
    yield* _controller.stream;
  }

  @override
  Future<VerificationSession> giveBiometricConsent({
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('giveBiometricConsent', idempotencyKey, () async {
      // One `biometric` consent row on the server covers Meet's photo
      // verification too (M1-PR9).
      db.meet.biometricConsent.add(behavior.currentUserId);
      final now = clock.now();
      final session = VerificationSession(
        id: 'vs-${behavior.currentUserId}',
        kind: KycStepKind.customerFacial,
        status: KycStepStatus.inProgress,
        updatedAt: now,
        expiresAt: now.add(const Duration(minutes: 30)),
      );
      db.verificationSessions[behavior.currentUserId] = session;
      _controller.add(session);
      return session;
    });
  }

  @override
  Future<VerificationSession> startFacialVerification({
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('startFacialVerification', idempotencyKey, () async {
      final session = db.verificationSessions[behavior.currentUserId];
      if (session == null || session.status == KycStepStatus.consentPending) {
        throw const AppError(ErrorCodes.consentRequired);
      }
      if (session.status == KycStepStatus.verified) return session;
      final updated = session.copyWith(
        status: KycStepStatus.inProgress,
        updatedAt: clock.now(),
      );
      db.verificationSessions[behavior.currentUserId] = updated;
      _controller.add(updated);
      return updated;
    });
  }

  @override
  Future<VerificationSession> submitIdLookup(
    String sessionId,
    String idType,
    String idNumber, {
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('submitIdLookup:$sessionId', idempotencyKey, () async {
      final session = db.verificationSessions[behavior.currentUserId];
      if (session == null ||
          session.id != sessionId ||
          session.status != KycStepStatus.inProgress) {
        throw const AppError(ErrorCodes.kycStepInvalid);
      }
      final inReview = session.copyWith(
        status: KycStepStatus.inReview,
        updatedAt: clock.now(),
      );
      db.verificationSessions[behavior.currentUserId] = inReview;
      _controller.add(inReview);
      _reviewTimer?.cancel();
      _reviewTimer = Timer(behavior.kycReviewDelay, () {
        final verified = inReview.copyWith(
          status: KycStepStatus.verified,
          updatedAt: clock.now(),
        );
        db.verificationSessions[behavior.currentUserId] = verified;
        final user = db.users[behavior.currentUserId];
        if (user != null) {
          db.users[user.id] = user.copyWith(
            customerVerification: VerificationStatus.verified,
          );
        }
        _controller.add(verified);
      });
      return inReview;
    }, argsHash: '$idType|$idNumber');
  }
}

/// An ID form as the server keeps it: the pack's word for the kind, the
/// number without its spaces, and the country that issued it.
typedef _SentId = ({
  String idType,
  String number,
  String issuingCountry,
  bool issuingCountryGiven,
});

/// Provider KYC state machine. Steps start not-started; [submitStep] moves a
/// step to in-review and flips it to verified after
/// [MockBehavior.kycReviewDelay] — except police clearance with an expired
/// certificate, which the "server" rejects immediately with a reason key.
///
/// The number of the ID and its photo follow the rules of `submit_identity`,
/// `submit_identity_document` and `submit_kyc_step` (20261230210100),
/// refusals included. An officer looks at a number only once its photo is
/// there, so [MockBehavior.kycReviewDelay] starts for both together. A test
/// that wants another verdict gives it with [decideStep].
class MockProviderKycRepository extends _MockRepo
    implements ProviderKycRepository {
  MockProviderKycRepository(super.db, super.behavior);

  final Map<(String, KycStepKind), Timer> _reviewTimers =
      <(String, KycStepKind), Timer>{};

  // The face check waits for its vendor, so the server asks nobody for it.
  static const List<KycStepKind> _providerSteps = <KycStepKind>[
    KycStepKind.governmentId,
    KycStepKind.idDocumentCapture,
    KycStepKind.policeClearance,
    KycStepKind.address,
    KycStepKind.guarantor,
    KycStepKind.payoutAccount,
    KycStepKind.vehicleDocuments,
    KycStepKind.credentials,
  ];

  static const Set<VehicleType> _motorized = <VehicleType>{
    VehicleType.motorcycle,
    VehicleType.tricycle,
    VehicleType.car,
    VehicleType.van,
    VehicleType.truck,
  };

  ProviderKycProfile _profile() {
    final user = currentUser;
    return db.kycProfiles.putIfAbsent(
      user.id,
      () => ProviderKycProfile(
        userId: user.id,
        kind: ProviderKind.individual,
        serviceCategoryIds: const <String>[],
        serviceAreaIds: const <String>[],
        steps: _providerSteps
            .map(
              (KycStepKind kind) => KycStep(
                kind: kind,
                status: KycStepStatus.notStarted,
                attemptCount: 0,
              ),
            )
            .toList(),
        overallStatus: KycStepStatus.notStarted,
      ),
    );
  }

  @override
  Future<ProviderKycProfile> getKycProfile() async {
    await gate();
    return _profile();
  }

  @override
  Stream<ProviderKycProfile> watchKycProfile() async* {
    yield _profile();
    yield* db.kycEvents.stream.where(
      (ProviderKycProfile p) => p.userId == behavior.currentUserId,
    );
  }

  @override
  Future<ProviderKycProfile> saveOnboarding(
    ProviderOnboardingInput input, {
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent(
      'saveOnboarding',
      idempotencyKey,
      () async {
        final profile = _profile();
        final vehicle = input.vehicleType ?? profile.vehicleType;
        final updated = profile.copyWith(
          kind: input.kind,
          serviceCategoryIds: input.serviceCategoryIds,
          serviceAreaIds: input.serviceAreaIds,
        );
        _store(updated);
        // As the server: the services and areas are written by then, and an
        // approved provider's vehicle is not theirs to change.
        if (vehicle == profile.vehicleType) return updated;
        if (profile.overallStatus == KycStepStatus.verified) {
          throw const AppError(ErrorCodes.invalidArgument);
        }
        final withVehicle = updated.copyWith(vehicleType: vehicle);
        _store(withVehicle);
        return withVehicle;
      },
      argsHash:
          '${input.kind}|${input.serviceCategoryIds.join(',')}'
          '|${input.serviceAreaIds.join(',')}|${input.vehicleType}',
    );
  }

  bool _validInput(KycStepKind kind, Object input) => switch (kind) {
    KycStepKind.providerFacial => input is String,
    KycStepKind.policeClearance => input is PoliceClearanceInput,
    KycStepKind.address => input is AddressInput,
    KycStepKind.guarantor => input is GuarantorInput,
    KycStepKind.payoutAccount => input is PayoutAccountInput,
    KycStepKind.vehicleDocuments => input is VehicleDocumentsInput,
    KycStepKind.credentials => input is CredentialsInput,
    // The ID has rules of its own.
    KycStepKind.governmentId ||
    KycStepKind.idDocumentCapture ||
    KycStepKind.customerFacial => false,
  };

  @override
  Future<ProviderKycProfile> submitIdentity(
    IdentityInput input, {
    required String idempotencyKey,
  }) async {
    await gate();
    final id = _checkId(
      input.idType,
      input.idNumber,
      issuingCountry: input.issuingCountry,
    );
    _checkKey(idempotencyKey);
    final me = currentUser.id;
    await idempotent(
      'submit_identity',
      idempotencyKey,
      () async {
        _checkIdFormsToday();
        final details = behavior.idDetailsAsked ? _checkDetails(input) : null;
        final photoPath = input.photoPath;
        final photoStays = _idPhotoStaysFor(id.idType);
        if (photoPath != null) {
          _checkUpload(photoPath);
        } else if (!photoStays && _idHasPhoto(me, id.idType)) {
          throw const AppError(
            ErrorCodes.invalidArgument,
            details: 'photo_path',
          );
        }
        if (_step(KycStepKind.governmentId).status == KycStepStatus.verified &&
            _step(KycStepKind.idDocumentCapture).status ==
                KycStepStatus.verified) {
          throw const AppError(ErrorCodes.kycStepInvalid);
        }
        final number = _fileNumber(id, details);
        // The photo that is on file and good, sent again, stays as it is.
        final photo =
            photoPath == null ||
                (photoStays && photoPath == db.idPhotoFiles[me])
            ? null
            : _filePhoto(photoPath);
        _idFormTaken(<KycStep>[?number, ?photo]);
        return true;
      },
      argsHash: <Object?>[
        ..._contents(id),
        input.photoPath,
        input.firstName,
        input.lastName,
        input.dateOfBirth,
      ].join('|'),
    );
    return _profile();
  }

  /// The number alone, as `submit_identity_document` takes it. It asks for no
  /// photo, also not for another kind of ID than the one on file.
  Future<ProviderKycProfile> _submitIdNumber(
    IdDocumentInput input,
    String idempotencyKey,
  ) async {
    final id = _checkId(input.idType, input.idNumber);
    _checkKey(idempotencyKey);
    await idempotent('submit_identity_document', idempotencyKey, () async {
      _checkIdFormsToday();
      _idFormTaken(<KycStep>[?_fileNumber(id, null)]);
      return true;
    }, argsHash: _contents(id).join('|'));
    return _profile();
  }

  /// What a repeat of the same form is recognised by.
  static List<Object?> _contents(_SentId id) => <Object?>[
    id.idType,
    id.number,
    if (id.issuingCountryGiven) id.issuingCountry else null,
  ];

  /// The photo alone, as `submit_kyc_step` takes it: at any time, and it
  /// counts as no form.
  Future<ProviderKycProfile> _submitIdPhoto(
    String path,
    String idempotencyKey,
  ) async {
    _checkKey(idempotencyKey);
    await idempotent('submit_kyc_step', idempotencyKey, () async {
      _checkUpload(path);
      _file(<KycStep>[_filePhoto(path)]);
      return true;
    }, argsHash: path);
    return _profile();
  }

  /// `private.check_id_number`: a refusal names the answer that is wrong.
  _SentId _checkId(String idType, String idNumber, {String? issuingCountry}) {
    final country = currentUser.countryCode;
    if (country.isEmpty) throw const AppError(ErrorCodes.profileNotFound);
    final kind = simulateIdType(_packOf(currentUser.id), idType);
    if (kind == null) {
      throw const AppError(ErrorCodes.invalidArgument, details: 'id_type');
    }
    final named = (issuingCountry ?? '').trim().toUpperCase();
    final given = named.isNotEmpty && idTypesWithIssuingCountry.contains(kind);
    if (given && IssuingCountry.byCode(named) == null) {
      throw const AppError(
        ErrorCodes.invalidArgument,
        details: 'issuing_country',
      );
    }
    final issuer = given ? named : country;
    final number = simulateIdNumber(issuer, kind, idNumber);
    if (number == null) {
      throw const AppError(ErrorCodes.invalidArgument, details: 'id_number');
    }
    return (
      idType: kind,
      number: number,
      issuingCountry: issuer,
      issuingCountryGiven: given,
    );
  }

  /// `private.check_id_details`.
  MockIdDetails _checkDetails(IdentityInput input) {
    final firstName = simulateLegalName(input.firstName);
    if (firstName == null) {
      throw const AppError(ErrorCodes.invalidArgument, details: 'first_name');
    }
    final lastName = simulateLegalName(input.lastName);
    if (lastName == null) {
      throw const AppError(ErrorCodes.invalidArgument, details: 'last_name');
    }
    final born = input.dateOfBirth;
    if (born == null || !simulateIsProviderAge(born, serverNow())) {
      throw const AppError(
        ErrorCodes.invalidArgument,
        details: 'date_of_birth',
      );
    }
    return (firstName: firstName, lastName: lastName, dateOfBirth: born);
  }

  void _checkKey(String key) {
    if (key.length < 16 || key.length > 128) {
      throw const AppError(ErrorCodes.idempotencyKeyInvalid);
    }
  }

  /// `private.check_kyc_files`: a file of the person's own that is there.
  void _checkUpload(String path) {
    if (path.split('/').first != currentUser.id) {
      throw const AppError(ErrorCodes.invalidArgument);
    }
    if (!db.uploadedObjects.containsKey(path)) {
      throw const AppError(ErrorCodes.uploadNotFound);
    }
  }

  static const int _idFormsADay = 10;

  String get _idFormsKey =>
      '${currentUser.id} ${serverNow().toIso8601String().substring(0, 10)}';

  void _checkIdFormsToday() {
    if ((db.idFormsTaken[_idFormsKey] ?? 0) >= _idFormsADay) {
      throw const AppError(ErrorCodes.rateLimited);
    }
  }

  void _idFormTaken(List<KycStep> changed) {
    db.idFormsTaken.update(_idFormsKey, (int n) => n + 1, ifAbsent: () => 1);
    _file(changed);
  }

  /// The pack the person's form was made from ([MockBootstrapRepository]).
  CountryPack _packOf(String userId) =>
      db.countryPacks[db.users[userId]?.countryCode] ?? db.countryPacks['NG']!;

  /// Whether a kind of ID has a photo. No server takes one without it yet, so
  /// a pack that says so (`id_type_details`) is ahead of it.
  bool _idHasPhoto(String userId, String? idType) =>
      idType == null || _packOf(userId).idTypeNeedsPhoto(idType);

  KycStep _step(KycStepKind kind) => _profile().steps.firstWhere(
    (KycStep s) => s.kind == kind,
    orElse: () => KycStep(
      kind: kind,
      status: KycStepStatus.notStarted,
      attemptCount: 0,
      isRequired: false,
    ),
  );

  /// The kind of ID whose number is on file. One that was refused or never
  /// sent is not.
  String? get _kindOnFile {
    final step = _step(KycStepKind.governmentId);
    return switch (step.status) {
      KycStepStatus.notStarted || KycStepStatus.rejected => null,
      _ => step.idType,
    };
  }

  /// Whether the photo on file is good for an ID of this kind, so that the
  /// number can come without one. While a number is on file, the photo is the
  /// photo of that kind of ID.
  bool _idPhotoStaysFor(String idType) {
    final photo = _step(KycStepKind.idDocumentCapture).status;
    final files = db.idPhotoFiles;
    final me = currentUser.id;
    final onFile = _kindOnFile;
    return (photo == KycStepStatus.inReview ||
            photo == KycStepStatus.verified) &&
        !(files.containsKey(me) && files[me] == null) &&
        (_step(KycStepKind.governmentId).status == KycStepStatus.verified ||
            onFile == null ||
            onFile == idType);
  }

  /// `private.store_id_number`: puts the number on file and answers the step
  /// as it is then, or null when nothing about it is new to an officer.
  KycStep? _fileNumber(_SentId id, MockIdDetails? details) {
    final step = _step(KycStepKind.governmentId);
    final me = currentUser.id;
    final country = currentUser.countryCode;

    bool sameNumber(MockIdentityDocument d) =>
        d.number == id.number &&
        simulateIdRegister(d.issuingCountry, d.idType) ==
            simulateIdRegister(id.issuingCountry, id.idType);
    // One ID, one account. Where only one of the two names a country, the
    // countries of the two accounts count.
    bool sameId(String holder, MockIdentityDocument d) =>
        sameNumber(d) &&
        (d.issuingCountry == id.issuingCountry ||
            (d.issuingCountryGiven != id.issuingCountryGiven &&
                (d.accountCountry == country ||
                    db.users[holder]?.countryCode == country)));
    final others = <MapEntry<String, MockIdentityDocument>>[
      for (final entry in db.identityDocuments.entries)
        if (entry.key != me) entry,
    ];

    final approved = step.status == KycStepStatus.verified;
    final onFile = _kindOnFile == null ? null : db.identityDocuments[me];
    final mine = onFile != null && sameId(me, onFile) ? onFile : null;
    // An approved number stays. The answer is the same whether somebody else
    // has the number that was sent or nobody.
    if (approved && mine == null) {
      throw const AppError(ErrorCodes.kycStepInvalid);
    }
    if (mine == null && others.any((e) => sameId(e.key, e.value))) {
      throw const AppError(ErrorCodes.identityAlreadyRegistered);
    }
    final renamed = mine != null && details != null && mine.details != details;
    if (approved &&
        (mine!.idType != id.idType || (renamed && mine.details != null))) {
      throw const AppError(ErrorCodes.kycStepInvalid);
    }

    final named = id.issuingCountryGiven && !approved;
    final kept = (
      idType: id.idType,
      number: id.number,
      issuingCountry: mine == null || named
          ? id.issuingCountry
          : mine.issuingCountry,
      issuingCountryGiven: named || (mine?.issuingCountryGiven ?? false),
      accountCountry: mine?.accountCountry ?? country,
      details: approved ? mine!.details : details ?? mine?.details,
    );
    // Somebody else's, under the country that was named just now.
    if (others.any(
      (e) =>
          sameNumber(e.value) && e.value.issuingCountry == kept.issuingCountry,
    )) {
      throw const AppError(ErrorCodes.identityAlreadyRegistered);
    }
    db.identityDocuments[me] = kept;

    final waits =
        step.status == KycStepStatus.inReview ||
        step.status == KycStepStatus.inProgress;
    final unchanged =
        mine != null &&
        mine.idType == kept.idType &&
        mine.issuingCountry == kept.issuingCountry &&
        !renamed;
    if (approved || (waits && unchanged)) return null;
    return _sentNow(step).copyWith(idType: kept.idType);
  }

  /// `private.store_kyc_files`, for the photo of the ID.
  KycStep _filePhoto(String path) {
    db.idPhotoFiles[currentUser.id] = path;
    return _sentNow(_step(KycStepKind.idDocumentCapture));
  }

  KycStep _sentNow(KycStep step) => step.copyWith(
    status: KycStepStatus.inReview,
    attemptCount: step.attemptCount + 1,
    submittedAt: clock.now(),
    reviewedAt: null,
    rejectionReasonKey: null,
  );

  /// Files the changed halves of the ID in one go, and an officer looks at it
  /// after a while. A refused or lapsed standing is worked out again
  /// (`private.refresh_refused_verification`).
  void _file(List<KycStep> changed) {
    if (changed.isNotEmpty) {
      _replaceSteps(_profile(), changed);
      _reviewLater(<KycStepKind>[
        KycStepKind.idDocumentCapture,
        KycStepKind.governmentId,
      ]);
    }
    final standing = currentUser.providerVerification;
    if (standing == VerificationStatus.rejected ||
        standing == VerificationStatus.expired) {
      _refreshStanding(_profile());
    }
  }

  /// What staff do with a step of the signed-in person, for the demo and for
  /// tests: approve it, refuse it or take its approval back with a
  /// [reasonKey], or find that it ran out ([KycStepStatus.expired]). A
  /// refused ID number goes off file together with its kind, and the
  /// account's standing follows.
  ProviderKycProfile decideStep(
    KycStepKind kind,
    KycStepStatus outcome, {
    String? reasonKey,
  }) {
    final now = _step(kind).status;
    if (outcome == KycStepStatus.verified && now == KycStepStatus.inProgress) {
      // There is no photo to hold the number against.
      throw const AppError(ErrorCodes.kycIncomplete);
    }
    return _refreshStanding(_decide(currentUser.id, kind, outcome, reasonKey));
  }

  ProviderKycProfile _decide(
    String userId,
    KycStepKind kind,
    KycStepStatus outcome, [
    String? reasonKey,
  ]) {
    final profile = db.kycProfiles[userId]!;
    final refused = outcome == KycStepStatus.rejected;
    if (refused && kind == KycStepKind.governmentId) {
      db.identityDocuments.remove(userId);
    }
    return _replaceSteps(profile, <KycStep>[
      for (final step in profile.steps)
        if (step.kind == kind)
          step.copyWith(
            status: outcome,
            reviewedAt: clock.now(),
            rejectionReasonKey: refused ? reasonKey : null,
            idType: refused ? null : step.idType,
          ),
    ]);
  }

  /// `private.refresh_verification`, from the steps the country asks for. The
  /// profile's overall status is the standing in the words of a step.
  ProviderKycProfile _refreshStanding(ProviderKycProfile profile) {
    final asked = <KycStepStatus>[
      for (final s in profile.steps)
        if (s.isRequired) s.status,
    ];
    const answered = <KycStepStatus>{
      KycStepStatus.inProgress,
      KycStepStatus.inReview,
      KycStepStatus.verified,
    };
    final VerificationStatus standing;
    final KycStepStatus overall;
    if (asked.contains(KycStepStatus.expired)) {
      standing = VerificationStatus.expired;
      overall = KycStepStatus.expired;
    } else if (asked.every((s) => s == KycStepStatus.verified)) {
      standing = VerificationStatus.verified;
      overall = KycStepStatus.verified;
    } else if (asked.contains(KycStepStatus.rejected)) {
      standing = VerificationStatus.rejected;
      overall = KycStepStatus.rejected;
    } else if (asked.contains(KycStepStatus.inReview) &&
        asked.every(answered.contains)) {
      standing = VerificationStatus.inReview;
      overall = KycStepStatus.inReview;
    } else {
      standing = asked.any((s) => s != KycStepStatus.notStarted)
          ? VerificationStatus.pending
          : VerificationStatus.unverified;
      overall = _rollup(profile, profile.steps);
    }
    final user = db.users[profile.userId]!;
    db.users[user.id] = user.copyWith(providerVerification: standing);
    final updated = profile.copyWith(overallStatus: overall);
    _store(updated);
    return updated;
  }

  /// Approves what is still in review of [kinds] once the review time is
  /// over. A later submission starts the time again.
  void _reviewLater(List<KycStepKind> kinds) {
    final userId = currentUser.id;
    final key = (userId, kinds.last);
    _reviewTimers[key]?.cancel();
    _reviewTimers[key] = Timer(behavior.kycReviewDelay, () {
      for (final kind in kinds) {
        final waits =
            db.kycProfiles[userId]?.steps.any(
              (KycStep s) =>
                  s.kind == kind && s.status == KycStepStatus.inReview,
            ) ??
            false;
        if (waits) _decide(userId, kind, KycStepStatus.verified);
      }
    });
  }

  @override
  Future<ProviderKycProfile> submitStep(
    KycStepKind kind,
    Object input, {
    required String idempotencyKey,
  }) async {
    await gate();
    switch ((kind, input)) {
      case (KycStepKind.governmentId, final IdDocumentInput id):
        return _submitIdNumber(id, idempotencyKey);
      case (KycStepKind.idDocumentCapture, IdPhotoInput(:final uploadRef)) ||
          (
            KycStepKind.idDocumentCapture,
            IdDocumentInput(uploadRef: final String uploadRef),
          ):
        return _submitIdPhoto(uploadRef, idempotencyKey);
      case _:
        break;
    }
    return idempotent('submitStep:$kind', idempotencyKey, () async {
      final profile = _profile();
      final index = profile.steps.indexWhere((KycStep s) => s.kind == kind);
      if (index < 0 || !_validInput(kind, input)) {
        throw const AppError(ErrorCodes.kycStepInvalid);
      }
      final step = profile.steps[index];
      if (step.status == KycStepStatus.inReview ||
          step.status == KycStepStatus.verified) {
        throw const AppError(ErrorCodes.kycStepInvalid);
      }
      final now = clock.now();
      // "Server-side" document validation: an expired police clearance
      // certificate is rejected with a localizable reason key.
      if (kind == KycStepKind.policeClearance &&
          (input as PoliceClearanceInput).expiryDate.isBefore(now)) {
        final rejected = step.copyWith(
          status: KycStepStatus.rejected,
          submittedAt: now,
          reviewedAt: now,
          rejectionReasonKey: 'kycRejectPoliceClearanceExpired',
          attemptCount: step.attemptCount + 1,
        );
        return _replaceSteps(profile, <KycStep>[rejected]);
      }
      final updated = _replaceSteps(profile, <KycStep>[
        step.copyWith(
          status: KycStepStatus.inReview,
          submittedAt: now,
          attemptCount: step.attemptCount + 1,
        ),
      ]);
      _reviewLater(<KycStepKind>[kind]);
      return updated;
    }, argsHash: '${input.hashCode}');
  }

  @override
  Future<PayoutAccountResult> resolvePayoutAccount(
    PayoutAccountInput input,
  ) async {
    await gate();
    final match = !input.accountNumber.endsWith('00');
    final last4 = input.accountNumber.length > 4
        ? input.accountNumber.substring(input.accountNumber.length - 4)
        : input.accountNumber;
    return PayoutAccountResult(
      bankCode: input.bankCode,
      maskedAccountNumber: '••••$last4',
      resolvedName: match ? currentUser.displayName : 'Chukwuemeka Okafor',
      nameMatch: match,
    );
  }

  Set<KycStepKind> _requiredSteps(ProviderKycProfile profile) {
    final required = <KycStepKind>{
      KycStepKind.governmentId,
      KycStepKind.idDocumentCapture,
      KycStepKind.policeClearance,
      KycStepKind.guarantor,
      KycStepKind.payoutAccount,
    };
    final vehicle = profile.vehicleType;
    if (vehicle != null && _motorized.contains(vehicle)) {
      required.add(KycStepKind.vehicleDocuments);
    }
    return required;
  }

  @override
  Future<ProviderKycProfile> submitForReview({
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('submitForReview', idempotencyKey, () async {
      final profile = _profile();
      final required = _requiredSteps(profile);
      final incomplete = profile.steps.where(
        (KycStep s) =>
            required.contains(s.kind) &&
            s.status != KycStepStatus.verified &&
            s.status != KycStepStatus.inReview,
      );
      if (incomplete.isNotEmpty) {
        throw const AppError(ErrorCodes.kycIncomplete);
      }
      final updated = profile.copyWith(
        overallStatus: KycStepStatus.inReview,
        submittedForReviewAt: clock.now(),
      );
      _store(updated);
      final user = currentUser;
      db.users[user.id] = user.copyWith(
        providerVerification: VerificationStatus.inReview,
      );
      return updated;
    });
  }

  ProviderKycProfile _replaceSteps(
    ProviderKycProfile profile,
    List<KycStep> changed,
  ) {
    final steps = _numberWithPhoto(profile.userId, <KycStep>[
      for (final s in profile.steps)
        changed.where((KycStep c) => c.kind == s.kind).firstOrNull ?? s,
    ]);
    final updated = profile.copyWith(
      steps: steps,
      overallStatus: _rollup(profile, steps),
    );
    _store(updated);
    return updated;
  }

  /// A number is with an officer only while its photo is there. Until then it
  /// reads in-progress, as `get_my_kyc_profile` answers.
  List<KycStep> _numberWithPhoto(String userId, List<KycStep> steps) {
    final photo = steps
        .where((KycStep s) => s.kind == KycStepKind.idDocumentCapture)
        .firstOrNull
        ?.status;
    final photoThere =
        photo == null ||
        photo == KycStepStatus.inReview ||
        photo == KycStepStatus.verified;
    return <KycStep>[
      for (final s in steps)
        if (s.kind == KycStepKind.governmentId &&
            (s.status == KycStepStatus.inReview ||
                s.status == KycStepStatus.inProgress))
          s.copyWith(
            status: photoThere || !_idHasPhoto(userId, s.idType)
                ? KycStepStatus.inReview
                : KycStepStatus.inProgress,
          )
        else
          s,
    ];
  }

  KycStepStatus _rollup(ProviderKycProfile profile, List<KycStep> steps) {
    if (steps.any((KycStep s) => s.status == KycStepStatus.rejected)) {
      return KycStepStatus.rejected;
    }
    // Once submitted, officer review owns the overall status.
    if (profile.submittedForReviewAt != null) return KycStepStatus.inReview;
    if (steps.every((KycStep s) => s.status == KycStepStatus.notStarted)) {
      return KycStepStatus.notStarted;
    }
    if (steps.any((KycStep s) => s.status == KycStepStatus.inReview)) {
      return KycStepStatus.inReview;
    }
    if (steps.every((KycStep s) => s.status == KycStepStatus.verified)) {
      return KycStepStatus.verified;
    }
    return KycStepStatus.inProgress;
  }

  void _store(ProviderKycProfile changed) {
    final required = _requiredSteps(changed);
    final profile = changed.copyWith(
      steps: <KycStep>[
        for (final s in changed.steps)
          s.copyWith(isRequired: required.contains(s.kind)),
      ],
    );
    db.kycProfiles[profile.userId] = profile;
    db.kycEvents.add(profile);
  }
}

/// ---------------------------------------------------------------------------
/// M5: disputes, support, promos, settings
/// ---------------------------------------------------------------------------

class MockDisputeRepository extends _MockRepo implements DisputeRepository {
  MockDisputeRepository(super.db, super.behavior);

  /// States in which a party can still open a dispute (payment held or the
  /// job is being executed / just completed).
  static const Set<JobStatus> _disputable = <JobStatus>{
    JobStatus.paidHeld,
    JobStatus.assigned,
    JobStatus.enRoute,
    JobStatus.arrived,
    JobStatus.inProgress,
    JobStatus.completedByProvider,
    JobStatus.confirmed,
  };

  /// Each side's window from opening, before an officer's question extends
  /// it (the server's default is configuration; this is the mock's).
  static const Duration evidenceWindow = Duration(hours: 48);

  /// Photos per side per dispute, as the bucket and the RPC both enforce.
  static const int maxPhotos = 10;

  JobRequest _participantJob(String jobId) {
    final user = currentUser;
    final job = db.requests[jobId];
    if (job == null) throw const AppError(ErrorCodes.unknown);
    if (job.customerId != user.id && !job.isRunBy(user.id)) {
      throw const AppError(ErrorCodes.permissionDenied);
    }
    return job;
  }

  DisputeRole? _roleIn(Dispute dispute, String userId) {
    final job = db.requests[dispute.jobId];
    if (job == null) return null;
    if (job.customerId == userId) return DisputeRole.customer;
    if (job.isRunBy(userId)) return DisputeRole.provider;
    return null;
  }

  Dispute _caseById(String disputeId) {
    for (final Dispute d in db.disputes.values) {
      if (d.id == disputeId && _roleIn(d, currentUser.id) != null) return d;
    }
    // A stranger gets the same answer as a dispute that does not exist.
    throw const AppError(ErrorCodes.disputeNotFound);
  }

  /// The side's window: the later of the default and any question to it.
  DateTime _dueFor(Dispute dispute, DisputeRole role) {
    var due = dispute.createdAt.add(evidenceWindow);
    for (final (DisputeRole to, DisputeInfoRequest r)
        in db.disputeInfoRequests[dispute.id] ??
            const <(DisputeRole, DisputeInfoRequest)>[]) {
      final asked = r.dueAt;
      if (to == role && asked != null && asked.isAfter(due)) due = asked;
    }
    return due;
  }

  /// What `get_my_dispute` answers this person: their side, their own
  /// evidence, a count of the other side's, and only their own amounts.
  Dispute _view(Dispute dispute) {
    final user = currentUser;
    final role = _roleIn(dispute, user.id) ?? DisputeRole.customer;
    final filed =
        db.disputeEvidence[dispute.id] ?? const <(String, DisputeEvidence)>[];
    final mine = <DisputeEvidence>[
      for (final (String by, DisputeEvidence item) in filed)
        if (by == user.id) item,
    ];
    final active =
        dispute.status == DisputeStatus.open ||
        dispute.status == DisputeStatus.inReview;
    final due = _dueFor(dispute, role);
    final open = active && serverNow().isBefore(due);
    final photos = mine.where((DisputeEvidence e) => e.storagePath != null);
    final outcome = dispute.outcome;
    final paths = <String>[
      for (final DisputeEvidence e in mine)
        if (e.storagePath != null) e.storagePath!,
    ];
    return dispute.copyWith(
      evidencePaths: paths.isEmpty ? null : paths,
      myRole: role,
      openedByMe: dispute.openedBy == user.id,
      // As the server decides it: neither side of the job opened it.
      openedByStaff:
          dispute.openedBy != null &&
          _roleIn(dispute, dispute.openedBy!) == null,
      outcome: outcome == null
          ? null
          : role == DisputeRole.customer
          ? outcome.copyWith(providerReceived: null)
          : outcome.copyWith(
              serviceChargeReturned: null,
              customerReturned: null,
            ),
      myEvidence: mine,
      otherSideEvidenceCount: filed.length - mine.length,
      infoRequests: <DisputeInfoRequest>[
        for (final (DisputeRole to, DisputeInfoRequest r)
            in db.disputeInfoRequests[dispute.id] ??
                const <(DisputeRole, DisputeInfoRequest)>[])
          if (to == role) r,
      ],
      evidenceDueAt: open ? due : null,
      canSubmitEvidence: open,
      canWithdraw:
          dispute.openedBy == user.id && dispute.status == DisputeStatus.open,
      photoSlotsLeft: math.max(0, maxPhotos - photos.length),
    );
  }

  @override
  Future<List<Dispute>> getMyDisputes() async {
    await gate();
    final user = currentUser;
    final mine =
        db.disputes.values
            .where((Dispute d) => _roleIn(d, user.id) != null)
            .toList()
          ..sort((Dispute a, Dispute b) => b.createdAt.compareTo(a.createdAt));
    return mine.map(_view).toList(growable: false);
  }

  @override
  Future<Dispute> getDispute(String disputeId) async {
    await gate();
    return _view(_caseById(disputeId));
  }

  @override
  Stream<Dispute?> watchDispute(String jobId) {
    late StreamController<Dispute?> controller;
    StreamSubscription<Dispute>? sub;
    Dispute? viewOf(Dispute? d) =>
        d == null || _roleIn(d, currentUser.id) == null ? null : _view(d);
    controller = StreamController<Dispute?>(
      onListen: () {
        controller.add(viewOf(db.disputes[jobId]));
        sub = db.disputeEvents.stream
            .where((Dispute d) => d.jobId == jobId)
            .listen((Dispute d) => controller.add(viewOf(d)));
      },
      onCancel: () {
        unawaited(sub?.cancel());
        unawaited(controller.close());
      },
    );
    return controller.stream;
  }

  @override
  Future<Dispute> openDispute({
    required String jobId,
    required String reasonKey,
    required String idempotencyKey,
    String? details,
    List<String> evidencePaths = const <String>[],
  }) async {
    await gate();
    final opened = await idempotent(
      'openDispute:$jobId',
      idempotencyKey,
      () async {
        final user = currentUser;
        final job = _participantJob(jobId);
        // One dispute per job: re-opening returns the existing one.
        final existing = db.disputes[jobId];
        if (existing != null) return existing;
        if (!_disputable.contains(job.status)) {
          throw const AppError(ErrorCodes.invalidState);
        }
        final dispute = Dispute(
          id: _mockId('disp'),
          jobId: jobId,
          openedBy: user.id,
          reasonKey: reasonKey,
          status: DisputeStatus.open,
          createdAt: serverNow(),
          details: details,
          slaDeadline: serverNow().add(const Duration(hours: 24)),
        );
        for (final path in evidencePaths) {
          _file(dispute.id, user.id, 'photo', storagePath: path);
        }
        _store(dispute);
        final disputed = job.copyWith(status: JobStatus.disputed);
        db.requests[jobId] = disputed;
        db.jobEvents.add(disputed);
        _scheduleResolution(dispute.id);
        return dispute;
      },
      argsHash: '$reasonKey|${details ?? ''}|${evidencePaths.join(',')}',
    );
    return _view(db.disputes[jobId] ?? opened);
  }

  /// Checks a filing as `submit_dispute_evidence` does, in its order.
  Dispute _openForEvidence(String disputeId, {required bool photo}) {
    final dispute = _caseById(disputeId);
    if (dispute.status != DisputeStatus.open &&
        dispute.status != DisputeStatus.inReview) {
      throw const AppError(ErrorCodes.invalidState);
    }
    final view = _view(dispute);
    if (!view.canSubmitEvidence) {
      throw const AppError(ErrorCodes.evidenceWindowClosed);
    }
    if (photo && view.photoSlotsLeft <= 0) {
      throw const AppError(ErrorCodes.evidenceLimitReached);
    }
    return dispute;
  }

  void _file(
    String disputeId,
    String userId,
    String kind, {
    String? storagePath,
    String? note,
  }) {
    final items = db.disputeEvidence.putIfAbsent(
      disputeId,
      () => <(String, DisputeEvidence)>[],
    );
    items.add((
      userId,
      DisputeEvidence(
        id: _mockId('dev'),
        kind: kind,
        storagePath: storagePath,
        note: note,
        createdAt: serverNow(),
      ),
    ));
  }

  @override
  Future<void> submitEvidencePhoto({
    required String disputeId,
    required String clientUuid,
    required List<int> bytes,
    required String contentType,
  }) async {
    await gate();
    final user = currentUser;
    final extension = switch (contentType) {
      'image/jpeg' => 'jpg',
      'image/png' => 'png',
      'image/webp' => 'webp',
      _ => throw const AppError(ErrorCodes.invalidArgument),
    };
    final path = '$disputeId/${user.id}/$clientUuid.$extension';
    await idempotent(
      'submitDisputeEvidence',
      'dispute.evidence:$disputeId:$clientUuid',
      () async {
        final dispute = _openForEvidence(disputeId, photo: true);
        // The same file filed twice is one piece of evidence.
        final filed = db.disputeEvidence[disputeId] ?? const [];
        if (!filed.any((e) => e.$2.storagePath == path)) {
          _file(dispute.id, user.id, 'photo', storagePath: path);
        }
        db.disputeEvents.add(dispute);
        return path;
      },
      argsHash: '$disputeId|photo',
    );
  }

  @override
  Future<void> submitEvidenceNote({
    required String disputeId,
    required String note,
    required String idempotencyKey,
  }) async {
    await gate();
    final text = note.trim();
    if (text.isEmpty) throw const AppError(ErrorCodes.invalidArgument);
    await idempotent('submitDisputeEvidence', idempotencyKey, () async {
      final dispute = _openForEvidence(disputeId, photo: false);
      _file(dispute.id, currentUser.id, 'note', note: text);
      db.disputeEvents.add(dispute);
      return disputeId;
    }, argsHash: '$disputeId|note');
  }

  @override
  Future<void> withdrawDispute({
    required String disputeId,
    required String idempotencyKey,
  }) async {
    await gate();
    await idempotent('withdrawDispute', idempotencyKey, () async {
      final dispute = _caseById(disputeId);
      if (dispute.openedBy != currentUser.id) {
        throw const AppError(ErrorCodes.disputeNotFound);
      }
      if (dispute.status != DisputeStatus.open) {
        throw const AppError(ErrorCodes.invalidState);
      }
      _store(dispute.copyWith(status: DisputeStatus.withdrawn));
      // The job goes back to where it was frozen from; the mock's disputes
      // are opened on finished work, so that is `confirmed`.
      final job = db.requests[dispute.jobId];
      if (job != null && job.status == JobStatus.disputed) {
        final restored = job.copyWith(status: JobStatus.confirmed);
        db.requests[job.id] = restored;
        db.jobEvents.add(restored);
      }
      return disputeId;
    }, argsHash: disputeId);
  }

  /// The mock "ops team": after `behavior.disputeResolveDelay` the dispute
  /// resolves with a 50% partial refund, the provider found at fault, so the
  /// whole service charge goes back too — job → REFUNDED, payment →
  /// PARTIALLY_REFUNDED. All amounts are server-decided.
  void _scheduleResolution(String disputeId) {
    Timer(behavior.disputeResolveDelay, () {
      final entry = db.disputes.entries.where(
        (MapEntry<String, Dispute> e) => e.value.id == disputeId,
      );
      if (entry.isEmpty) return;
      final current = entry.first.value;
      if (current.status != DisputeStatus.open &&
          current.status != DisputeStatus.inReview) {
        return;
      }
      final job = db.requests[current.jobId];
      final agreed = job?.agreedPrice;
      final paymentId = db.paymentByJob[current.jobId];
      final payment = paymentId == null ? null : db.payments[paymentId];
      final currency = agreed?.currencyCode ?? 'NGN';
      final refund = agreed == null
          ? null
          : Money(agreed.minorUnits ~/ 2, currency);
      final charge = payment?.serviceCharge?.minorUnits ?? 0;
      final kept = agreed == null || refund == null
          ? 0
          : agreed.minorUnits - refund.minorUnits;
      final commission = (kept * 1250) ~/ 10000;
      final resolved = current.copyWith(
        status: DisputeStatus.resolved,
        resolutionNoteKey: 'disputeResolvedPartialRefund',
        refundAmount: refund,
        outcome: DisputeOutcome(
          resolutionKey: 'partial_refund',
          partyReason:
              'The documents were delivered late and to the wrong desk, '
              'so half the price goes back.',
          fault: DisputeFault.provider,
          resolvedAt: serverNow(),
          refundOnJob: refund,
          serviceChargeReturned: Money(charge, currency),
          customerReturned: Money((refund?.minorUnits ?? 0) + charge, currency),
          providerReceived: Money(kept - commission, currency),
        ),
      );
      _store(resolved);
      if (job != null) {
        final refunded = job.copyWith(status: JobStatus.refunded);
        db.requests[job.id] = refunded;
        db.jobEvents.add(refunded);
      }
      if (payment != null && payment.status == PaymentStatus.held) {
        final refunded = payment.copyWith(
          status: PaymentStatus.partiallyRefunded,
        );
        db.payments[payment.id] = refunded;
        db.paymentEvents.add(refunded);
      }
    });
  }

  void _store(Dispute dispute) {
    db.disputes[dispute.jobId] = dispute;
    db.disputeEvents.add(dispute);
  }
}

class MockSupportRepository extends _MockRepo implements SupportRepository {
  MockSupportRepository(super.db, super.behavior);

  List<SupportTicket> _sorted() {
    final list = db.tickets.values.toList()
      ..sort(
        (SupportTicket a, SupportTicket b) =>
            b.createdAt.compareTo(a.createdAt),
      );
    return list;
  }

  @override
  Future<List<SupportTicket>> getTickets() async {
    await gate();
    return _sorted();
  }

  @override
  Stream<List<SupportTicket>> watchTickets() {
    late StreamController<List<SupportTicket>> controller;
    StreamSubscription<SupportTicket>? sub;
    controller = StreamController<List<SupportTicket>>(
      onListen: () {
        controller.add(_sorted());
        sub = db.supportEvents.stream.listen(
          (SupportTicket _) => controller.add(_sorted()),
        );
      },
      onCancel: () {
        unawaited(sub?.cancel());
        unawaited(controller.close());
      },
    );
    return controller.stream;
  }

  @override
  Future<SupportTicket> createTicket({
    required String subject,
    required String body,
    required String idempotencyKey,
    String? jobId,
  }) async {
    await gate();
    return idempotent('createTicket', idempotencyKey, () async {
      bool fits(String text, int max) =>
          text.trim().isNotEmpty && text.trim().length <= max;
      if (!fits(subject, supportSubjectMax) || !fits(body, supportBodyMax)) {
        throw const AppError(ErrorCodes.invalidArgument);
      }
      // A ticket names one of the person's own errands, or none.
      final job = db.requests[jobId];
      if (jobId != null &&
          job?.customerId != currentUser.id &&
          !(job?.isRunBy(currentUser.id) ?? false)) {
        throw const AppError(ErrorCodes.requestNotFound);
      }
      final now = serverNow();
      final ticket = SupportTicket(
        id: _mockId('ticket'),
        subject: subject,
        status: SupportTicketStatus.open,
        createdAt: now,
        messages: <SupportMessage>[
          SupportMessage(
            id: 'tmsg-${now.microsecondsSinceEpoch}',
            body: body,
            fromUser: true,
            createdAt: now,
          ),
        ],
        jobId: jobId,
      );
      db.tickets[ticket.id] = ticket;
      db.supportEvents.add(ticket);
      _scheduleTriageReply(ticket.id);
      return ticket;
    }, argsHash: '$subject|$body|$jobId');
  }

  @override
  Future<SupportTicket> replyToTicket(
    String ticketId,
    String body, {
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('replyTicket:$ticketId', idempotencyKey, () async {
      final ticket = db.tickets[ticketId];
      if (ticket == null) throw const AppError(ErrorCodes.unknown);
      final now = serverNow();
      final updated = ticket.copyWith(
        status: SupportTicketStatus.awaitingUser,
        messages: <SupportMessage>[
          ...ticket.messages,
          SupportMessage(
            id: 'tmsg-${now.microsecondsSinceEpoch}',
            body: body,
            fromUser: true,
            createdAt: now,
          ),
        ],
      );
      db.tickets[ticketId] = updated;
      db.supportEvents.add(updated);
      _scheduleTriageReply(ticketId);
      return updated;
    }, argsHash: body);
  }

  /// AI first-line triage answers every user message after
  /// `behavior.supportTriageDelay` (spec: help center AI triage).
  void _scheduleTriageReply(String ticketId) {
    Timer(behavior.supportTriageDelay, () {
      final ticket = db.tickets[ticketId];
      if (ticket == null) return;
      final now = serverNow();
      final updated = ticket.copyWith(
        status: SupportTicketStatus.awaitingUser,
        messages: <SupportMessage>[
          ...ticket.messages,
          SupportMessage(
            id: 'tmsg-${now.microsecondsSinceEpoch}-ai',
            body:
                'Thanks. I have logged this and shared the relevant details '
                'with our support team. A human agent will follow up if '
                'anything else is needed.',
            fromUser: false,
            aiTriage: true,
            createdAt: now,
          ),
        ],
      );
      db.tickets[ticketId] = updated;
      db.supportEvents.add(updated);
    });
  }
}

class MockPromoRepository extends _MockRepo implements PromoRepository {
  MockPromoRepository(super.db, super.behavior);

  @override
  Future<List<Promo>> getPromos() async {
    await gate();
    final list = db.promos.values.toList()
      ..sort((Promo a, Promo b) => b.expiresAt.compareTo(a.expiresAt));
    return list;
  }

  @override
  Future<Promo> redeemPromo(
    String code, {
    required String idempotencyKey,
  }) async {
    await gate();
    final normalized = code.trim().toUpperCase();
    return idempotent('redeemPromo', idempotencyKey, () async {
      final promo = db.promos[normalized];
      // Validity is a server decision: unknown, expired or already-redeemed
      // codes all fail with the same error code.
      if (promo == null ||
          promo.redeemed ||
          promo.expiresAt.isBefore(serverNow())) {
        throw const AppError(ErrorCodes.promoInvalid);
      }
      final redeemed = promo.copyWith(redeemed: true);
      db.promos[normalized] = redeemed;
      return redeemed;
    }, argsHash: normalized);
  }
}

class MockSettingsRepository extends _MockRepo implements SettingsRepository {
  MockSettingsRepository(super.db, super.behavior);

  static const int maxTrustedContacts = 5;

  static const NotificationPreferences _defaultPrefs = NotificationPreferences(
    push: true,
    sms: false,
    email: false,
    marketing: false,
  );

  @override
  Future<NotificationPreferences> getNotificationPreferences() async {
    await gate();
    return db.notificationPrefs[behavior.currentUserId] ?? _defaultPrefs;
  }

  @override
  Future<NotificationPreferences> updateNotificationPreferences(
    NotificationPreferences preferences, {
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('updateNotifPrefs', idempotencyKey, () async {
      db.notificationPrefs[behavior.currentUserId] = preferences;
      return preferences;
    }, argsHash: preferences.toString());
  }

  @override
  Future<List<TrustedContact>> getTrustedContacts() async {
    await gate();
    return List<TrustedContact>.unmodifiable(
      db.trustedContacts[behavior.currentUserId] ?? const <TrustedContact>[],
    );
  }

  @override
  Future<TrustedContact> addTrustedContact({
    required String name,
    required String phoneE164,
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('addTrustedContact', idempotencyKey, () async {
      // As `private.normalise_phone`: a number without its country's code is
      // refused, not completed.
      if (!RegExp(r'^\+[1-9][0-9]{6,14}$').hasMatch(phoneE164)) {
        throw const AppError(ErrorCodes.invalidArgument);
      }
      final list = db.trustedContacts.putIfAbsent(
        behavior.currentUserId,
        () => <TrustedContact>[],
      );
      if (list.length >= maxTrustedContacts) {
        throw const AppError(ErrorCodes.invalidState);
      }
      final contact = TrustedContact(
        id: _mockId('tc'),
        name: name,
        phoneE164: phoneE164,
      );
      list.add(contact);
      return contact;
    }, argsHash: '$name|$phoneE164');
  }

  @override
  Future<void> removeTrustedContact(
    String contactId, {
    required String idempotencyKey,
  }) async {
    await gate();
    // `idempotent` stores non-null results, so the void removal returns a
    // sentinel bool that is discarded.
    await idempotent(
      'removeTrustedContact:$contactId',
      idempotencyKey,
      () async {
        db.trustedContacts[behavior.currentUserId]?.removeWhere(
          (TrustedContact c) => c.id == contactId,
        );
        return true;
      },
    );
  }

  @override
  Future<DateTime> requestAccountDeletion({
    required String idempotencyKey,
  }) async {
    await gate();
    // Mirrors request_account_deletion: 30 days out, and asking twice
    // returns the first date rather than scheduling a second deletion.
    return idempotent('requestAccountDeletion', idempotencyKey, () async {
      final userId = behavior.currentUserId;
      return db.deletionScheduled[userId] ??= serverNow().add(
        const Duration(days: 30),
      );
    });
  }

  @override
  Future<bool> cancelAccountDeletion({required String idempotencyKey}) async {
    await gate();
    return idempotent(
      'cancelAccountDeletion',
      idempotencyKey,
      () async => db.deletionScheduled.remove(behavior.currentUserId) != null,
    );
  }

  @override
  Future<String> requestDataExport({required String idempotencyKey}) async {
    await gate();
    return idempotent(
      'requestDataExport',
      idempotencyKey,
      () async => _mockId('export'),
    );
  }
}

/// ---------------------------------------------------------------------------
/// M6: provider tools + business console
/// ---------------------------------------------------------------------------

class MockProviderToolsRepository extends _MockRepo
    implements ProviderToolsRepository {
  MockProviderToolsRepository(super.db, super.behavior);

  String get _providerId => currentUser.id;

  @override
  Future<List<AvailabilitySlot>> getAvailability() async {
    await gate();
    return List<AvailabilitySlot>.unmodifiable(
      db.availability[_providerId] ?? const <AvailabilitySlot>[],
    );
  }

  @override
  Future<List<AvailabilitySlot>> setAvailability(
    List<AvailabilitySlot> slots, {
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('setAvailability', idempotencyKey, () async {
      for (final slot in slots) {
        if (slot.dayOfWeek < 1 ||
            slot.dayOfWeek > 7 ||
            slot.startMinutes < 0 ||
            slot.endMinutes > 24 * 60 ||
            slot.startMinutes >= slot.endMinutes) {
          throw const AppError(ErrorCodes.invalidState);
        }
      }
      db.availability[_providerId] = List<AvailabilitySlot>.of(slots);
      return List<AvailabilitySlot>.unmodifiable(slots);
    }, argsHash: slots.toString());
  }

  @override
  Future<EarningsGoal?> getEarningsGoal() async {
    await gate();
    return db.earningsGoals[_providerId];
  }

  @override
  Future<EarningsGoal> setEarningsGoal(
    Money target,
    GoalPeriod period, {
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('setEarningsGoal', idempotencyKey, () async {
      if (target.minorUnits <= 0) {
        throw const AppError(ErrorCodes.invalidState);
      }
      // Progress stays server-computed: keep whatever the "server" last
      // computed for this provider (seeded fixture), zero for a fresh goal.
      final progress =
          db.earningsGoals[_providerId]?.progress ??
          Money(0, target.currencyCode);
      final goal = EarningsGoal(
        target: target,
        period: period,
        progress: progress,
      );
      db.earningsGoals[_providerId] = goal;
      return goal;
    }, argsHash: '${target.minorUnits} ${target.currencyCode} $period');
  }

  @override
  Future<List<DemandZone>> getDemandHeatmap() async {
    await gate();
    final zones = List<DemandZone>.of(
      db.demandZones,
    )..sort((DemandZone a, DemandZone b) => b.intensity.compareTo(a.intensity));
    return zones;
  }

  @override
  Future<ProviderInsights> getInsights() async {
    await gate();
    final profile = db.providers[_providerId];
    return ProviderInsights(
      acceptanceRate: 0.86,
      completionRate: 0.97,
      // Nobody has rated them yet: the platform's average, as on the server.
      // The jobs stand in for the ratings here, as in the ranking.
      avgRating: profile?.rating ?? 4.5,
      ratingCount: profile?.completedJobs ?? 0,
      fiveStarShare: 0.71,
      avgResponseTimeSeconds: profile?.avgResponseTimeSeconds ?? 0,
      periodDays: 30,
    );
  }

  /// Mock pricing for instant payout (server-side decision): 1.5% fee,
  /// capped at ₦2,000.
  InstantPayoutQuote _quote(Money amount) {
    final rawFee = (amount.minorUnits * 15) ~/ 1000;
    final feeMinor = rawFee > 200000 ? 200000 : rawFee;
    return InstantPayoutQuote(
      fee: Money(feeMinor, amount.currencyCode),
      net: Money(amount.minorUnits - feeMinor, amount.currencyCode),
      arrivesWithinMinutes: 15,
    );
  }

  @override
  Future<InstantPayoutQuote> quoteInstantPayout(Money amount) async {
    await gate();
    if (amount.minorUnits <= 0) {
      throw const AppError(ErrorCodes.invalidState);
    }
    return _quote(amount);
  }

  @override
  Future<WalletTransaction> requestInstantPayout(
    Money amount, {
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('instantPayout', idempotencyKey, () async {
      final user = currentUser;
      if (user.providerVerification != VerificationStatus.verified) {
        throw const AppError(ErrorCodes.kycIncomplete);
      }
      final summary = db.wallets[user.id];
      final available = summary?.available ?? Money(0, amount.currencyCode);
      if (amount > available) {
        throw const AppError(ErrorCodes.insufficientBalance);
      }
      final quote = _quote(amount);
      // Debit the full amount; the fee never leaves the platform.
      db.wallets[user.id] =
          (summary ??
                  WalletSummary(
                    available: available,
                    pending: Money(0, amount.currencyCode),
                  ))
              .copyWith(
                available: Money(
                  available.minorUnits - amount.minorUnits,
                  amount.currencyCode,
                ),
              );
      final txn = WalletTransaction(
        id: _mockId('txn'),
        kind: WalletTransactionKind.payout,
        status: WalletTransactionStatus.completed,
        amount: Money(-quote.net.minorUnits, quote.net.currencyCode),
        descriptionKey: 'txnInstantPayout',
        createdAt: serverNow(),
      );
      db.walletTransactions
          .putIfAbsent(user.id, () => <WalletTransaction>[])
          .add(txn);
      return txn;
    }, argsHash: '${amount.minorUnits} ${amount.currencyCode}');
  }
}

class MockOrganizationRepository extends _MockRepo
    implements OrganizationRepository {
  MockOrganizationRepository(super.db, super.behavior);

  /// The org the current user belongs to (any role), or null.
  Organization? _myOrg() {
    final userId = currentUser.id;
    for (final org in db.organizations.values) {
      final members = db.orgMembers[org.id] ?? const <OrgMember>[];
      if (members.any((OrgMember m) => m.userId == userId)) return org;
    }
    return null;
  }

  BusinessRole? _myRole(String orgId) {
    final userId = currentUser.id;
    for (final m in db.orgMembers[orgId] ?? const <OrgMember>[]) {
      if (m.userId == userId) return m.role;
    }
    return null;
  }

  Organization _requireOrg() {
    final org = _myOrg();
    if (org == null) throw const AppError(ErrorCodes.permissionDenied);
    return org;
  }

  /// Who is on the team is the owner's to decide.
  void _requireOwner(String orgId) {
    if (_myRole(orgId) != BusinessRole.owner) {
      throw const AppError('ERR_ORG_ROLE_REQUIRED');
    }
  }

  /// Owner/dispatcher-only actions.
  void _requireManager(String orgId) {
    final role = _myRole(orgId);
    if (role != BusinessRole.owner && role != BusinessRole.dispatcher) {
      throw const AppError(ErrorCodes.permissionDenied);
    }
  }

  @override
  Future<Organization?> getMyOrganization() async {
    await gate();
    final org = _myOrg();
    return org?.copyWith(myRole: _myRole(org.id));
  }

  @override
  Future<List<OrgMember>> getMembers() async {
    await gate();
    final org = _requireOrg();
    final isOwner = _myRole(org.id) == BusinessRole.owner;
    final members = db.orgMembers[org.id] ?? const <OrgMember>[];
    // Per-worker earnings are Owner-visible only (spec).
    return <OrgMember>[
      for (final m in members) isOwner ? m : m.copyWith(earningsToDate: null),
    ];
  }

  @override
  Future<Organization> registerOrganization({
    required String legalName,
    required String registrationNumber,
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('orgRegister', idempotencyKey, () async {
      final name = legalName.trim();
      final number = registrationNumber.replaceAll(RegExp(r'[\s-]'), '');
      if (name.isEmpty || number.length < 3 || number.length > 40) {
        throw const AppError(ErrorCodes.invalidArgument);
      }
      if (_myOrg() != null) throw const AppError(ErrorCodes.invalidState);
      final user = currentUser;
      final org = Organization(
        id: 'org-${db.organizations.length + 1}',
        name: name,
        ownerId: user.id,
        verificationStatus: VerificationStatus.pending,
        payoutAccountSet: false,
        memberCount: 1,
        activeVehicleCount: 0,
      );
      db.organizations[org.id] = org;
      db.orgMembers[org.id] = <OrgMember>[
        OrgMember(
          userId: user.id,
          displayName: user.displayName,
          role: BusinessRole.owner,
          verificationStatus: VerificationStatus.verified,
          jobsCompleted: 0,
          earningsToDate: const Money(0, 'NGN'),
        ),
      ];
      return org;
    }, argsHash: '$legalName|$registrationNumber');
  }

  @override
  Future<List<BusinessAccount>> getMyBusinessAccounts() async {
    await gate();
    final userId = currentUser.id;
    final accounts = <BusinessAccount>[];
    for (final org in db.organizations.values) {
      final role = (db.orgMembers[org.id] ?? const <OrgMember>[])
          .where((OrgMember m) => m.userId == userId)
          .firstOrNull
          ?.role;
      if (role != BusinessRole.owner && role != BusinessRole.dispatcher) {
        continue;
      }
      final profile = db.businessProfiles[org.id];
      final purposes =
          db.businessPurposes[org.id] ??
          const <BusinessPurpose>{BusinessPurpose.provider};
      accounts.add(
        BusinessAccount(
          organizationId: org.id,
          legalName: org.name,
          role: role!,
          verificationStatus: org.verificationStatus,
          businessType: profile?.businessType,
          isCustomer: purposes.contains(BusinessPurpose.customer),
          isProvider: purposes.contains(BusinessPurpose.provider),
          suspended: db.suspendedOrganizations.contains(org.id),
          registrationMasked: _maskTail(profile?.registrationNumber),
          taxIdMasked: _maskTail(profile?.taxId),
          industry: profile?.industry,
          addressLine: profile?.addressLine,
          city: profile?.city,
          stateRegion: profile?.stateRegion,
          contactEmail: profile?.contactEmail,
          contactPhone: profile?.contactPhone,
        ),
      );
    }
    return accounts;
  }

  static String? _maskTail(String? value) {
    if (value == null || value.isEmpty) return null;
    final normal = _normaliseIdentifier(value);
    if (normal.length <= 4) return normal;
    return '${'*' * (normal.length - 4)}${normal.substring(normal.length - 4)}';
  }

  static String _normaliseIdentifier(String value) =>
      value.replaceAll(RegExp(r'[\s./-]'), '').toUpperCase();

  static String? _blank(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  @override
  Future<String> registerBusiness(
    BusinessRegistrationInput input, {
    required String idempotencyKey,
  }) async {
    await gate();
    final number = _normaliseIdentifier(input.registrationNumber);
    return idempotent('registerBusiness', idempotencyKey, () async {
      final name = input.legalName.trim();
      final tax = input.taxId == null
          ? null
          : _normaliseIdentifier(input.taxId!);
      final email = _blank(input.contactEmail);
      final phone = _blank(input.contactPhone)
          ?.replaceAll(RegExp('[^0-9+]'), '');
      if (name.length < 2 ||
          name.length > 160 ||
          number.length < 3 ||
          number.length > 40 ||
          (tax != null &&
              tax.isNotEmpty &&
              (tax.length < 3 || tax.length > 40)) ||
          (email != null &&
              !RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) ||
          (phone != null && !RegExp(r'^\+?[0-9]{7,15}$').hasMatch(phone))) {
        throw const AppError(ErrorCodes.invalidArgument);
      }
      final user = currentUser;
      final cleaned = input.copyWith(
        legalName: name,
        registrationNumber: number,
        taxId: tax == null || tax.isEmpty ? null : tax,
        industry: _blank(input.industry),
        addressLine: _blank(input.addressLine),
        city: _blank(input.city),
        stateRegion: _blank(input.stateRegion),
        contactEmail: email,
        contactPhone: phone,
      );
      final owned = db.organizations.values
          .where((Organization o) => _myRole(o.id) == BusinessRole.owner)
          .firstOrNull;
      if (owned != null) {
        final before = db.businessProfiles[owned.id];
        if (before != null &&
            _normaliseIdentifier(before.registrationNumber) != number) {
          throw const AppError('ERR_ALREADY_IN_ORGANIZATION');
        }
        db.businessProfiles[owned.id] = cleaned.copyWith(
          // The verified name is fixed from then on.
          legalName: owned.verificationStatus == VerificationStatus.verified
              ? owned.name
              : name,
          taxId: cleaned.taxId ?? before?.taxId,
          industry: cleaned.industry ?? before?.industry,
          addressLine: cleaned.addressLine ?? before?.addressLine,
          city: cleaned.city ?? before?.city,
          stateRegion: cleaned.stateRegion ?? before?.stateRegion,
          contactEmail: cleaned.contactEmail ?? before?.contactEmail,
          contactPhone: cleaned.contactPhone ?? before?.contactPhone,
        );
        if (owned.verificationStatus != VerificationStatus.verified) {
          db.organizations[owned.id] = owned.copyWith(name: name);
        }
        db.businessPurposes
            .putIfAbsent(owned.id, () => <BusinessPurpose>{})
            .add(input.purpose);
        return owned.id;
      }
      if (_myOrg() != null) {
        throw const AppError('ERR_ALREADY_IN_ORGANIZATION');
      }
      final taken = db.businessProfiles.values.any(
        (BusinessRegistrationInput p) =>
            _normaliseIdentifier(p.registrationNumber) == number,
      );
      if (taken) {
        throw const AppError('ERR_ORGANIZATION_ALREADY_REGISTERED');
      }
      final org = Organization(
        id: 'org-${db.organizations.length + 1}',
        name: name,
        ownerId: user.id,
        verificationStatus: VerificationStatus.pending,
        payoutAccountSet: false,
        memberCount: 1,
        activeVehicleCount: 0,
      );
      db.organizations[org.id] = org;
      db.orgMembers[org.id] = <OrgMember>[
        OrgMember(
          userId: user.id,
          displayName: user.displayName,
          role: BusinessRole.owner,
          verificationStatus: VerificationStatus.verified,
          jobsCompleted: 0,
          earningsToDate: const Money(0, 'NGN'),
        ),
      ];
      db.businessProfiles[org.id] = cleaned;
      db.businessPurposes[org.id] = <BusinessPurpose>{input.purpose};
      return org.id;
    }, argsHash: '${input.purpose.name}|${input.legalName.trim()}|$number');
  }

  @override
  Future<List<OrgInvitation>> getMyInvitations() async {
    await gate();
    return List<OrgInvitation>.unmodifiable(
      db.orgInvitations[currentUser.id] ?? const <OrgInvitation>[],
    );
  }

  @override
  Future<Organization> acceptInvitation(
    String organizationId, {
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('orgAccept:$organizationId', idempotencyKey, () async {
      final user = currentUser;
      final pending = db.orgInvitations[user.id] ?? <OrgInvitation>[];
      final invitation = pending
          .where((OrgInvitation i) => i.organizationId == organizationId)
          .firstOrNull;
      final org = db.organizations[organizationId];
      if (invitation == null || org == null) {
        throw const AppError('ERR_ORG_NOT_FOUND');
      }
      pending.remove(invitation);
      final members = db.orgMembers.putIfAbsent(org.id, () => <OrgMember>[]);
      members.add(
        OrgMember(
          userId: user.id,
          displayName: user.displayName,
          role: invitation.role,
          verificationStatus: VerificationStatus.verified,
          jobsCompleted: 0,
          earningsToDate: const Money(0, 'NGN'),
        ),
      );
      final updated = org.copyWith(memberCount: members.length);
      db.organizations[org.id] = updated;
      return updated;
    });
  }

  @override
  Future<OrgMember> inviteMember({
    required String email,
    required BusinessRole role,
    required String idempotencyKey,
  }) async {
    await gate();
    final address = email.trim().toLowerCase();
    return idempotent('orgInvite', idempotencyKey, () async {
      final org = _requireOrg();
      _requireOwner(org.id);
      if (role == BusinessRole.owner ||
          !RegExp(r'^[^@\s]+@[^@\s]+\.[^@.\s]{2,63}$').hasMatch(address) ||
          address == currentUser.email?.toLowerCase()) {
        throw const AppError(ErrorCodes.invalidArgument);
      }
      final members = db.orgMembers.putIfAbsent(org.id, () => <OrgMember>[]);
      final id = 'invite-$address';
      final member = OrgMember(
        userId: id,
        displayName:
            '${address[0]}***@${address[address.indexOf('@') + 1]}***'
            '${address.substring(address.lastIndexOf('.'))}',
        role: role,
        verificationStatus: VerificationStatus.pending,
        jobsCompleted: 0,
        earningsToDate: const Money(0, 'NGN'),
      );
      // One invitation per address: asking again changes the role it offers.
      members
        ..removeWhere((OrgMember m) => m.userId == id)
        ..add(member);
      db.organizations[org.id] = org.copyWith(memberCount: members.length);
      return member;
    }, argsHash: '$address|$role');
  }

  @override
  Future<void> removeMember(
    String userId, {
    required String idempotencyKey,
  }) async {
    await gate();
    await idempotent('orgRemoveMember:$userId', idempotencyKey, () async {
      final org = _requireOrg();
      _requireOwner(org.id);
      if (userId == org.ownerId) {
        throw const AppError(ErrorCodes.invalidState);
      }
      final members = db.orgMembers[org.id] ?? <OrgMember>[];
      members.removeWhere((OrgMember m) => m.userId == userId);
      db.organizations[org.id] = org.copyWith(memberCount: members.length);
      return true;
    });
  }

  @override
  Future<List<JobRequest>> getAssignableJobs() async {
    await gate();
    _requireManager(_requireOrg().id);
    final orgProfileIds = db.providers.values
        .where((ProviderProfile p) => p.kind == ProviderKind.business)
        .map((ProviderProfile p) => p.userId)
        .toSet();
    return db.requests.values
        .where(
          (JobRequest r) =>
              r.providerId != null &&
              orgProfileIds.contains(r.providerId) &&
              !db.orgAssignments.containsKey(r.id) &&
              (r.status == JobStatus.paidHeld ||
                  r.status == JobStatus.assigned),
        )
        .toList();
  }

  @override
  Future<JobRequest> assignJob({
    required String jobId,
    required String workerId,
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('orgAssignJob:$jobId', idempotencyKey, () async {
      final org = _requireOrg();
      _requireManager(org.id);
      final job = db.requests[jobId];
      if (job == null) throw const AppError(ErrorCodes.unknown);
      final worker = (db.orgMembers[org.id] ?? const <OrgMember>[])
          .where((OrgMember m) => m.userId == workerId)
          .firstOrNull;
      if (worker == null ||
          worker.role != BusinessRole.worker ||
          worker.verificationStatus != VerificationStatus.verified) {
        throw const AppError(ErrorCodes.permissionDenied);
      }
      final assignable = (await getAssignableJobs()).any(
        (JobRequest r) => r.id == jobId,
      );
      if (!assignable) throw const AppError(ErrorCodes.invalidState);
      db.orgAssignments[jobId] = workerId;
      final updated = job.copyWith(
        status: JobStatus.assigned,
        workerId: workerId,
      );
      db.requests[jobId] = updated;
      db.jobEvents.add(updated);
      return updated;
    }, argsHash: workerId);
  }

  @override
  Future<List<Vehicle>> getVehicles() async {
    await gate();
    final org = _requireOrg();
    return List<Vehicle>.unmodifiable(db.vehicles[org.id] ?? const <Vehicle>[]);
  }

  @override
  Future<Vehicle> upsertVehicle(
    Vehicle vehicle, {
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent(
      'orgUpsertVehicle:${vehicle.id}',
      idempotencyKey,
      () async {
        final org = _requireOrg();
        _requireManager(org.id);
        final list = db.vehicles.putIfAbsent(org.id, () => <Vehicle>[]);
        final stored = vehicle.copyWith(organizationId: org.id);
        final idx = list.indexWhere((Vehicle v) => v.id == vehicle.id);
        if (idx >= 0) {
          list[idx] = stored;
        } else {
          list.add(stored);
        }
        db.organizations[org.id] = org.copyWith(
          activeVehicleCount: list.length,
        );
        return stored;
      },
      argsHash: vehicle.toString(),
    );
  }

  @override
  Future<Vehicle> assignVehicle(
    String vehicleId,
    String? workerId, {
    required String idempotencyKey,
  }) async {
    await gate();
    return idempotent('orgAssignVehicle:$vehicleId', idempotencyKey, () async {
      final org = _requireOrg();
      _requireManager(org.id);
      final list = db.vehicles[org.id] ?? <Vehicle>[];
      final idx = list.indexWhere((Vehicle v) => v.id == vehicleId);
      if (idx < 0) throw const AppError(ErrorCodes.unknown);
      if (workerId != null) {
        final worker = (db.orgMembers[org.id] ?? const <OrgMember>[])
            .where((OrgMember m) => m.userId == workerId)
            .firstOrNull;
        if (worker == null || worker.role != BusinessRole.worker) {
          throw const AppError(ErrorCodes.permissionDenied);
        }
      }
      final updated = list[idx].copyWith(assignedWorkerId: workerId);
      list[idx] = updated;
      return updated;
    }, argsHash: workerId ?? '');
  }
}

/// Uploads into the mock "buckets": records the object and returns a path in
/// the same shape as the Supabase implementation, so screens file exactly
/// what they would file against a real project.
class MockMediaUploadRepository extends _MockRepo
    implements MediaUploadRepository {
  MockMediaUploadRepository(super.db, super.behavior);

  final math.Random _random = math.Random();

  @override
  Future<String> upload({
    required UploadBucket bucket,
    required List<int> bytes,
    required String contentType,
    String? requestId,
    String? objectName,
  }) async {
    await gate();
    if (bytes.isEmpty) throw const AppError(ErrorCodes.invalidArgument);
    final folder = switch (bucket) {
      UploadBucket.jobProofs ||
      UploadBucket.receipts ||
      UploadBucket.chatMedia =>
        requestId ?? (throw const AppError(ErrorCodes.invalidArgument)),
      _ => behavior.currentUserId,
    };
    // The same naming rules as the real buckets' policies, so a name the
    // server would refuse fails here too.
    final name = uploadObjectName(
      bucket: bucket,
      contentType: contentType,
      objectName: objectName,
      random: _random,
    );
    final path = '$folder/$name.${mediaExtensionFor(contentType)}';
    db.uploadedObjects[path] = bytes.length;
    return path;
  }
}

/// File extension for an upload's content type (the buckets allow these).
String mediaExtensionFor(String contentType) => switch (contentType) {
  'image/png' => 'png',
  'image/webp' => 'webp',
  'application/pdf' => 'pdf',
  _ => 'jpg',
};

/// Great-circle distance, for the mock's arrival geofence.
double _metersBetween(GeoPoint a, GeoPoint b) {
  const earthRadius = 6371000.0;
  double rad(double deg) => deg * math.pi / 180;
  final dLat = rad(b.latitude - a.latitude);
  final dLng = rad(b.longitude - a.longitude);
  final h =
      math.pow(math.sin(dLat / 2), 2) +
      math.cos(rad(a.latitude)) *
          math.cos(rad(b.latitude)) *
          math.pow(math.sin(dLng / 2), 2);
  return 2 * earthRadius * math.asin(math.sqrt(h));
}

/// ---------------------------------------------------------------------------
/// Suskii Meet
/// ---------------------------------------------------------------------------

class MockMeetupRepository extends _MockMeetRepo implements MeetupRepository {
  MockMeetupRepository(super.db, super.behavior);

  /// `private.meet_account_refused`: until a new date of birth passes, an
  /// account Meet refused sees only the meet-ups it is already part of.
  bool get _refused => switch (meet.eligibility[_uid]) {
    MeetEligibility.refused || MeetEligibility.unavailable => true,
    MeetEligibility.none || MeetEligibility.eligible || null => false,
  };

  /// `private.meet_meetup_refusal_raise`, before a key is used: who can't
  /// host or join, and who is asked for a date of birth first. Nobody is
  /// asked while Meet is off for them.
  void _requireAge() {
    final ask = meet.v5 && _eligibility == MeetEligibility.none;
    if ((_refused && !ask) || (_mine?.held ?? false)) {
      throw const AppError(ErrorCodes.meetUnavailable);
    }
    if (_suspended) throw const AppError(ErrorCodes.meetSuspended);
    if (ask) throw const AppError(ErrorCodes.meetEligibilityRequired);
  }

  /// The stored row seen by the current user: who hosts, who is going and
  /// how many, as `private.meetup_rows` computes them. One staff took down
  /// comes without its description or its host's name.
  Meetup _view(Meetup m, {GeoPoint? near}) {
    final uid = currentUser.id;
    final going = db.meetupAttendees[m.id] ?? const <String, DateTime>{};
    final host = db.users[db.meetupHosts[m.id]];
    final takenDown = db.meetupsTakenDown.contains(m.id);
    return m.copyWith(
      description: takenDown ? '' : m.description,
      status: takenDown ? MeetupStatus.cancelled : m.status,
      attendeeCount: m.attendeeCount + going.length,
      hostFirstName: takenDown
          ? ''
          : (host?.displayName ?? m.hostFirstName).split(' ').first,
      isHost: db.meetupHosts[m.id] == uid,
      isAttending: going.containsKey(uid),
      distanceKm: near == null ? null : _km(near, m.venue),
    );
  }

  static double _km(GeoPoint a, GeoPoint b) {
    // Equirectangular is plenty at city scale.
    const r = 6371.0;
    final x =
        (b.longitude - a.longitude) *
        math.pi /
        180 *
        math.cos((a.latitude + b.latitude) / 2 * math.pi / 180);
    final y = (b.latitude - a.latitude) * math.pi / 180;
    return (math.sqrt(x * x + y * y) * r * 10).roundToDouble() / 10;
  }

  /// `private.meetup_visible_to`: never across a block; somebody going sees
  /// it whatever became of it; its host also sees one they cancelled; anybody
  /// else only while it is on.
  bool _visible(Meetup m) {
    final uid = currentUser.id;
    final host = db.meetupHosts[m.id];
    if (host != null && _blocked(uid, host)) return false;
    if (db.meetupAttendees[m.id]?.containsKey(uid) ?? false) return true;
    return !db.meetupsTakenDown.contains(m.id) &&
        (!m.isCancelled || host == uid);
  }

  /// Either has blocked the other, from a meet-up or in Meet.
  bool _blocked(String a, String b) {
    final (profileA, profileB) = (db.meet.profileOf[a], db.meet.profileOf[b]);
    return db.meetupHostBlocks.contains((a, b)) ||
        db.meetupHostBlocks.contains((b, a)) ||
        (profileA != null &&
            profileB != null &&
            db.meet.isBlockedPair(profileA, profileB));
  }

  Meetup _find(String id) {
    final m = db.meetups[id];
    if (m == null || !_visible(m)) {
      throw const AppError(ErrorCodes.meetupNotFound);
    }
    return m;
  }

  @override
  Future<List<Meetup>> listMeetups({
    GeoPoint? near,
    int radiusKm = 50,
    MeetupTopic? topic,
  }) async {
    await gate();
    if (_refused) throw const AppError(ErrorCodes.meetUnavailable);
    final now = serverNow();
    final list =
        <Meetup>[
              for (final m in db.meetups.values)
                if (_visible(m) &&
                    !m.isCancelled &&
                    !db.meetupsTakenDown.contains(m.id) &&
                    m.endsAt.isAfter(now) &&
                    (topic == null || m.topic == topic))
                  _view(m, near: near),
            ]
            .where((m) => m.distanceKm == null || m.distanceKm! <= radiusKm)
            .toList()
          ..sort((a, b) => a.startsAt.compareTo(b.startsAt));
    return List<Meetup>.unmodifiable(list);
  }

  @override
  Future<List<Meetup>> myMeetups() async {
    await gate();
    final list =
        <Meetup>[
            for (final m in db.meetups.values)
              if (_visible(m)) _view(m),
          ].where((m) => m.isHost || m.isAttending).toList()
          ..sort((a, b) => b.startsAt.compareTo(a.startsAt));
    return List<Meetup>.unmodifiable(list);
  }

  @override
  Future<Meetup> getMeetup(String meetupId) async {
    await gate();
    final m = _view(_find(meetupId));
    if (_refused && !m.isHost && !m.isAttending) {
      throw const AppError(ErrorCodes.meetupNotFound);
    }
    return m;
  }

  @override
  Future<String> createMeetup(
    MeetupDraft draft, {
    required String idempotencyKey,
  }) async {
    await gate();
    _requireAge();
    return idempotent('createMeetup', idempotencyKey, () async {
      final now = serverNow();
      final title = draft.title.trim();
      final venue = draft.venueName.trim();
      if (title.length < 3 ||
          title.length > 80 ||
          venue.length < 2 ||
          venue.length > 120 ||
          draft.description.length > 1000 ||
          draft.capacity < 2 ||
          draft.capacity > 500) {
        throw const AppError(ErrorCodes.invalidState);
      }
      if (draft.startsAt.isBefore(now.add(const Duration(minutes: 30))) ||
          draft.startsAt.isAfter(now.add(const Duration(days: 90))) ||
          !draft.endsAt.isAfter(draft.startsAt) ||
          draft.endsAt.isAfter(draft.startsAt.add(const Duration(hours: 24)))) {
        throw const AppError(ErrorCodes.meetupTimeInvalid);
      }
      final uid = currentUser.id;
      final hosted = db.meetups.values.where(
        (m) =>
            db.meetupHosts[m.id] == uid &&
            !m.isCancelled &&
            m.endsAt.isAfter(now),
      );
      if (hosted.length >= 3) {
        throw const AppError(ErrorCodes.meetupLimitReached);
      }
      final id = _mockId('meet');
      db.meetups[id] = Meetup(
        id: id,
        title: title,
        description: draft.description.trim(),
        topic: draft.topic,
        venueName: venue,
        venue: draft.venue,
        startsAt: draft.startsAt,
        endsAt: draft.endsAt,
        capacity: draft.capacity,
        attendeeCount: 0,
        status: MeetupStatus.published,
        hostFirstName: currentUser.displayName,
        isHost: true,
        isAttending: false,
      );
      db.meetupHosts[id] = uid;
      db.meetupAttendees[id] = <String, DateTime>{};
      return id;
    }, argsHash: '${draft.title}|${draft.startsAt.toIso8601String()}');
  }

  @override
  Future<int> joinMeetup(
    String meetupId, {
    required String idempotencyKey,
  }) async {
    await gate();
    _requireAge();
    return idempotent('joinMeetup', idempotencyKey, () async {
      final m = _view(_find(meetupId));
      if (m.isHost) throw const AppError(ErrorCodes.invalidState);
      if (m.isAttending) return m.attendeeCount;
      if (m.isCancelled || !m.startsAt.isAfter(serverNow())) {
        throw const AppError(ErrorCodes.meetupClosed);
      }
      if (m.isFull) throw const AppError(ErrorCodes.meetupFull);
      db.meetupAttendees[meetupId]![currentUser.id] = serverNow();
      return m.attendeeCount + 1;
    }, argsHash: meetupId);
  }

  @override
  Future<bool> leaveMeetup(String meetupId) async {
    await gate();
    _find(meetupId);
    return db.meetupAttendees[meetupId]?.remove(currentUser.id) != null;
  }

  @override
  Future<void> cancelMeetup(
    String meetupId, {
    required String idempotencyKey,
  }) async {
    await gate();
    await idempotent('cancelMeetup', idempotencyKey, () async {
      final m = _find(meetupId);
      if (db.meetupHosts[meetupId] != currentUser.id) {
        throw const AppError(ErrorCodes.meetupNotFound);
      }
      db.meetups[meetupId] = m.copyWith(status: MeetupStatus.cancelled);
      return true;
    }, argsHash: meetupId);
  }

  @override
  Future<List<MeetupAttendee>> attendees(String meetupId) async {
    await gate();
    final m = _view(_find(meetupId));
    if (!m.isHost && !m.isAttending) {
      throw const AppError(ErrorCodes.meetupNotFound);
    }
    return <MeetupAttendee>[
      if (!db.meetupsTakenDown.contains(meetupId))
        MeetupAttendee(
          firstName: m.hostFirstName,
          isHost: true,
          joinedAt: m.startsAt,
        ),
      for (final entry in db.meetupAttendees[meetupId]!.entries)
        MeetupAttendee(
          firstName: (db.users[entry.key]?.displayName ?? '').split(' ').first,
          isHost: false,
          joinedAt: entry.value,
        ),
    ];
  }

  /// A person's reports in a day.
  static const int _reportsPerDay = 20;

  @override
  Future<MeetReportReceipt> reportMeetup(
    String meetupId, {
    required MeetReportReason reason,
    String? details,
    bool block = true,
    required String idempotencyKey,
  }) async {
    await gate();
    final text = details?.trim() ?? '';
    return idempotent('report_meetup', idempotencyKey, () async {
      _find(meetupId);
      final uid = currentUser.id;
      final host = db.meetupHosts[meetupId]!;
      if (host == uid || text.length > 2000) {
        throw const AppError(ErrorCodes.invalidArgument);
      }
      final now = serverNow();
      final today = db.meetupReports.where(
        (r) =>
            r.by == uid && r.at.isAfter(now.subtract(const Duration(days: 1))),
      );
      if (today.length >= _reportsPerDay) {
        throw const AppError(ErrorCodes.rateLimited);
      }
      db.meetupReports.add((
        by: uid,
        meetupId: meetupId,
        reason: reason.wire,
        details: text.isEmpty ? null : text,
        at: now,
      ));
      if (block) {
        db.meetupHostBlocks.add((uid, host));
        // Every meet-up of this host leaves the lists, and with it the
        // button that gives a place up, so the places go here.
        for (final MapEntry(key: id, value: by) in db.meetupHosts.entries) {
          if (by == host) db.meetupAttendees[id]?.remove(uid);
        }
      }
      return MeetReportReceipt(
        reportId: _mockId('meetup-report'),
        blocked: block,
      );
    }, argsHash: '$meetupId|${reason.wire}|$text|$block');
  }
}

/// The home address in memory, a geocoder that names one Lagos street (or
/// Kigali's centre) for any position, and an address search that knows a
/// handful of places.
class MockPlacesRepository extends _MockRepo implements PlacesRepository {
  MockPlacesRepository(super.db, super.behavior);

  @override
  Future<HomePlace?> getHomePlace() async {
    await gate();
    return db.homePlaces[behavior.currentUserId];
  }

  @override
  Future<HomePlace> setHomePlace(
    String label,
    GeoPoint point, {
    required String idempotencyKey,
  }) async {
    await gate();
    if (label.trim().length < 2) {
      throw const AppError(ErrorCodes.invalidArgument);
    }
    return idempotent('set_home_place', idempotencyKey, () async {
      final place = HomePlace(
        id:
            db.homePlaces[behavior.currentUserId]?.id ??
            'place-${behavior.currentUserId}',
        label: label.trim(),
        point: point,
      );
      db.homePlaces[behavior.currentUserId] = place;
      return place;
    }, argsHash: '${label.trim()}|${point.latitude}|${point.longitude}');
  }

  @override
  Future<String?> reverseGeocode(GeoPoint point, {String? language}) async {
    await gate();
    if (!behavior.geocodingAvailable) {
      throw const AppError(ErrorCodes.featureUnavailable);
    }
    // Rwanda sits south of the equator and east of 28°E; Nigeria north of it.
    return point.latitude < 0
        ? 'KN 3 Rd, Kigali'
        : '12 Admiralty Way, Lekki Phase 1, Lagos';
  }

  /// What the search finds in each country, by a part of the address.
  static const Map<String, Map<String, FoundAddress>> _places =
      <String, Map<String, FoundAddress>>{
        'NG': <String, FoundAddress>{
          'admiralty way': FoundAddress(
            label: '12 Admiralty Way, Lekki Phase 1, Lagos',
            point: GeoPoint(latitude: 6.4459, longitude: 3.4750),
          ),
          'bourdillon': FoundAddress(
            label: '3 Bourdillon Road, Ikoyi, Lagos',
            point: GeoPoint(latitude: 6.4500, longitude: 3.4300),
          ),
          'aminu kano': FoundAddress(
            label: 'Aminu Kano Crescent, Wuse 2, Abuja',
            point: GeoPoint(latitude: 9.0770, longitude: 7.4720),
          ),
        },
        'RW': <String, FoundAddress>{
          'kn 3': FoundAddress(
            label: 'KN 3 Rd, Kigali',
            point: GeoPoint(latitude: -1.9490, longitude: 30.0600),
          ),
        },
      };

  @override
  Future<FoundAddress?> searchAddress(
    String text, {
    required String countryCode,
    String? language,
  }) async {
    await gate();
    if (!behavior.geocodingAvailable) {
      throw const AppError(ErrorCodes.featureUnavailable);
    }
    final asked = addressSearchText(text).toLowerCase();
    if (asked.length < minAddressSearchLength ||
        asked.length > maxAddressSearchLength) {
      throw const AppError(ErrorCodes.invalidArgument);
    }
    final known = _places[countryCode.toUpperCase()];
    for (final MapEntry<String, FoundAddress> place
        in known?.entries ?? const <MapEntry<String, FoundAddress>>[]) {
      if (asked.contains(place.key)) return place.value;
    }
    return null;
  }
}
