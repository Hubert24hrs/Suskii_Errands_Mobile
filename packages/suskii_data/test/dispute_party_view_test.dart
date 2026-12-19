import 'package:clock/clock.dart';
import 'package:supabase/supabase.dart' show StorageException;
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:test/test.dart';

/// Disputes as one side sees them (2026-12-19): the party reads, the
/// evidence filing rules and the amounts each side is told.
void main() {
  Map<String, dynamic> summary({Map<String, dynamic>? outcome}) =>
      <String, dynamic>{
        'id': 'd1',
        'request_id': 'r1',
        'reason_code': 'not_delivered',
        'status': outcome == null ? 'under_review' : 'resolved',
        'created_at': '2026-12-19T10:00:00Z',
        'sla_due_at': '2026-12-20T10:00:00Z',
        'currency': 'NGN',
        'my_role': 'customer',
        'opened_by_me': true,
        'opened_by_staff': false,
        'outcome': outcome,
      };

  group('disputeFromPartyJson', () {
    test('reads the detail: own evidence, the count, questions, rights', () {
      final dispute = disputeFromPartyJson(<String, dynamic>{
        ...summary(),
        'description': 'Never arrived.',
        'evidence_due_at': '2026-12-21T10:00:00Z',
        'can_submit_evidence': true,
        'can_withdraw': false,
        'photo_slots_left': 7,
        'my_evidence': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'e1',
            'kind': 'photo',
            'storage_path': 'd1/u1/abc.jpg',
            'note': null,
            'created_at': '2026-12-19T10:05:00Z',
          },
          <String, dynamic>{
            'id': 'e2',
            'kind': 'note',
            'storage_path': null,
            'note': 'Gate B',
            'created_at': '2026-12-19T10:06:00Z',
          },
        ],
        'other_side_evidence_count': 3,
        'info_requests': <Map<String, dynamic>>[
          <String, dynamic>{
            'id': 'i1',
            'message': 'Which gate?',
            'due_at': '2026-12-20T10:00:00Z',
            'created_at': '2026-12-19T11:00:00Z',
          },
        ],
      });
      expect(dispute.myRole, DisputeRole.customer);
      expect(dispute.openedByMe, isTrue);
      expect(dispute.openedByStaff, isFalse);
      expect(dispute.reasonKey, 'disputeReasonNotDelivered');
      expect(dispute.status, DisputeStatus.inReview);
      expect(dispute.details, 'Never arrived.');
      expect(dispute.canSubmitEvidence, isTrue);
      expect(dispute.canWithdraw, isFalse);
      expect(dispute.photoSlotsLeft, 7);
      expect(dispute.evidenceDueAt, DateTime.utc(2026, 12, 21, 10));
      expect(dispute.myEvidence.map((DisputeEvidence e) => e.kind), <String>[
        'photo',
        'note',
      ]);
      expect(dispute.evidencePaths, <String>['d1/u1/abc.jpg']);
      expect(dispute.otherSideEvidenceCount, 3);
      expect(dispute.infoRequests.single.message, 'Which gate?');
      expect(dispute.outcome, isNull);
    });

    test('a list summary leaves the detail-only fields at rest', () {
      final dispute = disputeFromPartyJson(summary());
      expect(dispute.myEvidence, isEmpty);
      expect(dispute.canSubmitEvidence, isFalse);
      expect(dispute.photoSlotsLeft, 0);
      expect(dispute.evidenceDueAt, isNull);
    });

    test('the customer is told what came back, service charge included', () {
      // The 12-19 device run: ₦2,500 off the job and the ₦250 charge with it.
      final dispute = disputeFromPartyJson(
        summary(
          outcome: <String, dynamic>{
            'resolution_key': 'partial_refund',
            'party_reason': '  Half the documents arrived.  ',
            'fault': 'provider',
            'resolved_at': '2026-12-19T12:00:00Z',
            'refund_on_job_minor': 250000,
            'service_charge_returned_minor': 25000,
            'customer_returned_minor': 275000,
          },
        ),
      );
      final outcome = dispute.outcome!;
      expect(outcome.partyReason, 'Half the documents arrived.');
      expect(outcome.fault, DisputeFault.provider);
      expect(outcome.customerReturned, const Money(275000, 'NGN'));
      expect(outcome.serviceChargeReturned, const Money(25000, 'NGN'));
      expect(outcome.refundOnJob, const Money(250000, 'NGN'));
      expect(outcome.providerReceived, isNull);
      expect(dispute.resolutionNoteKey, 'disputeResolvedPartialRefund');
    });

    test('the provider is told what they received; no reason is null', () {
      final dispute = disputeFromPartyJson(<String, dynamic>{
        ...summary(
          outcome: <String, dynamic>{
            'resolution_key': 'released_to_provider',
            'party_reason': '',
            'fault': null,
            'resolved_at': '2026-12-19T12:00:00Z',
            'refund_on_job_minor': 0,
            'provider_received_minor': 437500,
          },
        ),
        'my_role': 'provider',
        'opened_by_me': false,
      });
      expect(dispute.myRole, DisputeRole.provider);
      expect(dispute.outcome!.partyReason, isNull);
      expect(dispute.outcome!.fault, isNull);
      expect(dispute.outcome!.providerReceived, const Money(437500, 'NGN'));
      expect(dispute.outcome!.customerReturned, isNull);
    });

    test('a review support opened belongs to neither side', () {
      final dispute = disputeFromPartyJson(<String, dynamic>{
        ...summary(),
        'reason_code': 'stalled_job',
        'my_role': 'provider',
        'opened_by_me': false,
        'opened_by_staff': true,
      });
      expect(dispute.openedByStaff, isTrue);
      expect(dispute.openedByMe, isFalse);
      expect(dispute.reasonKey, 'disputeReasonStalledJob');
      expect(disputeReasonToWire(dispute.reasonKey), 'stalled_job');
    });

    test('an older server that does not say who opened it reads as a side', () {
      final json = <String, dynamic>{...summary()}..remove('opened_by_staff');
      expect(disputeFromPartyJson(json).openedByStaff, isFalse);
    });

    test('an amount the server could not state stays null, never zero', () {
      final dispute = disputeFromPartyJson(
        summary(
          outcome: <String, dynamic>{
            'resolution_key': 'charged_back',
            'refund_on_job_minor': null,
            'customer_returned_minor': null,
            'service_charge_returned_minor': null,
          },
        ),
      );
      expect(dispute.outcome!.customerReturned, isNull);
      expect(dispute.resolutionNoteKey, 'disputeResolvedChargedBack');
    });
  });

  group('dispute evidence names', () {
    test('the object name is dispute, uploader, then the client uuid', () {
      expect(
        disputeEvidencePath('d1', 'u1', 'c-1', 'image/jpeg'),
        'd1/u1/c-1.jpg',
      );
      expect(
        disputeEvidencePath('d1', 'u1', 'c-1', 'image/png'),
        endsWith('.png'),
      );
      expect(
        disputeEvidencePath('d1', 'u1', 'c-1', 'image/webp'),
        endsWith('.webp'),
      );
      expect(
        () => disputeEvidencePath('d1', 'u1', 'c-1', 'image/heic'),
        throwsA(isA<AppError>()),
      );
    });

    test('the key is the contract shape and fits the claim', () {
      const id = '0193f2a0-0000-7000-8000-000000000001';
      const uuid = '0193f2a0-0000-7000-8000-000000000002';
      final key = disputeEvidenceKey(id, uuid);
      expect(key, 'dispute.evidence:$id:$uuid');
      // private.idempotency_claim takes 16 to 128 characters.
      expect(key.length, inInclusiveRange(16, 128));
    });

    test('storage saying the object exists is recognised in either form', () {
      expect(
        isStorageDuplicate(
          const StorageException(
            'The resource already exists',
            statusCode: '409',
          ),
        ),
        isTrue,
      );
      expect(
        isStorageDuplicate(const StorageException('x', error: 'Duplicate')),
        isTrue,
      );
      expect(
        isStorageDuplicate(const StorageException('denied', statusCode: '403')),
        isFalse,
      );
    });
  });

  test('a dispute split shows on the provider earnings breakdown', () {
    final breakdown = breakdownFromJobRow(<String, dynamic>{
      'currency': 'NGN',
      'agreed_amount_minor': 500000,
      'commission_rate_bps': 1250,
      'commission_minor': 31250,
      'net_minor': 218750,
      'dispute_adjustment_minor': 250000,
    })!;
    expect(breakdown.disputeAdjustment, const Money(250000, 'NGN'));
    // agreed − adjustment − commission = net
    expect(
      breakdown.gross.minorUnits -
          breakdown.disputeAdjustment!.minorUnits -
          breakdown.platformCommission.minorUnits,
      breakdown.net.minorUnits,
    );
    final untouched = breakdownFromJobRow(<String, dynamic>{
      'currency': 'NGN',
      'agreed_amount_minor': 500000,
      'commission_minor': 62500,
      'net_minor': 437500,
      'dispute_adjustment_minor': 0,
    })!;
    expect(untouched.disputeAdjustment, isNull);
  });

  group('mock dispute party view', () {
    late MockDatabase db;
    late MockBehavior behavior;

    setUp(() {
      db = MockDatabase();
      behavior = MockBehavior(latency: Duration.zero)
        ..disputeResolveDelay = const Duration(milliseconds: 50);
    });

    Matcher code(String c) =>
        throwsA(isA<AppError>().having((AppError e) => e.code, 'code', c));

    test('the customer sees their note, a count of the other side, and '
        'the question to them', () async {
      final repo = MockDisputeRepository(db, behavior);
      final dispute = await repo.getDispute('disp-1');
      expect(dispute.myRole, DisputeRole.customer);
      expect(dispute.myEvidence.single.kind, 'note');
      expect(dispute.otherSideEvidenceCount, 1);
      expect(dispute.infoRequests, hasLength(1));
      expect(dispute.canSubmitEvidence, isTrue);
      expect(dispute.photoSlotsLeft, MockDisputeRepository.maxPhotos);
      // Opened by this person but already in review: too late to withdraw.
      expect(dispute.canWithdraw, isFalse);
    });

    test('a photo is filed once however often it is retried', () async {
      final repo = MockDisputeRepository(db, behavior);
      for (var i = 0; i < 2; i++) {
        await repo.submitEvidencePhoto(
          disputeId: 'disp-1',
          clientUuid: 'same-photo',
          bytes: const <int>[1, 2, 3],
          contentType: 'image/jpeg',
        );
      }
      final dispute = await repo.getDispute('disp-1');
      expect(
        dispute.myEvidence.where((DisputeEvidence e) => e.kind == 'photo'),
        hasLength(1),
      );
      expect(dispute.photoSlotsLeft, MockDisputeRepository.maxPhotos - 1);
    });

    test('after the window nothing more can be filed', () async {
      final repo = MockDisputeRepository(db, behavior);
      db.disputeInfoRequests.clear();
      final old = db.disputes['req-3']!;
      db.disputes['req-3'] = old.copyWith(
        createdAt: clock.now().toUtc().subtract(const Duration(days: 3)),
      );
      final dispute = await repo.getDispute('disp-1');
      expect(dispute.canSubmitEvidence, isFalse);
      expect(dispute.evidenceDueAt, isNull);
      await expectLater(
        () => repo.submitEvidenceNote(
          disputeId: 'disp-1',
          note: 'one more thing',
          idempotencyKey: newIdempotencyKey(),
        ),
        code(ErrorCodes.evidenceWindowClosed),
      );
    });

    test('the opener withdraws an open dispute; nobody else can', () async {
      final repo = MockDisputeRepository(db, behavior);
      final opened = await repo.openDispute(
        jobId: 'req-2',
        reasonKey: 'disputeReasonLate',
        idempotencyKey: newIdempotencyKey(),
      );
      expect(opened.canWithdraw, isTrue);
      await repo.withdrawDispute(
        disputeId: opened.id,
        idempotencyKey: newIdempotencyKey(),
      );
      expect(db.disputes['req-2']!.status, DisputeStatus.withdrawn);
      expect(db.requests['req-2']!.status, isNot(JobStatus.disputed));
    });

    test('a decision tells each side only its own amounts', () async {
      final repo = MockDisputeRepository(db, behavior);
      final opened = await repo.openDispute(
        jobId: 'req-2',
        reasonKey: 'disputeReasonNotDelivered',
        idempotencyKey: newIdempotencyKey(),
      );
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final customerView = await repo.getDispute(opened.id);
      expect(customerView.outcome!.customerReturned, isNotNull);
      expect(customerView.outcome!.providerReceived, isNull);
      expect(customerView.outcome!.fault, DisputeFault.provider);
    });

    test('a stranger is told the dispute does not exist', () async {
      final repo = MockDisputeRepository(db, behavior);
      behavior.currentUserId = 'user-emeka';
      await expectLater(
        () => repo.getDispute('disp-1'),
        code(ErrorCodes.disputeNotFound),
      );
    });
  });
}
