import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

void main() {
  late MockDatabase db;
  late MockBehavior behavior;

  setUp(() {
    db = MockDatabase();
    behavior = MockBehavior(latency: Duration.zero);
  });

  Matcher expectCode(String code) =>
      isA<AppError>().having((AppError e) => e.code, 'code', code);

  /// Awaits a closure expected to throw (every throw-expectation is awaited so
  /// later statements — persona switches, endCall — cannot race the gated
  /// mock call).
  Future<void> expectThrows(Future<Object?> Function() fn, String code) =>
      expectLater(fn, throwsA(expectCode(code)));

  /// Puts req-1 into AGREED with a server-style price.
  JobRequest agreeReq1() {
    final agreed = db.requests['req-1']!.copyWith(
      status: JobStatus.agreed,
      agreedPrice: const Money(500000, 'NGN'),
      providerId: 'provider-musa',
    );
    db.requests['req-1'] = agreed;
    return agreed;
  }

  group('payments (M4)', () {
    test(
      'an unverified customer can pay: verification is for providers',
      () async {
        db.users['user-ada'] = db.users['user-ada']!.copyWith(
          customerVerification: VerificationStatus.unverified,
        );
        agreeReq1();
        final repo = MockPaymentRepository(db, behavior);
        final payment = await repo.initializePayment(
          jobId: 'req-1',
          method: PaymentMethod.card,
          idempotencyKey: newIdempotencyKey(),
        );
        expect(payment, isNotNull);
      },
    );

    test('initialize requires an AGREED/PAYMENT_PENDING job', () async {
      final repo = MockPaymentRepository(db, behavior);
      await expectThrows(
        () => repo.initializePayment(
          jobId: 'req-1', // negotiating
          method: PaymentMethod.card,
          idempotencyKey: newIdempotencyKey(),
        ),
        ErrorCodes.invalidState,
      );
    });

    test('a promo is previewed, then charged at the server price', () async {
      agreeReq1();
      final repo = MockPaymentRepository(db, behavior);
      await expectThrows(
        () => repo.previewPromo(jobId: 'req-1', code: 'NOPE'),
        ErrorCodes.promoInvalid,
      );
      // WELCOME10: 10% of 5,000.00 is 500.00, capped at 2,000.00.
      final discount = await repo.previewPromo(
        jobId: 'req-1',
        code: 'welcome10',
      );
      expect(discount, const Money(50000, 'NGN'));
      // The quote is what the customer is shown (ADR-0040): the 5% service
      // charge is on the price before the promo, so 5,000.00 less 500.00
      // plus 250.00, and the 15,000.00 of goods money on top.
      final quote = await repo.getPaymentQuote(
        jobId: 'req-1',
        promoCode: 'welcome10',
      );
      expect(quote.price, const Money(500000, 'NGN'));
      expect(quote.discount, const Money(50000, 'NGN'));
      expect(quote.serviceChargeBps, 500);
      expect(quote.serviceCharge, const Money(25000, 'NGN'));
      expect(quote.itemFloat, const Money(1500000, 'NGN'));
      expect(quote.floatSurcharge, const Money(0, 'NGN'));
      expect(quote.total, const Money(1975000, 'NGN'));
      final session = await repo.initializePayment(
        jobId: 'req-1',
        method: PaymentMethod.card,
        idempotencyKey: newIdempotencyKey(),
        promoCode: 'welcome10',
      );
      expect(session.payment.amount, quote.total);
      expect(session.payment.charge, quote);
    });

    test("the quote is the customer's, the earnings the provider's", () async {
      agreeReq1();
      final payments = MockPaymentRepository(db, behavior);
      final jobs = MockJobProgressRepository(db, behavior);
      final quote = await payments.getPaymentQuote(jobId: 'req-1');
      expect(quote.total, const Money(2025000, 'NGN'));
      expect(
        await jobs.getJobEarnings('req-1'),
        isNull,
        reason: 'the customer is never shown the commission',
      );
      db.requests['req-1'] = db.requests['req-1']!.copyWith(
        providerId: 'user-chidi',
      );
      behavior.currentUserId = 'user-chidi';
      final earnings = await jobs.getJobEarnings('req-1');
      expect(earnings?.gross, const Money(500000, 'NGN'));
      expect(earnings?.platformCommission, const Money(50000, 'NGN'));
      expect(earnings?.net, const Money(450000, 'NGN'));
      await expectThrows(
        () => payments.getPaymentQuote(jobId: 'req-1'),
        ErrorCodes.permissionDenied,
      );
    });

    test('only the customer pays', () async {
      behavior.currentUserId = 'user-kofi';
      agreeReq1();
      final repo = MockPaymentRepository(db, behavior);
      await expectThrows(
        () => repo.initializePayment(
          jobId: 'req-1',
          method: PaymentMethod.card,
          idempotencyKey: newIdempotencyKey(),
        ),
        ErrorCodes.permissionDenied,
      );
    });

    test('initialize → pending → webhook confirm flips payment HELD and job PAID_HELD', () async {
      behavior.paymentConfirmDelay = const Duration(milliseconds: 50);
      agreeReq1();
      final repo = MockPaymentRepository(db, behavior);
      final session = await repo.initializePayment(
        jobId: 'req-1',
        method: PaymentMethod.card,
        idempotencyKey: newIdempotencyKey(),
      );
      expect(session.payment.status, PaymentStatus.pending);
      expect(db.requests['req-1']!.status, JobStatus.paymentPending);
      expect(session.payment.expiresAt, isNotNull);

      await Future<void>.delayed(const Duration(milliseconds: 200));
      final payment = await repo.getPaymentForJob('req-1');
      expect(payment!.status, PaymentStatus.held);
      expect(payment.paidAt, isNotNull);
      expect(db.requests['req-1']!.status, JobStatus.paidHeld);
    });

    test('watchPaymentForJob streams pending → held', () async {
      behavior.paymentConfirmDelay = const Duration(milliseconds: 50);
      agreeReq1();
      final repo = MockPaymentRepository(db, behavior);
      final statuses = repo
          .watchPaymentForJob('req-1')
          .take(3)
          .map((Payment? p) => p?.status)
          .toList();
      await repo.initializePayment(
        jobId: 'req-1',
        method: PaymentMethod.mobileMoney,
        idempotencyKey: newIdempotencyKey(),
      );
      expect(
        await statuses,
        containsAllInOrder(<PaymentStatus>[
          PaymentStatus.pending,
          PaymentStatus.held,
        ]),
      );
    });

    test(
      'gateway decline fails the payment and returns the job to AGREED',
      () async {
        behavior.paymentConfirmDelay = const Duration(milliseconds: 50);
        behavior.failNextPayment = true;
        agreeReq1();
        final repo = MockPaymentRepository(db, behavior);
        await repo.initializePayment(
          jobId: 'req-1',
          method: PaymentMethod.card,
          idempotencyKey: newIdempotencyKey(),
        );
        await Future<void>.delayed(const Duration(milliseconds: 200));
        final payment = await repo.getPaymentForJob('req-1');
        expect(payment!.status, PaymentStatus.failed);
        expect(payment.failureReasonKey, isNotNull);
        expect(db.requests['req-1']!.status, JobStatus.agreed);
      },
    );

    test('same key replays; same key + different method is refused', () async {
      behavior.paymentConfirmDelay = const Duration(minutes: 1);
      agreeReq1();
      final repo = MockPaymentRepository(db, behavior);
      final key = newIdempotencyKey();
      final first = await repo.initializePayment(
        jobId: 'req-1',
        method: PaymentMethod.card,
        idempotencyKey: key,
      );
      final replay = await repo.initializePayment(
        jobId: 'req-1',
        method: PaymentMethod.card,
        idempotencyKey: key,
      );
      expect(replay.payment.id, first.payment.id);
      expect(db.payments.length, 1);
      await expectThrows(
        () => repo.initializePayment(
          jobId: 'req-1',
          method: PaymentMethod.ussd,
          idempotencyKey: key,
        ),
        ErrorCodes.idempotencyKeyReused,
      );
    });

    test('a fresh key within the TTL returns the in-flight payment', () async {
      behavior.paymentConfirmDelay = const Duration(minutes: 1);
      agreeReq1();
      final repo = MockPaymentRepository(db, behavior);
      final first = await repo.initializePayment(
        jobId: 'req-1',
        method: PaymentMethod.card,
        idempotencyKey: newIdempotencyKey(),
      );
      final second = await repo.initializePayment(
        jobId: 'req-1',
        method: PaymentMethod.card,
        idempotencyKey: newIdempotencyKey(),
      );
      expect(second.payment.id, first.payment.id);
      expect(db.payments.length, 1);
    });

    test('bank transfer returns the reference; card returns none', () async {
      behavior.paymentConfirmDelay = const Duration(minutes: 1);
      agreeReq1();
      final repo = MockPaymentRepository(db, behavior);
      final transfer = await repo.initializePayment(
        jobId: 'req-1',
        method: PaymentMethod.bankTransfer,
        idempotencyKey: newIdempotencyKey(),
      );
      expect(transfer.reference, isNotNull);
      expect(transfer.ussdCode, isNull);
    });
  });

  group('ratings (M4)', () {
    test('customer rates a closed job; stored rating is readable', () async {
      final repo = MockRatingRepository(db, behavior);
      expect(await repo.getMyRatingForJob('req-4'), isNull);
      final rating = await repo.submitRating(
        jobId: 'req-4',
        stars: 5,
        tagKeys: const ['ratingTagPunctual'],
        idempotencyKey: newIdempotencyKey(),
      );
      expect(rating.rateeId, 'provider-ngozi');
      expect((await repo.getMyRatingForJob('req-4'))!.stars, 5);
    });

    test('one rating per party per job', () async {
      final repo = MockRatingRepository(db, behavior);
      await repo.submitRating(
        jobId: 'req-4',
        stars: 4,
        idempotencyKey: newIdempotencyKey(),
      );
      await expectThrows(
        () => repo.submitRating(
          jobId: 'req-4',
          stars: 3,
          idempotencyKey: newIdempotencyKey(),
        ),
        ErrorCodes.invalidState,
      );
    });

    test('non-participants and non-rateable states are refused', () async {
      behavior.currentUserId = 'user-kofi';
      final repo = MockRatingRepository(db, behavior);
      await expectThrows(
        () => repo.submitRating(
          jobId: 'req-4',
          stars: 5,
          idempotencyKey: newIdempotencyKey(),
        ),
        ErrorCodes.permissionDenied,
      );
      behavior.currentUserId = 'user-ada';
      await expectThrows(
        () => repo.submitRating(
          jobId: 'req-1', // negotiating
          stars: 5,
          idempotencyKey: newIdempotencyKey(),
        ),
        ErrorCodes.invalidState,
      );
      await expectThrows(
        () => repo.submitRating(
          jobId: 'req-4',
          stars: 6,
          idempotencyKey: newIdempotencyKey(),
        ),
        ErrorCodes.invalidState,
      );
    });
  });

  group('safety (M4)', () {
    test('SOS on an active job creates one alert and streams it', () async {
      final repo = MockSafetyRepository(db, behavior);
      final alerts = repo.watchActiveSos('req-2').take(2).toList();
      final alert = await repo.triggerSos(
        jobId: 'req-2', // enRoute
        idempotencyKey: newIdempotencyKey(),
        location: const GeoPoint(latitude: 6.43, longitude: 3.44),
      );
      expect(alert.status, SosStatus.active);
      // As the server (20261220170000): nothing sends to a trusted contact,
      // so none is recorded as notified.
      expect(alert.trustedContactsNotified, 0);
      // A second trigger while active returns the same alert.
      final again = await repo.triggerSos(
        jobId: 'req-2',
        idempotencyKey: newIdempotencyKey(),
      );
      expect(again.id, alert.id);
      expect(await alerts, contains(isNotNull));
    });

    test("an alert is its raiser's alone: the other participant sees none "
        'and raises their own', () async {
      final repo = MockSafetyRepository(db, behavior);
      // req-p2 is under way: user-emeka the customer, user-ada the provider.
      behavior.currentUserId = 'user-emeka';
      final customers = await repo.triggerSos(
        jobId: 'req-p2',
        idempotencyKey: newIdempotencyKey(),
      );
      behavior.currentUserId = 'user-ada';
      expect(await repo.watchActiveSos('req-p2').first, isNull);
      final providers = await repo.triggerSos(
        jobId: 'req-p2',
        idempotencyKey: newIdempotencyKey(),
      );
      expect(providers.id, isNot(customers.id));
      expect(providers.triggeredBy, 'user-ada');
      expect((await repo.watchActiveSos('req-p2').first)?.id, providers.id);
      behavior.currentUserId = 'user-emeka';
      expect((await repo.watchActiveSos('req-p2').first)?.id, customers.id);
    });

    test('a retry under the same key replays the alert, whatever position '
        'it carries', () async {
      final repo = MockSafetyRepository(db, behavior);
      final key = newIdempotencyKey();
      final first = await repo.triggerSos(
        jobId: 'req-2',
        idempotencyKey: key,
        location: const GeoPoint(latitude: 6.43, longitude: 3.44),
      );
      final retry = await repo.triggerSos(
        jobId: 'req-2',
        idempotencyKey: key,
        location: const GeoPoint(latitude: 6.5, longitude: 3.5),
      );
      expect(retry.id, first.id);
      expect(retry.location?.latitude, 6.43);
    });

    test('once staff close the alert, a new one can be raised', () async {
      final repo = MockSafetyRepository(db, behavior);
      final first = await repo.triggerSos(
        jobId: 'req-2',
        idempotencyKey: newIdempotencyKey(),
      );
      db.closeSosAlerts('req-2');
      expect(await repo.watchActiveSos('req-2').first, isNull);
      final next = await repo.triggerSos(
        jobId: 'req-2',
        idempotencyKey: newIdempotencyKey(),
      );
      expect(next.id, isNot(first.id));
      expect(next.status, SosStatus.active);
    });

    test('a retry under a key whose alert staff have closed answers with the '
        'closed alert and opens nothing, as the server does', () async {
      final repo = MockSafetyRepository(db, behavior);
      final key = newIdempotencyKey();
      final first = await repo.triggerSos(jobId: 'req-2', idempotencyKey: key);
      db.closeSosAlerts('req-2');
      final replay = await repo.triggerSos(jobId: 'req-2', idempotencyKey: key);
      expect(replay.id, first.id);
      expect(replay.status, SosStatus.resolved);
      expect(await repo.watchActiveSos('req-2').first, isNull);
      // Still closed once a later alert has taken its place.
      await repo.triggerSos(
        jobId: 'req-2',
        idempotencyKey: newIdempotencyKey(),
      );
      final later = await repo.triggerSos(jobId: 'req-2', idempotencyKey: key);
      expect(later.id, first.id);
      expect(later.status, SosStatus.resolved);
    });

    test('SOS is taken from anybody on the errand whatever its state, and '
        'from nobody else, as raise_sos does', () async {
      final repo = MockSafetyRepository(db, behavior);
      for (final status in JobStatus.values) {
        db.requests['req-2'] = db.requests['req-2']!.copyWith(status: status);
        final alert = await repo.triggerSos(
          jobId: 'req-2',
          idempotencyKey: newIdempotencyKey(),
        );
        expect(alert.status, SosStatus.active, reason: status.name);
        db.closeSosAlerts('req-2');
      }
      behavior.currentUserId = 'user-kofi';
      await expectThrows(
        () => repo.triggerSos(
          jobId: 'req-2',
          idempotencyKey: newIdempotencyKey(),
        ),
        ErrorCodes.permissionDenied,
      );
    });

    test('trip share link is expiring and participant-only', () async {
      final repo = MockSafetyRepository(db, behavior);
      final share = await repo.createTripShareLink(
        'req-2',
        idempotencyKey: newIdempotencyKey(),
      );
      expect(share.url, contains('req-2'));
      expect(share.expiresAt.isAfter(DateTime.now()), isTrue);
      // Only a paid errand that is still running has a trip to follow.
      for (final status in <JobStatus>[
        JobStatus.draft,
        JobStatus.agreed,
        JobStatus.completedByProvider,
        JobStatus.disputed,
      ]) {
        db.requests['req-2'] = db.requests['req-2']!.copyWith(status: status);
        await expectThrows(
          () => repo.createTripShareLink(
            'req-2',
            idempotencyKey: newIdempotencyKey(),
          ),
          ErrorCodes.invalidState,
        );
      }
    });
  });

  group('calls (M4)', () {
    test('startCall connects, rings, then goes active', () async {
      final adapter = MockCallAdapter(db, behavior);
      final session = await adapter.startCall(
        'req-2', // enRoute
        idempotencyKey: newIdempotencyKey(),
      );
      await expectLater(
        adapter.events(session.sessionId).take(3),
        emitsInOrder(<Matcher>[
          isA<CallEvent>().having(
            (CallEvent e) => e.state,
            'state',
            CallState.connecting,
          ),
          isA<CallEvent>().having(
            (CallEvent e) => e.state,
            'state',
            CallState.ringing,
          ),
          isA<CallEvent>().having(
            (CallEvent e) => e.state,
            'state',
            CallState.active,
          ),
        ]),
      );
    });

    test('one active call per job; ending releases the job', () async {
      final adapter = MockCallAdapter(db, behavior);
      final session = await adapter.startCall(
        'req-2',
        idempotencyKey: newIdempotencyKey(),
      );
      await expectThrows(
        () => adapter.startCall('req-2', idempotencyKey: newIdempotencyKey()),
        ErrorCodes.callInProgress,
      );
      await adapter.endCall(session.sessionId);
      final second = await adapter.startCall(
        'req-2',
        idempotencyKey: newIdempotencyKey(),
      );
      expect(second.sessionId, isNot(session.sessionId));
    });

    test('calls need a participant and an assigned provider', () async {
      final adapter = MockCallAdapter(db, behavior);
      // As `private.chat_is_open`: not on a draft, and not on a job that is
      // agreed or paid with nobody on it yet (C18).
      for (final status in <JobStatus>[
        JobStatus.draft,
        JobStatus.agreed,
        JobStatus.paidHeld,
      ]) {
        db.requests['req-5'] = db.requests['req-5']!.copyWith(status: status);
        await expectThrows(
          () => adapter.startCall('req-5', idempotencyKey: newIdempotencyKey()),
          'ERR_CALL_WINDOW_CLOSED',
        );
      }
      behavior.currentUserId = 'user-kofi';
      await expectThrows(
        () => adapter.startCall('req-2', idempotencyKey: newIdempotencyKey()),
        ErrorCodes.permissionDenied,
      );
    });
  });
}
