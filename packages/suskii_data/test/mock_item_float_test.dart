import 'dart:async';

import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// Goods money (D4, OD-04) on the mock backend: the provider's receipt, the
/// customer's approval, and a top-up paid through the payment page. req-p1
/// is a shopping errand with a 9,000.00 NGN float, provider user-ada and
/// customer user-chidi.
void main() {
  late MockDatabase db;
  late MockBehavior behavior;
  late MockItemFloatRepository repo;

  const float = Money(900000, 'NGN');
  Money ngn(int minor) => Money(minor, 'NGN');

  setUp(() {
    db = MockDatabase();
    behavior = MockBehavior(latency: Duration.zero)
      ..paymentConfirmDelay = const Duration(milliseconds: 10);
    repo = MockItemFloatRepository(db, behavior);
    db.requests['req-p1'] = db.requests['req-p1']!.copyWith(
      status: JobStatus.inProgress,
    );
  });

  void asCustomer() => behavior.currentUserId = 'user-chidi';
  void asProvider() => behavior.currentUserId = 'user-ada';

  Future<void> expectCode(Future<Object?> Function() fn, String code) =>
      expectLater(
        fn,
        throwsA(isA<AppError>().having((AppError e) => e.code, 'code', code)),
      );

  Future<ItemFloat?> current() => repo.watchItemFloat('req-p1').first;

  group('receipt', () {
    test('the float is visible to both parties and nobody else', () async {
      expect((await current())!.float, float);
      asCustomer();
      expect((await current())!.float, float);
      behavior.currentUserId = 'user-tayo';
      expect(await current(), isNull);
      // A job without goods money has none.
      asProvider();
      expect(await repo.watchItemFloat('req-p2').first, isNull);
    });

    test('filed within the float, with its photo in the job folder', () async {
      await expectCode(
        () => repo.submitReceipt(
          jobId: 'req-p1',
          spent: ngn(900001),
          receiptPath: 'req-p1/r.jpg',
          idempotencyKey: newIdempotencyKey(),
        ),
        ErrorCodes.invalidArgument,
      );
      await expectCode(
        () => repo.submitReceipt(
          jobId: 'req-p1',
          spent: ngn(500000),
          receiptPath: 'req-2/r.jpg',
          idempotencyKey: newIdempotencyKey(),
        ),
        ErrorCodes.invalidArgument,
      );
      await repo.submitReceipt(
        jobId: 'req-p1',
        spent: ngn(500000),
        receiptPath: 'req-p1/r.jpg',
        idempotencyKey: newIdempotencyKey(),
      );
      final goods = (await current())!;
      expect(goods.spent, ngn(500000));
      expect(goods.receiptPath, 'req-p1/r.jpg');
      expect(goods.awaitingApproval, isTrue);
    });

    test('nothing bought needs no photo; anything bought does', () async {
      await expectCode(
        () => repo.submitReceipt(
          jobId: 'req-p1',
          spent: ngn(1),
          receiptPath: null,
          idempotencyKey: newIdempotencyKey(),
        ),
        ErrorCodes.invalidArgument,
      );
      await repo.submitReceipt(
        jobId: 'req-p1',
        spent: ngn(0),
        receiptPath: null,
        idempotencyKey: newIdempotencyKey(),
      );
      final goods = (await current())!;
      expect(goods.receiptFiled, isTrue);
      expect(goods.receiptPath, isNull);
    });

    test('the same key replays; a different amount needs a new one', () async {
      final key = newIdempotencyKey();
      await repo.submitReceipt(
        jobId: 'req-p1',
        spent: ngn(400000),
        receiptPath: 'req-p1/a.jpg',
        idempotencyKey: key,
      );
      await repo.submitReceipt(
        jobId: 'req-p1',
        spent: ngn(400000),
        receiptPath: 'req-p1/a.jpg',
        idempotencyKey: key,
      );
      await expectLater(
        () => repo.submitReceipt(
          jobId: 'req-p1',
          spent: ngn(300000),
          receiptPath: 'req-p1/a.jpg',
          idempotencyKey: key,
        ),
        throwsA(isA<AppError>()),
      );
      await repo.submitReceipt(
        jobId: 'req-p1',
        spent: ngn(300000),
        receiptPath: 'req-p1/b.jpg',
        idempotencyKey: newIdempotencyKey(),
      );
      expect((await current())!.spent, ngn(300000));
    });

    test('only the job provider files, and only while it is open', () async {
      asCustomer();
      await expectCode(
        () => repo.submitReceipt(
          jobId: 'req-p1',
          spent: ngn(1),
          receiptPath: 'req-p1/r.jpg',
          idempotencyKey: newIdempotencyKey(),
        ),
        'ERR_JOB_NOT_FOUND',
      );
      asProvider();
      db.requests['req-p1'] = db.requests['req-p1']!.copyWith(
        status: JobStatus.enRoute,
      );
      await expectCode(
        () => repo.submitReceipt(
          jobId: 'req-p1',
          spent: ngn(1),
          receiptPath: 'req-p1/r.jpg',
          idempotencyKey: newIdempotencyKey(),
        ),
        ErrorCodes.invalidState,
      );
    });

    test('confirmed without a receipt: a first one, never a second', () async {
      db.requests['req-p1'] = db.requests['req-p1']!.copyWith(
        status: JobStatus.confirmed,
      );
      await repo.submitReceipt(
        jobId: 'req-p1',
        spent: ngn(2),
        receiptPath: 'req-p1/r.jpg',
        idempotencyKey: newIdempotencyKey(),
      );
      expect((await current())!.spent, ngn(2));
      await expectCode(
        () => repo.submitReceipt(
          jobId: 'req-p1',
          spent: ngn(3),
          receiptPath: 'req-p1/r.jpg',
          idempotencyKey: newIdempotencyKey(),
        ),
        ErrorCodes.invalidState,
      );
      await expectCode(
        () => repo.requestTopUp(
          jobId: 'req-p1',
          spent: ngn(1200000),
          receiptPath: 'req-p1/big.jpg',
          idempotencyKey: newIdempotencyKey(),
        ),
        ErrorCodes.invalidState,
      );
    });

    test('confirmed without a receipt may ask for a first top-up', () async {
      db.requests['req-p1'] = db.requests['req-p1']!.copyWith(
        status: JobStatus.confirmed,
      );
      await repo.requestTopUp(
        jobId: 'req-p1',
        spent: ngn(1200000),
        receiptPath: 'req-p1/big.jpg',
        idempotencyKey: newIdempotencyKey(),
      );
      expect((await current())!.topUp!.status, FloatTopUpStatus.requested);
    });

    test('the customer approves; it is then closed to changes', () async {
      await repo.submitReceipt(
        jobId: 'req-p1',
        spent: ngn(600000),
        receiptPath: 'req-p1/r.jpg',
        idempotencyKey: newIdempotencyKey(),
      );
      await expectCode(
        () =>
            repo.approveReceipt('req-p1', idempotencyKey: newIdempotencyKey()),
        ErrorCodes.requestNotFound,
      );
      asCustomer();
      await repo.approveReceipt('req-p1', idempotencyKey: newIdempotencyKey());
      final goods = (await current())!;
      expect(goods.isReleased, isTrue);
      expect(goods.reimbursed, ngn(600000));
      await expectCode(
        () =>
            repo.approveReceipt('req-p1', idempotencyKey: newIdempotencyKey()),
        ErrorCodes.invalidState,
      );
      asProvider();
      await expectCode(
        () => repo.submitReceipt(
          jobId: 'req-p1',
          spent: ngn(1),
          receiptPath: 'req-p1/r.jpg',
          idempotencyKey: newIdempotencyKey(),
        ),
        ErrorCodes.invalidState,
      );
    });

    test('nothing to approve before a receipt', () async {
      asCustomer();
      await expectCode(
        () =>
            repo.approveReceipt('req-p1', idempotencyKey: newIdempotencyKey()),
        ErrorCodes.invalidState,
      );
    });
  });

  group('completion gate', () {
    test('records when the job was marked complete', () async {
      final jobs = MockJobProgressRepository(db, behavior);
      // Proofs and the delivery PIN, as the shopping test files them.
      for (final kind in <ProofKind>[ProofKind.photo, ProofKind.receipt]) {
        await jobs.submitProof(
          jobId: 'req-p1',
          kind: kind,
          storagePath: 'req-p1/${kind.name}.jpg',
          idempotencyKey: newIdempotencyKey(),
        );
      }
      await jobs.verifyHandoverPin(
        'req-p1',
        '428135',
        kind: HandoverPinKind.delivery,
        idempotencyKey: newIdempotencyKey(),
      );
      await expectLater(
        () => jobs.requestStatusChange(
          'req-p1',
          JobStatus.completedByProvider,
          idempotencyKey: newIdempotencyKey(),
        ),
        throwsA(
          isA<AppError>().having(
            (AppError e) => e.details,
            'details',
            'float_receipt',
          ),
        ),
      );
      await repo.submitReceipt(
        jobId: 'req-p1',
        spent: ngn(0),
        receiptPath: 'req-p1/none.jpg',
        idempotencyKey: newIdempotencyKey(),
      );
      await jobs.requestStatusChange(
        'req-p1',
        JobStatus.completedByProvider,
        idempotencyKey: newIdempotencyKey(),
      );
      expect((await current())!.completedAt, isNotNull);
    });
  });

  group('top-up', () {
    Future<String> requestTopUp({int spent = 1200000}) => repo.requestTopUp(
      jobId: 'req-p1',
      spent: ngn(spent),
      receiptPath: 'req-p1/big.jpg',
      idempotencyKey: newIdempotencyKey(),
    );

    test('only above the float, at most the float again, once', () async {
      await expectCode(
        () => requestTopUp(spent: 900000),
        ErrorCodes.invalidArgument,
      );
      await expectCode(
        () => requestTopUp(spent: 1800001),
        'ERR_FLOAT_TOP_UP_TOO_LARGE',
      );
      await requestTopUp();
      final topUp = (await current())!.topUp!;
      expect(topUp.status, FloatTopUpStatus.requested);
      expect(topUp.amount, ngn(300000));
      expect(topUp.respondBy.isAfter(topUp.createdAt), isTrue);
      await expectCode(requestTopUp, 'ERR_FLOAT_TOP_UP_EXISTS');
      // While it waits, neither a receipt nor an approval.
      await expectCode(
        () => repo.submitReceipt(
          jobId: 'req-p1',
          spent: ngn(1),
          receiptPath: 'req-p1/r.jpg',
          idempotencyKey: newIdempotencyKey(),
        ),
        ErrorCodes.invalidState,
      );
    });

    test('declined: the provider is reimbursed the float', () async {
      final id = await requestTopUp();
      await expectCode(
        () => repo.respondToTopUp(
          topUpId: id,
          approve: false,
          idempotencyKey: newIdempotencyKey(),
        ),
        'ERR_FLOAT_TOP_UP_NOT_FOUND',
      );
      asCustomer();
      final payment = await repo.respondToTopUp(
        topUpId: id,
        approve: false,
        idempotencyKey: newIdempotencyKey(),
      );
      expect(payment, isNull);
      final goods = (await current())!;
      expect(goods.topUp!.status, FloatTopUpStatus.declined);
      expect(goods.spent, float);
      expect(goods.receiptPath, 'req-p1/big.jpg');
      expect(goods.awaitingApproval, isTrue);
      await expectCode(
        () => repo.respondToTopUp(
          topUpId: id,
          approve: true,
          idempotencyKey: newIdempotencyKey(),
        ),
        ErrorCodes.invalidState,
      );
      // The provider may still correct the receipt filed for them, within
      // the float.
      asProvider();
      await repo.submitReceipt(
        jobId: 'req-p1',
        spent: ngn(800000),
        receiptPath: 'req-p1/big.jpg',
        idempotencyKey: newIdempotencyKey(),
      );
      expect((await current())!.spent, ngn(800000));
    });

    test('approved: a top-up payment that confirms into the job', () async {
      final id = await requestTopUp();
      asCustomer();
      final paymentId = await repo.respondToTopUp(
        topUpId: id,
        approve: true,
        idempotencyKey: newIdempotencyKey(),
      );
      final payment = db.payments[paymentId]!;
      expect(payment.kind, PaymentKind.floatTopUp);
      expect(payment.status, PaymentStatus.pending);
      expect(payment.amount, ngn(300000));
      expect(db.paymentByJob['req-p1'], paymentId);
      expect((await current())!.topUp!.status, FloatTopUpStatus.approved);

      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(db.payments[paymentId]!.status, PaymentStatus.held);
      final goods = (await current())!;
      expect(goods.topUp!.status, FloatTopUpStatus.paid);
      expect(goods.spent, ngn(1200000));
      expect(goods.awaitingApproval, isTrue);
      await repo.approveReceipt('req-p1', idempotencyKey: newIdempotencyKey());
      expect((await current())!.reimbursed, ngn(1200000));
    });

    test('a failed top-up payment ends it unpaid, not retried', () async {
      final id = await requestTopUp();
      asCustomer();
      behavior.failNextPayment = true;
      final paymentId = await repo.respondToTopUp(
        topUpId: id,
        approve: true,
        idempotencyKey: newIdempotencyKey(),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(db.payments[paymentId]!.status, PaymentStatus.failed);
      final goods = (await current())!;
      expect(goods.topUp!.status, FloatTopUpStatus.expired);
      expect(goods.topUp!.endedUnpaid, isTrue);
      expect(goods.spent, float);
    });

    test('the stream follows each step', () async {
      final seen = <FloatTopUpStatus?>[];
      asCustomer();
      final sub = repo
          .watchItemFloat('req-p1')
          .listen((ItemFloat? g) => seen.add(g?.topUp?.status));
      await Future<void>.delayed(Duration.zero);
      asProvider();
      final id = await requestTopUp();
      asCustomer();
      await repo.respondToTopUp(
        topUpId: id,
        approve: false,
        idempotencyKey: newIdempotencyKey(),
      );
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(seen, <FloatTopUpStatus?>[
        null,
        FloatTopUpStatus.requested,
        FloatTopUpStatus.declined,
      ]);
    });
  });
}
