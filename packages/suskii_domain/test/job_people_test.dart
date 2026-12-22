import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// V4: a business sells the errand and sends one of its workers.
void main() {
  JobRequest job({String? provider, String? worker}) => JobRequest(
    id: 'r1',
    customerId: 'customer',
    categoryId: 'errands',
    isCustomCategory: false,
    description: 'd',
    mediaPaths: const <String>[],
    pickup: const PlaceRef(label: 'x'),
    urgency: Urgency.standard,
    status: JobStatus.assigned,
    createdAt: DateTime.utc(2026, 12, 7),
    providerId: provider,
    workerId: worker,
  );

  test('nobody is on a request before an offer is accepted', () {
    final open = job();
    expect(open.atTheDoorId, isNull);
    expect(open.isRunBy(null), isFalse);
    expect(open.isRunBy('ada'), isFalse);
    expect(open.isHandedTo(null), isFalse);
  });

  test('somebody who does their own errand is not sent by anybody', () {
    // After the payment the server names them twice.
    for (final own in <JobRequest>[
      job(provider: 'ada'),
      job(provider: 'ada', worker: 'ada'),
    ]) {
      expect(own.atTheDoorId, 'ada');
      expect(own.isRunBy('ada'), isTrue);
      expect(own.isHandedTo('ada'), isFalse);
    }
  });

  test('a worker is who the customer meets, and both can run the job', () {
    final sent = job(provider: 'bola', worker: 'tayo');
    expect(sent.atTheDoorId, 'tayo');
    expect(sent.isRunBy('bola'), isTrue);
    expect(sent.isRunBy('tayo'), isTrue);
    expect(sent.isHandedTo('tayo'), isTrue);
    expect(sent.isHandedTo('bola'), isFalse);
    expect(sent.isRunBy('customer'), isFalse);
  });

  test('a colleague who sees an errand of the business is not on it', () {
    final sent = job(provider: 'bola', worker: 'tayo');
    for (final person in <String>['customer', 'bola', 'tayo']) {
      expect(sent.hasOnIt(person), isTrue, reason: person);
    }
    expect(sent.hasOnIt('colleague'), isFalse);
    expect(sent.hasOnIt(null), isFalse);
    expect(job().hasOnIt('customer'), isTrue);
  });

  // B15: whom somebody on an errand reports, and whose block closes the chat.
  test('the other side is somebody only once there is a provider', () {
    expect(job().otherSideOf('customer'), isNull);
    final own = job(provider: 'ada', worker: 'ada');
    expect(own.otherSideOf('customer'), (
      personId: 'ada',
      accountId: 'ada',
      canBlock: true,
    ));
    expect(own.otherSideOf('ada'), (
      personId: 'customer',
      accountId: 'customer',
      canBlock: true,
    ));
    expect(own.otherSideOf('stranger'), isNull);
    expect(own.otherSideOf(null), isNull);
  });

  // Before the payment the provider's own copy does not say whose it is.
  test('nobody can be reported who is not named', () {
    final unpaid = const OfferRequest(
      threadId: 't1',
      requestId: 'r1',
      categoryId: 'errands',
      isCustomCategory: false,
      urgency: Urgency.standard,
      status: JobStatus.agreed,
      hasDestination: true,
    ).asUnpaidJob(providerId: 'ada', createdAt: DateTime.utc(2026, 12, 7));
    expect(unpaid.isRunBy('ada'), isTrue);
    expect(unpaid.otherSideOf('ada'), isNull);
    expect(unpaid.pickup.label, isEmpty);
  });

  test('a customer deals with the worker, and the business holds the job', () {
    final sent = job(provider: 'bola', worker: 'tayo');
    expect(sent.otherSideOf('customer'), (
      personId: 'tayo',
      accountId: 'bola',
      canBlock: true,
    ));
    // The chat closes for a block between the customer and the business. One
    // of the worker's own would leave it open, so none is offered.
    for (final (runner, canBlock) in <(String, bool)>[
      ('bola', true),
      ('tayo', false),
    ]) {
      expect(sent.otherSideOf(runner), (
        personId: 'customer',
        accountId: 'customer',
        canBlock: canBlock,
      ));
    }
  });
}
