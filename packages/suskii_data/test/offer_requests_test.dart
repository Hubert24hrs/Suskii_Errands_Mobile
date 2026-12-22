import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

class _Gateway implements SupabaseGateway {
  _Gateway(this.rows);

  final List<Map<String, dynamic>> rows;

  @override
  Future<dynamic> rpc(
    String function, [
    Map<String, Object?> args = const <String, Object?>{},
    bool keepNulls = false,
  ]) async {
    expect(function, 'my_offer_requests');
    expect(args, isEmpty);
    return rows;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// V12: a provider's offers name the errand each one is on.
void main() {
  test('a row of my_offer_requests says what the offer is about', () async {
    final read = await SupabaseProviderRepository(
      _Gateway(<Map<String, dynamic>>[
        <String, dynamic>{
          'thread_id': 'thread-1',
          'request_id': 'req-1',
          'category_key': 'shopping',
          'is_custom_category': false,
          'custom_category_label': null,
          'description': 'Buy rice and oil',
          'urgency': 'urgent',
          'pickup_approx_lat': 6.45,
          'pickup_approx_lng': 3.4,
          'has_destination': true,
          'scheduled_at': '2026-12-23T09:00:00Z',
          'item_float_minor': 500000,
          'currency': 'UGX',
          'request_status': 'payment_pending',
        },
        // The words were taken down by staff, and nothing else was given.
        <String, dynamic>{
          'thread_id': 'thread-2',
          'request_id': 'req-2',
          'category_key': null,
          'is_custom_category': true,
          'custom_category_label': null,
          'description': null,
          'urgency': 'standard',
          'pickup_approx_lat': null,
          'pickup_approx_lng': null,
          'has_destination': false,
          'scheduled_at': null,
          'item_float_minor': null,
          'currency': 'NGN',
          'request_status': 'cancelled',
        },
      ]),
    ).getMyOfferRequests();

    expect(read, <OfferRequest>[
      OfferRequest(
        threadId: 'thread-1',
        requestId: 'req-1',
        categoryId: 'shopping',
        isCustomCategory: false,
        description: 'Buy rice and oil',
        urgency: Urgency.urgent,
        status: JobStatus.paymentPending,
        hasDestination: true,
        area: const GeoPoint(latitude: 6.45, longitude: 3.4),
        scheduledAt: DateTime.utc(2026, 12, 23, 9),
        itemFloat: const Money(500000, 'UGX'),
      ),
      const OfferRequest(
        threadId: 'thread-2',
        requestId: 'req-2',
        categoryId: 'custom',
        isCustomCategory: true,
        urgency: Urgency.standard,
        status: JobStatus.cancelled,
        hasDestination: false,
      ),
    ]);
  });

  test('the mock answers as the server does', () async {
    final db = MockDatabase();
    final behavior = MockBehavior(latency: Duration.zero)
      ..currentUserId = 'user-ada';
    final older = db.requests['req-feed-1']!;
    final newer = db.requests['req-p1']!;
    Offer offer(String id, JobRequest on, int minutesAgo, OfferStatus status) =>
        Offer(
          id: id,
          requestId: on.id,
          providerId: 'user-ada',
          providerName: 'Adaeze Obi',
          providerRating: 4.8,
          providerTrustLevel: TrustLevel.trusted,
          amount: const Money(250000, 'NGN'),
          status: status,
          round: 1,
          createdAt: DateTime.now().toUtc().subtract(
            Duration(minutes: minutesAgo),
          ),
        );
    db.offers
      ..clear()
      ..[older.id] = <Offer>[
        offer('a1', older, 9, OfferStatus.countered),
        offer('a2', older, 8, OfferStatus.pending),
      ]
      ..[newer.id] = <Offer>[
        offer('b1', newer, 3, OfferStatus.pending),
        // Somebody else's offer on the same errand is not mine to see.
        offer(
          'c1',
          newer,
          1,
          OfferStatus.pending,
        ).copyWith(providerId: 'provider-musa'),
      ];

    final provider = MockProviderRepository(db, behavior);
    final read = await provider.getMyOfferRequests();
    expect(read.map((r) => r.requestId), <String>[newer.id, older.id]);
    expect(read.last.description, older.description);
    expect(read.last.status, older.status);
    // The area, not the address.
    final at = read.last.area!;
    expect((at.latitude * 100).roundToDouble() / 100, at.latitude);
    expect(at, isNot(older.pickup.point));

    // The customer chooses somebody else: the service, and closed.
    db.requests[older.id] = older.copyWith(
      status: JobStatus.enRoute,
      providerId: 'provider-musa',
    );
    final lost = (await provider.getMyOfferRequests()).last;
    expect(
      (lost.categoryId, lost.status, lost.description, lost.area),
      (older.categoryId, JobStatus.closed, null, null),
    );
    // Or them.
    db.requests[older.id] = older.copyWith(
      status: JobStatus.agreed,
      providerId: 'user-ada',
    );
    final won = (await provider.getMyOfferRequests()).last;
    expect(
      (won.status, won.description),
      (JobStatus.agreed, older.description),
    );

    db.blocks.add(('user-chidi', 'user-ada'));
    // B15: that ends the bargaining, and the customer can still pay whoever
    // they chose before it.
    db.requests[older.id] = older.copyWith(
      status: JobStatus.negotiating,
      providerId: null,
    );
    db.requests[newer.id] = newer.copyWith(
      status: JobStatus.agreed,
      providerId: 'user-ada',
    );
    expect(
      (await provider.getMyOfferRequests()).map((r) => r.requestId),
      <String>[newer.id],
    );
  });

  // R-05: the mock handed the whole request out, so nobody saw that the real
  // page never loads before the payment.
  test('the mock closes an unpaid request to its provider', () async {
    final db = MockDatabase();
    final behavior = MockBehavior(latency: Duration.zero)
      ..currentUserId = 'user-ada';
    final requests = MockRequestRepository(db, behavior);
    final provider = MockProviderRepository(db, behavior);
    final errand = db.requests['req-feed-1']!.copyWith(
      status: JobStatus.agreed,
      providerId: 'user-ada',
      agreedPrice: const Money(250000, 'NGN'),
    );
    db.requests[errand.id] = errand;

    final seen = <JobRequest>[];
    final refused = <Object>[];
    final watching = requests
        .watchJob(errand.id)
        .listen(seen.add, onError: refused.add);
    await pumpEventQueue();
    expect(seen, isEmpty);
    expect((refused.single as AppError).code, ErrorCodes.requestNotFound);
    final job = (await provider.watchMyJobs().first).singleWhere(
      (j) => j.id == errand.id,
    );
    expect(job.agreedPrice, const Money(250000, 'NGN'));
    expect(job.pickup.label, isEmpty);
    expect(job.customerId, isEmpty);

    final paid = errand.copyWith(status: JobStatus.assigned);
    db.requests[errand.id] = paid;
    db.jobEvents.add(paid);
    await pumpEventQueue();
    expect(seen.single.pickup.label, 'Adeola Odeku St, VI');
    expect(refused, hasLength(1));
    await watching.cancel();

    // The customer reads their own at any time.
    db.requests[errand.id] = errand;
    behavior.currentUserId = errand.customerId;
    expect((await requests.watchJob(errand.id).first).id, errand.id);
  });
}
