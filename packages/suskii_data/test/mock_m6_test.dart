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

  /// Awaits a closure expected to throw so later statements cannot race the
  /// gated mock call.
  Future<void> expectThrows(Future<Object?> Function() fn, String code) =>
      expectLater(fn, throwsA(expectCode(code)));

  group('provider tools (M6)', () {
    test('availability round-trips per provider', () async {
      final repo = MockProviderToolsRepository(db, behavior);
      final seeded = await repo.getAvailability();
      expect(seeded, hasLength(6)); // Mon–Sat for user-ada
      final updated = await repo.setAvailability(const <AvailabilitySlot>[
        AvailabilitySlot(dayOfWeek: 2, startMinutes: 540, endMinutes: 720),
      ], idempotencyKey: newIdempotencyKey());
      expect(updated, hasLength(1));
      expect((await repo.getAvailability()).single.dayOfWeek, 2);
    });

    test('invalid windows are refused', () async {
      final repo = MockProviderToolsRepository(db, behavior);
      await expectThrows(
        () => repo.setAvailability(const <AvailabilitySlot>[
          AvailabilitySlot(dayOfWeek: 9, startMinutes: 0, endMinutes: 60),
        ], idempotencyKey: newIdempotencyKey()),
        ErrorCodes.invalidState,
      );
      await expectThrows(
        () => repo.setAvailability(const <AvailabilitySlot>[
          AvailabilitySlot(dayOfWeek: 1, startMinutes: 600, endMinutes: 600),
        ], idempotencyKey: newIdempotencyKey()),
        ErrorCodes.invalidState,
      );
    });

    test('earnings goal keeps server-computed progress on update', () async {
      final repo = MockProviderToolsRepository(db, behavior);
      final seeded = await repo.getEarningsGoal();
      expect(seeded!.target, const Money(15000000, 'NGN'));
      final updated = await repo.setEarningsGoal(
        const Money(20000000, 'NGN'),
        GoalPeriod.monthly,
        idempotencyKey: newIdempotencyKey(),
      );
      expect(updated.period, GoalPeriod.monthly);
      // Progress is NOT reset by a client-side target change.
      expect(updated.progress, const Money(9050000, 'NGN'));
    });

    test('heatmap is sorted by intensity, descending', () async {
      final repo = MockProviderToolsRepository(db, behavior);
      final zones = await repo.getDemandHeatmap();
      expect(zones, isNotEmpty);
      for (var i = 0; i < zones.length - 1; i++) {
        expect(zones[i].intensity >= zones[i + 1].intensity, isTrue);
      }
    });

    test(
      'instant payout quote: fee + net == amount; payout debits wallet',
      () async {
        final repo = MockProviderToolsRepository(db, behavior);
        const amount = Money(1000000, 'NGN'); // ₦10,000
        final quote = await repo.quoteInstantPayout(amount);
        expect(quote.fee.minorUnits + quote.net.minorUnits, amount.minorUnits);
        expect(quote.fee.minorUnits, greaterThan(0));

        final before = db.wallets['user-ada']!.available.minorUnits;
        final txn = await repo.requestInstantPayout(
          amount,
          idempotencyKey: newIdempotencyKey(),
        );
        expect(
          txn.amount,
          Money(-quote.net.minorUnits, quote.net.currencyCode),
        );
        expect(txn.status, WalletTransactionStatus.completed);
        expect(
          db.wallets['user-ada']!.available.minorUnits,
          before - amount.minorUnits,
        );
      },
    );

    test('instant payout enforces balance and KYC', () async {
      final repo = MockProviderToolsRepository(db, behavior);
      await expectThrows(
        () => repo.requestInstantPayout(
          const Money(99999999, 'NGN'), // more than available
          idempotencyKey: newIdempotencyKey(),
        ),
        ErrorCodes.insufficientBalance,
      );
      behavior.currentUserId = 'user-emeka'; // provider KYC rejected
      await expectThrows(
        () => repo.requestInstantPayout(
          const Money(100000, 'NGN'),
          idempotencyKey: newIdempotencyKey(),
        ),
        ErrorCodes.kycIncomplete,
      );
    });
  });

  group('business console (M6)', () {
    test(
      'individual providers get no organization; members see the org',
      () async {
        final repo = MockOrganizationRepository(db, behavior);
        expect(await repo.getMyOrganization(), isNull); // user-ada: individual
        await expectThrows(
          () => repo.getMembers(),
          ErrorCodes.permissionDenied,
        );
        behavior.currentUserId = 'user-bola';
        final org = await repo.getMyOrganization();
        expect(org!.name, 'SwiftErrands Ltd');
        expect((await repo.getMembers()), hasLength(4));
      },
    );

    test('per-worker earnings are redacted for non-owners', () async {
      behavior.currentUserId = 'user-tayo'; // worker
      final repo = MockOrganizationRepository(db, behavior);
      final members = await repo.getMembers();
      expect(members.every((OrgMember m) => m.earningsToDate == null), isTrue);
      behavior.currentUserId = 'user-bola'; // owner
      final ownerView = await repo.getMembers();
      expect(
        ownerView.any((OrgMember m) => (m.earningsToDate?.minorUnits ?? 0) > 0),
        isTrue,
      );
    });

    test('only the owner invites, once per email address', () async {
      behavior.currentUserId = 'user-bola';
      final repo = MockOrganizationRepository(db, behavior);
      final key = newIdempotencyKey();
      Future<OrgMember> invite(
        String email,
        BusinessRole role, [
        String? key,
      ]) => repo.inviteMember(
        email: email,
        role: role,
        idempotencyKey: key ?? newIdempotencyKey(),
      );
      final invited = await invite(
        'Femi@example.com',
        BusinessRole.worker,
        key,
      );
      expect(invited.verificationStatus, VerificationStatus.pending);
      // The owner never reads the whole address back.
      expect(invited.displayName, 'f***@e***.com');
      expect((await repo.getMembers()), hasLength(5));
      final replay = await invite('Femi@example.com', BusinessRole.worker, key);
      expect(replay.userId, invited.userId);
      expect((await repo.getMembers()), hasLength(5));
      // The same person again changes the role, not the number of people.
      final again = await invite(' femi@example.com', BusinessRole.dispatcher);
      expect(again.userId, invited.userId);
      final members = await repo.getMembers();
      expect(members, hasLength(5));
      expect(
        members.singleWhere((OrgMember m) => m.userId == invited.userId).role,
        BusinessRole.dispatcher,
      );
      await expectThrows(
        () => invite('ngozi@example.com', BusinessRole.owner),
        ErrorCodes.invalidArgument,
      );
      await expectThrows(
        () => invite('+2348011122233', BusinessRole.worker),
        ErrorCodes.invalidArgument,
      );
      // Neither a worker nor a dispatcher decides who is on the team.
      for (final id in <String>['user-tayo', 'user-dafe']) {
        behavior.currentUserId = id;
        await expectThrows(
          () => invite('ngozi@example.com', BusinessRole.worker),
          'ERR_ORG_ROLE_REQUIRED',
        );
      }
    });

    test('removeMember drops the member but never the owner', () async {
      behavior.currentUserId = 'user-bola';
      final repo = MockOrganizationRepository(db, behavior);
      await repo.removeMember('user-seun', idempotencyKey: newIdempotencyKey());
      final members = await repo.getMembers();
      expect(members, hasLength(3));
      expect(members.any((OrgMember m) => m.userId == 'user-seun'), isFalse);
      await expectThrows(
        () =>
            repo.removeMember('user-bola', idempotencyKey: newIdempotencyKey()),
        ErrorCodes.invalidState,
      );
    });

    test('dispatch assigns an org job to a verified worker', () async {
      behavior.currentUserId = 'user-bola';
      final repo = MockOrganizationRepository(db, behavior);
      final assignable = await repo.getAssignableJobs();
      expect(assignable.map((JobRequest r) => r.id), contains('req-org-1'));
      final updated = await repo.assignJob(
        jobId: 'req-org-1',
        workerId: 'user-tayo',
        idempotencyKey: newIdempotencyKey(),
      );
      expect(updated.status, JobStatus.assigned);
      expect(db.orgAssignments['req-org-1'], 'user-tayo');
      // V4: the worker finds the job among theirs and can do it.
      behavior.currentUserId = 'user-tayo';
      final theirs = await MockProviderRepository(
        db,
        behavior,
      ).watchMyJobs().first;
      expect(theirs.map((JobRequest r) => r.id), <String>['req-org-1']);
      final started = await MockJobProgressRepository(db, behavior)
          .requestStatusChange(
            'req-org-1',
            JobStatus.enRoute,
            idempotencyKey: newIdempotencyKey(),
          );
      expect(started.isHandedTo('user-tayo'), isTrue);
      behavior.currentUserId = 'user-bola';
      db.requests['req-org-1'] = updated;
      // No longer assignable.
      expect(
        (await repo.getAssignableJobs()).any(
          (JobRequest r) => r.id == 'req-org-1',
        ),
        isFalse,
      );
      // Re-dispatch is refused.
      await expectThrows(
        () => repo.assignJob(
          jobId: 'req-org-1',
          workerId: 'user-tayo',
          idempotencyKey: newIdempotencyKey(),
        ),
        ErrorCodes.invalidState,
      );
      // Unverified workers cannot take jobs (worker rule precedes the
      // assignability check).
      await expectThrows(
        () => repo.assignJob(
          jobId: 'req-org-1',
          workerId: 'user-seun', // in review
          idempotencyKey: newIdempotencyKey(),
        ),
        ErrorCodes.permissionDenied,
      );
    });

    test(
      'vehicles: upsert, assign to worker, reject non-worker assignee',
      () async {
        behavior.currentUserId = 'user-bola';
        final repo = MockOrganizationRepository(db, behavior);
        expect((await repo.getVehicles()), hasLength(3));
        final updated = await repo.assignVehicle(
          'veh-2',
          'user-tayo',
          idempotencyKey: newIdempotencyKey(),
        );
        expect(updated.assignedWorkerId, 'user-tayo');
        await expectThrows(
          () => repo.assignVehicle(
            'veh-2',
            'user-dafe', // dispatcher, not a worker
            idempotencyKey: newIdempotencyKey(),
          ),
          ErrorCodes.permissionDenied,
        );
        final added = await repo.upsertVehicle(
          const Vehicle(
            id: 'veh-4',
            organizationId: '', // server overwrites with the caller's org
            type: VehicleType.tricycle,
            plate: 'LAG-777-ZZ',
          ),
          idempotencyKey: newIdempotencyKey(),
        );
        expect(added.organizationId, 'org-swift');
        expect((await repo.getVehicles()), hasLength(4));
      },
    );

    test('a provider registers a business and becomes its owner', () async {
      final repo = MockOrganizationRepository(db, behavior);
      await expectThrows(
        () => repo.registerOrganization(
          legalName: ' ',
          registrationNumber: 'RC1',
          idempotencyKey: newIdempotencyKey(),
        ),
        ErrorCodes.invalidArgument,
      );
      final key = newIdempotencyKey();
      final org = await repo.registerOrganization(
        legalName: 'Ada Errands Ltd',
        registrationNumber: 'RC 778899',
        idempotencyKey: key,
      );
      expect(org.ownerId, 'user-ada');
      expect(org.verificationStatus, VerificationStatus.pending);
      final replay = await repo.registerOrganization(
        legalName: 'Ada Errands Ltd',
        registrationNumber: 'RC 778899',
        idempotencyKey: key,
      );
      expect(replay.id, org.id);
      expect((await repo.getMembers()).single.role, BusinessRole.owner);
      await expectThrows(
        () => repo.registerOrganization(
          legalName: 'Second Ltd',
          registrationNumber: 'RC 112233',
          idempotencyKey: newIdempotencyKey(),
        ),
        ErrorCodes.invalidState,
      );
    });

    test('an invitation is accepted once and makes a member', () async {
      db.orgInvitations['user-ada'] = <OrgInvitation>[
        OrgInvitation(
          organizationId: 'org-swift',
          organizationName: 'SwiftErrands Ltd',
          role: BusinessRole.worker,
          invitedAt: DateTime.utc(2026, 10, 2),
        ),
      ];
      final repo = MockOrganizationRepository(db, behavior);
      expect(await repo.getMyInvitations(), hasLength(1));
      final org = await repo.acceptInvitation(
        'org-swift',
        idempotencyKey: newIdempotencyKey(),
      );
      expect(org.memberCount, 5);
      expect(await repo.getMyInvitations(), isEmpty);
      expect((await repo.getMyOrganization())?.id, 'org-swift');
      await expectThrows(
        () => repo.acceptInvitation(
          'org-swift',
          idempotencyKey: newIdempotencyKey(),
        ),
        'ERR_ORG_NOT_FOUND',
      );
    });
  });
}
