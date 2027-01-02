import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// The server's negotiation model (20260918120100_marketplace_offers.sql): a
/// counter marks the answered row `countered` and inserts a NEW pending row
/// authored by the countering side, one round higher. Only the side that did
/// not author a pending row may accept, counter or decline it.
///
/// Reproduces the live bug of 2026-12-01: the provider offered NGN 2,500, the
/// customer countered NGN 2,200, and the provider's Accept went to the old
/// row and failed with ERR_OFFER_NOT_YOUR_TURN.
void main() {
  test(
    'the badge follows the standing of each provider, not the trust level',
    () {
      final db = MockDatabase();
      final byProvider = <String, bool>{
        for (final offer in db.offers['req-1']!)
          offer.providerId: offer.providerVerified,
      };
      expect(byProvider, <String, bool>{
        for (final id in byProvider.keys)
          id:
              db.providers[id]!.verificationStatus ==
              VerificationStatus.verified,
      });
      expect(byProvider.values.toSet(), <bool>{true, false});
    },
  );

  late MockDatabase db;
  late MockBehavior behavior;

  const customer = 'user-ada'; // owns req-1
  const provider = 'user-chidi';

  setUp(() {
    db = MockDatabase();
    behavior = MockBehavior(latency: Duration.zero);
    db.offers['req-1']!.add(
      Offer(
        id: 'offer-live',
        requestId: 'req-1',
        providerId: provider,
        providerName: 'Chidi',
        providerRating: 4.6,
        providerTrustLevel: TrustLevel.verified,
        amount: const Money(250000, 'NGN'),
        status: OfferStatus.pending,
        round: 1,
        createdAt: DateTime.now().toUtc(),
        expiresAt: DateTime.now().toUtc().add(const Duration(minutes: 10)),
      ),
    );
  });

  Matcher expectCode(String code) =>
      isA<AppError>().having((AppError e) => e.code, 'code', code);

  Future<Offer> customerCounters(int minor) {
    behavior.currentUserId = customer;
    return MockOfferRepository(db, behavior).counterOffer(
      offerId: 'offer-live',
      amount: Money(minor, 'NGN'),
      idempotencyKey: newIdempotencyKey(),
    );
  }

  Future<Offer> providerThread() async {
    behavior.currentUserId = provider;
    final mine = await MockProviderRepository(
      db,
      behavior,
    ).watchMyOffers().first;
    final current = currentOffers(mine);
    expect(current, hasLength(1), reason: 'one card per thread');
    return current.single;
  }

  test(
    'a customer counter is a new pending row the provider answers',
    () async {
      final counter = await customerCounters(220000);
      expect(counter.id, isNot('offer-live'));
      expect(counter.status, OfferStatus.pending);
      expect(counter.authorSide, UserMode.customer);
      expect(counter.round, 2);
      expect(counter.amount, const Money(220000, 'NGN'));

      final original = db.offers['req-1']!.firstWhere(
        (Offer o) => o.id == 'offer-live',
      );
      expect(original.status, OfferStatus.countered);
      expect(original.amount, const Money(250000, 'NGN'));

      final live = await providerThread();
      expect(live.id, counter.id);
      expect(live.awaitsAnswerFrom(UserMode.provider), isTrue);
      expect(live.isOwnPendingFor(UserMode.provider), isFalse);
    },
  );

  test("a provider's open list follows the customer's counter", () async {
    behavior.currentUserId = provider;
    final seen = <List<Offer>>[];
    final watching = MockProviderRepository(
      db,
      behavior,
    ).watchMyOffers().listen(seen.add);
    await pumpEventQueue();
    expect(currentOffers(seen.last).single.id, 'offer-live');

    final counter = await customerCounters(220000);
    behavior.currentUserId = provider;
    db.offerEvents.add(counter);
    await pumpEventQueue();
    expect(currentOffers(seen.last).single.id, counter.id);
    await watching.cancel();
  });

  test(
    'the provider accepts the counter and the job agrees at 2,200',
    () async {
      await customerCounters(220000);
      final live = await providerThread();
      final repo = MockOfferRepository(db, behavior);

      // The live bug: acting on the answered row is refused.
      await expectLater(
        () =>
            repo.acceptOffer('offer-live', idempotencyKey: newIdempotencyKey()),
        throwsA(expectCode(ErrorCodes.offerNotYourTurn)),
      );

      final accepted = await repo.acceptOffer(
        live.id,
        idempotencyKey: newIdempotencyKey(),
      );
      expect(accepted.status, OfferStatus.accepted);
      final request = db.requests['req-1']!;
      expect(request.status, JobStatus.agreed);
      expect(request.agreedPrice, const Money(220000, 'NGN'));
      expect(request.providerId, provider);
    },
  );

  test(
    'the customer cannot answer their own counter, only withdraw it',
    () async {
      final counter = await customerCounters(220000);
      final repo = MockOfferRepository(db, behavior); // still the customer
      await expectLater(
        () => repo.acceptOffer(counter.id, idempotencyKey: newIdempotencyKey()),
        throwsA(expectCode(ErrorCodes.offerNotYourTurn)),
      );
      final withdrawn = await repo.withdrawOffer(
        counter.id,
        idempotencyKey: newIdempotencyKey(),
      );
      expect(withdrawn.status, OfferStatus.withdrawn);
    },
  );

  test('the provider counters back and the customer answers round 3', () async {
    await customerCounters(220000);
    final live = await providerThread();
    final back = await MockOfferRepository(db, behavior).counterOffer(
      offerId: live.id,
      amount: const Money(240000, 'NGN'),
      idempotencyKey: newIdempotencyKey(),
    );
    expect(back.authorSide, UserMode.provider);
    expect(back.round, 3);

    // The provider now waits on the customer.
    final waiting = await providerThread();
    expect(waiting.id, back.id);
    expect(waiting.isOwnPendingFor(UserMode.provider), isTrue);

    // The customer sees one current row for the thread, theirs to answer.
    behavior.currentUserId = customer;
    final board = currentOffers(
      db.offers['req-1']!.where((Offer o) => o.providerId == provider),
    );
    expect(board.map((Offer o) => o.id), <String>[back.id]);
    expect(board.single.awaitsAnswerFrom(UserMode.customer), isTrue);

    await MockOfferRepository(
      db,
      behavior,
    ).acceptOffer(back.id, idempotencyKey: newIdempotencyKey());
    expect(db.requests['req-1']!.agreedPrice, const Money(240000, 'NGN'));
  });
}
