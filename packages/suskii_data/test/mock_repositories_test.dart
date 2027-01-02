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

  group('roundHalfEven (ledger rounding)', () {
    test('matches the spec worked example: 2.1875 USD → 219 minor units', () {
      // net = 87.50 USD = 8750 minor; 2.5% = 218.75 → round half-even → 218?
      // 8750*25/1000 = 218.75: half-even on 218.75 → 219 is wrong; 218.75
      // rounds to 218.75 → integer minor units: 219 when > .5? Spec says 2.19.
      // 218.75 → nearest is 219? No: .75 > .5 rounds up → 219. Spec: $2.19. OK.
      expect(roundHalfEven(8750 * 25, 1000), 219);
    });

    test('exact halves round to even', () {
      expect(roundHalfEven(150, 100), 2); // 1.5 → 2 (even)
      expect(roundHalfEven(250, 100), 2); // 2.5 → 2 (even)
      expect(roundHalfEven(350, 100), 4); // 3.5 → 4 (even)
    });

    test('spec worked example at a snapshotted 12.5%: 1250 minor', () {
      final quote = simulateQuote(
        const Money(10000, 'USD'),
        commissionRateBps: 1250,
      );
      expect(quote.platformCommission, const Money(1250, 'USD'));
      expect(quote.net, const Money(8750, 'USD'));
    });

    test('default rate is 10% and the provider gets exactly 90%', () {
      final quote = simulateQuote(
        const Money(10000, 'NGN'),
        estimatedGatewayFee: const Money(150, 'NGN'),
      );
      expect(quote.commissionRateBps, 1000);
      expect(quote.platformCommission, const Money(1000, 'NGN'));
      // Suskii absorbs the gateway fee: it is not taken from the provider.
      expect(quote.providerPayout, const Money(9000, 'NGN'));
    });
  });

  group('MockBootstrapRepository', () {
    test('returns pack, user, feature flags and active job banner', () async {
      final repo = MockBootstrapRepository(db, behavior);
      final boot = await repo.getBootstrap();
      expect(boot.countryPack.countryCode, 'NG');
      expect(boot.countryPack.status, CountryStatus.live);
      expect(boot.user?.id, 'user-ada');
      expect(boot.featureFlags['aiConcierge'], isTrue);
      expect(boot.activeJobBanner, isNotNull);
      expect(boot.activeJobBanner!.status.needsAttention, isTrue);
    });

    test(
      'says where Suskii is open, and names a country that is not',
      () async {
        final repo = MockBootstrapRepository(db, behavior);
        final users = MockUserRepository(db, behavior);
        expect(
          (await repo.getBootstrap(countryCode: 'rw')).closedCountry,
          null,
        );

        db.openCountries.remove('RW');
        final boot = await repo.getBootstrap(countryCode: 'rw');
        expect(boot.closedCountry, 'RW');
        expect(boot.openCountries, <String>['NG']);
        // The places that decide by the same list.
        expect(await users.countryAtPoint(-1.9441, 30.0619), isNull);
        await expectLater(
          () => users.changeCountry('RW', idempotencyKey: newIdempotencyKey()),
          throwsA(
            isA<AppError>().having(
              (e) => e.code,
              'code',
              ErrorCodes.countryDisabled,
            ),
          ),
        );
      },
    );

    test('offline mode throws ERR_NETWORK', () async {
      behavior.offline = true;
      final repo = MockBootstrapRepository(db, behavior);
      expect(
        repo.getBootstrap,
        throwsA(
          isA<AppError>().having((e) => e.code, 'code', ErrorCodes.network),
        ),
      );
    });
  });

  group('MockUserRepository', () {
    test('mode switch to provider allowed for verified provider', () async {
      final repo = MockUserRepository(db, behavior);
      expect(
        await repo.setActiveMode(
          UserMode.provider,
          idempotencyKey: newIdempotencyKey(),
        ),
        UserMode.provider,
      );
    });

    test('mode switch blocked for unverified provider', () async {
      behavior.currentUserId = 'user-chidi';
      final repo = MockUserRepository(db, behavior);
      expect(
        () => repo.setActiveMode(
          UserMode.provider,
          idempotencyKey: newIdempotencyKey(),
        ),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            ErrorCodes.providerNotVerified,
          ),
        ),
      );
    });
  });

  group('country follows the person', () {
    test('moves to another open country when nothing is under way', () async {
      db.requests.clear();
      final repo = MockUserRepository(db, behavior);
      final moved = await repo.changeCountry(
        'rw',
        idempotencyKey: newIdempotencyKey(),
      );
      expect(moved.countryCode, 'RW');
    });

    test('an errand in progress holds the move', () async {
      final repo = MockUserRepository(db, behavior);
      final me = await repo.getProfile();
      final any = db.requests.values.first;
      db.requests
        ..clear()
        ..[any.id] = any.copyWith(
          customerId: me.id,
          status: JobStatus.published,
        );
      expect(
        () => repo.changeCountry('RW', idempotencyKey: newIdempotencyKey()),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            ErrorCodes.countryChangeBlocked,
          ),
        ),
      );
    });

    test('a GPS point names its country', () async {
      final repo = MockUserRepository(db, behavior);
      expect(await repo.countryAtPoint(-1.9441, 30.0619), 'RW');
      expect(await repo.countryAtPoint(6.5244, 3.3792), 'NG');
      expect(await repo.countryAtPoint(48.85, 2.35), isNull);
    });
  });

  group('MockOfferRepository', () {
    test(
      'accept locks others and agrees the job with a server breakdown',
      () async {
        final repo = MockOfferRepository(db, behavior);
        final accepted = await repo.acceptOffer(
          'offer-1a',
          idempotencyKey: newIdempotencyKey(),
        );
        expect(accepted.status, OfferStatus.accepted);

        final request = db.requests['req-1']!;
        expect(request.status, JobStatus.agreed);
        expect(request.agreedPrice, const Money(650000, 'NGN'));
        expect(request.agreedBreakdown, isNotNull);
        expect(request.agreedBreakdown!.gross, const Money(650000, 'NGN'));

        final others = db.offers['req-1']!.where(
          (o) => o.id != 'offer-1a' && o.status == OfferStatus.pending,
        );
        expect(others, isEmpty);
      },
    );

    test('expired offers cannot be accepted', () async {
      final repo = MockOfferRepository(db, behavior);
      expect(
        () => repo.acceptOffer('offer-1c', idempotencyKey: newIdempotencyKey()),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            ErrorCodes.offerExpired,
          ),
        ),
      );
    });

    test('negotiation rounds capped per category (default 5)', () async {
      final repo = MockOfferRepository(db, behavior);
      // offer-1b is at round 2; push it past the 5-round cap.
      final current = db.offers['req-1']![1];
      db.offers['req-1']![1] = current.copyWith(round: 5);
      expect(
        () => repo.counterOffer(
          offerId: 'offer-1b',
          amount: const Money(560000, 'NGN'),
          idempotencyKey: newIdempotencyKey(),
        ),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            ErrorCodes.offerRoundsExhausted,
          ),
        ),
      );
    });
  });

  group('MockProviderRepository', () {
    test('self-dealing is blocked', () async {
      final repo = MockProviderRepository(db, behavior);
      expect(
        () => repo.submitOffer(
          requestId: 'req-1',
          amount: const Money(500000, 'NGN'),
          idempotencyKey: newIdempotencyKey(),
        ),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            ErrorCodes.selfDealingBlocked,
          ),
        ),
      );
    });

    test('busy-as-customer rule is configurable', () async {
      final repo = MockProviderRepository(db, behavior);
      expect(
        await repo.setOnline(true, idempotencyKey: newIdempotencyKey()),
        isTrue,
      );
      db.providerBusyRuleEnabled = true;
      // user-ada has req-6 in paymentPending → blocked.
      expect(
        () => repo.setOnline(true, idempotencyKey: newIdempotencyKey()),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            ErrorCodes.providerBusyAsCustomer,
          ),
        ),
      );
    });
  });

  group('MockJobProgressRepository', () {
    test('illegal transitions are rejected', () async {
      final repo = MockJobProgressRepository(db, behavior);
      expect(
        () => repo.requestStatusChange(
          'req-2',
          JobStatus.completedByProvider,
          idempotencyKey: newIdempotencyKey(),
        ),
        throwsA(isA<AppError>()),
      );
      // enRoute → arrived is legal, with a position or a manual reason.
      final updated = await repo.requestStatusChange(
        'req-2',
        JobStatus.arrived,
        idempotencyKey: newIdempotencyKey(),
        reasonCode: 'location_denied',
      );
      expect(updated.status, JobStatus.arrived);
    });

    test('arrival outside the pickup geofence needs a reason', () async {
      final repo = MockJobProgressRepository(db, behavior);
      final pickup = db.requests['req-2']!.pickup.point!;
      final notAtPickup = throwsA(
        isA<AppError>().having((e) => e.code, 'code', ErrorCodes.notAtPickup),
      );
      expect(
        () => repo.requestStatusChange(
          'req-2',
          JobStatus.arrived,
          idempotencyKey: newIdempotencyKey(),
        ),
        notAtPickup,
      );
      expect(
        () => repo.requestStatusChange(
          'req-2',
          JobStatus.arrived,
          idempotencyKey: newIdempotencyKey(),
          location: GeoPoint(
            latitude: pickup.latitude + 0.01,
            longitude: pickup.longitude,
          ),
        ),
        notAtPickup,
      );
      final updated = await repo.requestStatusChange(
        'req-2',
        JobStatus.arrived,
        idempotencyKey: newIdempotencyKey(),
        location: GeoPoint(
          latitude: pickup.latitude + 0.0005,
          longitude: pickup.longitude,
        ),
      );
      expect(updated.status, JobStatus.arrived);
    });
  });

  group('MockRequestRepository', () {
    // As `cancel_request`: an open payment may still be paid (C11).
    for (final (state, id) in <(String, String)>[
      ('paid jobs', 'req-2'),
      ('jobs with a payment open', 'req-6'),
    ]) {
      test('$state cannot be cancelled by the client path', () async {
        final repo = MockRequestRepository(db, behavior);
        await expectLater(
          repo.cancelRequest(
            id,
            'changedMind',
            idempotencyKey: newIdempotencyKey(),
          ),
          throwsA(
            isA<AppError>().having(
              (e) => e.code,
              'code',
              ErrorCodes.jobNotCancellable,
            ),
          ),
        );
      });
    }

    // The form and Ask Suskii's card go one way or another by these answers
    // (the app's PostedErrand): where the mock refused differently, their
    // tests said nothing about the real server.
    group('answers as the server:', () {
      const input = CreateRequestInput(
        categoryId: 'shopping',
        description: 'Buy groceries.',
        pickup: PlaceRef(label: 'Spar Lekki'),
      );
      late MockRequestRepository repo;
      setUp(() => repo = MockRequestRepository(db, behavior));

      Future<void> refused(Future<Object?> call, String code) => expectLater(
        call,
        throwsA(isA<AppError>().having((e) => e.code, 'code', code)),
      );

      test(
        'an errand nobody knows, or that is not theirs, is not found',
        () async {
          final theirs = db.requests.values
              .firstWhere((r) => r.customerId != behavior.currentUserId)
              .id;
          for (final id in <String>['nobody knows it', theirs]) {
            await refused(
              repo.publishRequest(id, idempotencyKey: newIdempotencyKey()),
              ErrorCodes.requestNotFound,
            );
            await refused(
              repo.cancelRequest(
                id,
                'replaced',
                idempotencyKey: newIdempotencyKey(),
              ),
              ErrorCodes.requestNotFound,
            );
          }
        },
      );

      test('what is no draft cannot be posted, whoever is verified', () async {
        behavior.customerVerificationRequired = true;
        final user = db.users[behavior.currentUserId]!;
        db.users[user.id] = user.copyWith(
          customerVerification: VerificationStatus.unverified,
        );
        await refused(
          repo.publishRequest('req-1', idempotencyKey: newIdempotencyKey()),
          ErrorCodes.invalidState,
        );
      });

      test(
        'asked again under its key, it is the errand as it is now',
        () async {
          final [created, posted, cancelled] = <String>[
            for (var i = 0; i < 3; i++) newIdempotencyKey(),
          ];
          final id = (await repo.createRequest(
            input,
            idempotencyKey: created,
          )).id;
          await repo.publishRequest(id, idempotencyKey: posted);
          await repo.cancelRequest(id, 'replaced', idempotencyKey: cancelled);
          for (final again in <JobRequest>[
            await repo.createRequest(input, idempotencyKey: created),
            await repo.publishRequest(id, idempotencyKey: posted),
            await repo.cancelRequest(id, 'replaced', idempotencyKey: cancelled),
          ]) {
            expect(again.id, id);
            expect(again.status, JobStatus.cancelled);
          }
        },
      );

      test('one that is only replaced stays once a provider has '
          'answered', () async {
        for (final status in <JobStatus>[
          JobStatus.offersReceived,
          JobStatus.negotiating,
          JobStatus.agreed,
        ]) {
          final answered = db.requests['req-1']!.copyWith(status: status);
          Future<JobRequest> cancel(String reason) => repo.cancelRequest(
            'req-1',
            reason,
            idempotencyKey: newIdempotencyKey(),
          );
          db.requests['req-1'] = answered;
          await refused(cancel('replaced'), ErrorCodes.jobNotCancellable);
          expect(db.requests['req-1'], answered);
          expect((await cancel('changed_mind')).status, JobStatus.cancelled);
        }
      });

      test('a time that has passed or is too far ahead is refused', () async {
        CreateRequestInput at(Duration ahead) => CreateRequestInput(
          categoryId: input.categoryId,
          description: input.description,
          pickup: input.pickup,
          scheduledAt: repo.serverNow().add(ahead),
        );
        for (final ahead in <Duration>[
          const Duration(seconds: -1),
          const Duration(days: 93),
        ]) {
          await refused(
            repo.createRequest(at(ahead), idempotencyKey: newIdempotencyKey()),
            ErrorCodes.invalidArgument,
          );
        }
        final draft = await repo.createRequest(
          at(const Duration(days: 91)),
          idempotencyKey: newIdempotencyKey(),
        );
        expect(draft.status, JobStatus.draft);
      });
    });

    test('with its answer lost a call is done all the same, once', () async {
      final repo = MockRequestRepository(db, behavior);
      final before = db.requests.length;
      final key = newIdempotencyKey();
      Future<JobRequest> create() => repo.createRequest(
        const CreateRequestInput(
          categoryId: 'shopping',
          description: 'Buy groceries.',
          pickup: PlaceRef(label: 'Spar Lekki'),
        ),
        idempotencyKey: key,
      );
      behavior.answersLost = true;
      for (var i = 0; i < 2; i++) {
        await expectLater(
          create(),
          throwsA(
            isA<AppError>().having((e) => e.code, 'code', ErrorCodes.network),
          ),
        );
      }
      behavior.answersLost = false;
      expect((await create()).id, db.requests.values.last.id);
      expect(db.requests, hasLength(before + 1));
    });

    test('history is paginated and terminal-only', () async {
      final repo = MockRequestRepository(db, behavior);
      final history = await repo.getMyRequestHistory();
      expect(history.every((r) => r.status.isTerminal), isTrue);
      expect(history.map((r) => r.id), contains('req-4'));
    });
  });

  group('MockWalletRepository', () {
    test('withdrawal below country minimum is rejected', () async {
      final repo = MockWalletRepository(db, behavior);
      expect(
        () => repo.requestWithdrawal(
          const Money(500, 'NGN'),
          idempotencyKey: newIdempotencyKey(),
        ),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            ErrorCodes.withdrawalBelowMinimum,
          ),
        ),
      );
    });

    test('withdrawal above balance is rejected', () async {
      final repo = MockWalletRepository(db, behavior);
      expect(
        () => repo.requestWithdrawal(
          const Money(99999900, 'NGN'),
          idempotencyKey: newIdempotencyKey(),
        ),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            ErrorCodes.insufficientBalance,
          ),
        ),
      );
    });
  });

  group('simulated realtime', () {
    test('offers stream seeds then emits a live offer', () async {
      behavior.latency = Duration.zero;
      final repo = MockOfferRepository(db, behavior);
      final stream = repo.watchOffers('req-1');
      final first = await stream.first;
      // Three threads; offer-1b's two answered rows are kept as history.
      expect(first.length, 5);
      expect(currentOffers(first).length, 3);
    });

    test('tracking stream moves from pickup toward destination', () async {
      final repo = MockTrackingRepository(db, behavior);
      final points = await repo.watchProviderLocation('req-2').take(2).toList();
      expect(points.length, 2);
      expect(
        points.last.point.longitude,
        greaterThan(points.first.point.longitude),
      );
    });

    test("reading a chat marks the other side's messages read", () async {
      final repo = MockChatRepository(db, behavior);
      final jobId = db.chats.keys.first;
      final me = behavior.currentUserId;
      bool unreadFromOthers() =>
          db.chats[jobId]!.any((m) => m.senderId != me && m.readAt == null);
      db.chats[jobId]!.add(
        ChatMessage(
          id: 'msg-unread',
          jobId: jobId,
          senderId: 'someone-else',
          type: ChatMessageType.text,
          text: 'Here now',
          createdAt: DateTime.now(),
        ),
      );
      expect(unreadFromOthers(), isTrue);
      await repo.markMessagesRead(jobId);
      expect(unreadFromOthers(), isFalse);
    });

    test('an online provider reports position with no job', () async {
      final repo = MockTrackingRepository(db, behavior);
      const fix = LiveFix(point: GeoPoint(latitude: 6.45, longitude: 3.39));
      await repo.reportPosition(fix);
      expect(db.reportedPositions.single.point, fix.point);
    });
  });
}
