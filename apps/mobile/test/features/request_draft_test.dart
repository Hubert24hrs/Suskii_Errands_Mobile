import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_l10n/suskii_l10n.dart';
import 'package:suskii_mobile/app/providers.dart';
import 'package:suskii_mobile/app/router.dart';
import 'package:suskii_mobile/features/customer/request_draft.dart';

import '../support/drive.dart';
import '../support/harness.dart';

final AppLocalizations l10n = lookupAppLocalizations(const Locale('en'));

/// The mock's requests, refusing a post that names something Suskii does not
/// carry (the server checks the words when a draft is published, never when
/// it is saved), and losing calls when told to.
class _Requests extends MockRequestRepository {
  _Requests(super.db, super.behavior);

  final List<String> calls = <String>[];

  /// The next call of this name reaches nobody.
  String? lose;

  /// The next call of this name lands, and its answer is lost.
  String? loseAnswer;

  Future<T> _call<T>(String name, String key, Future<T> Function() run) async {
    calls.add('$name $key');
    if (lose == name) {
      lose = null;
      throw const AppError(ErrorCodes.network);
    }
    final result = await run();
    if (loseAnswer == name) {
      loseAnswer = null;
      throw const AppError(ErrorCodes.network);
    }
    return result;
  }

  List<String> keysOf(String name) => <String>[
    for (final call in calls)
      if (call.startsWith('$name ')) call.substring(name.length + 1),
  ];

  @override
  Future<JobRequest> createRequest(
    CreateRequestInput input, {
    required String idempotencyKey,
  }) => _call(
    'create',
    idempotencyKey,
    () => super.createRequest(input, idempotencyKey: idempotencyKey),
  );

  @override
  Future<JobRequest> publishRequest(
    String jobId, {
    required String idempotencyKey,
  }) => _call('publish', idempotencyKey, () {
    if (db.requests[jobId]!.description.contains('fireworks')) {
      throw const AppError(ErrorCodes.contentNotAllowed);
    }
    return super.publishRequest(jobId, idempotencyKey: idempotencyKey);
  });

  @override
  Future<JobRequest> cancelRequest(
    String jobId,
    String reasonKey, {
    required String idempotencyKey,
  }) => _call(
    'cancel',
    idempotencyKey,
    () => super.cancelRequest(jobId, reasonKey, idempotencyKey: idempotencyKey),
  );
}

/// C9: after a refused or failed publish every correction was ignored: the
/// form kept publishing the draft it had saved first.
void main() {
  CreateRequestInput input(String description, {int? priceMinor}) =>
      CreateRequestInput(
        categoryId: 'parcel_delivery',
        description: description,
        pickup: const PlaceRef(label: 'Opebi Road'),
        preferredPrice: priceMinor == null ? null : Money(priceMinor, 'NGN'),
      );

  group('the draft behind a post', () {
    late _Requests requests;
    late RequestDraft draft;
    setUp(() {
      requests = _Requests(
        MockDatabase(),
        MockBehavior(latency: Duration.zero),
      );
      draft = RequestDraft();
    });

    test('is replayed while nothing changed', () async {
      final id = await draft.ensure(requests, input('A parcel'));
      requests.lose = 'publish';
      await expectLater(draft.publish(requests), throwsA(isA<AppError>()));
      expect(await draft.ensure(requests, input('A parcel')), id);
      final posted = await draft.publish(requests);
      expect(posted.id, id);
      expect(requests.keysOf('create'), hasLength(1));
      expect(requests.keysOf('publish').toSet(), hasLength(1));
      expect(requests.keysOf('cancel'), isEmpty);
    });

    test('is replaced when the customer corrects it', () async {
      final first = await draft.ensure(requests, input('Two fireworks'));
      await expectLater(draft.publish(requests), throwsA(isA<AppError>()));
      final second = await draft.ensure(requests, input('Two candles'));
      final posted = await draft.publish(requests);
      expect(second, isNot(first));
      expect(posted.description, 'Two candles');
      expect(requests.db.requests[first]!.status, JobStatus.cancelled);
      expect(requests.keysOf('create').toSet(), hasLength(2));
      expect(requests.keysOf('publish').toSet(), hasLength(2));
    });

    test('is not left live when its publish got no answer', () async {
      final first = await draft.ensure(requests, input('A parcel'));
      requests.loseAnswer = 'publish';
      await expectLater(draft.publish(requests), throwsA(isA<AppError>()));
      expect(requests.db.requests[first]!.status, JobStatus.published);

      // The network is still down: nothing new until the old one is gone.
      requests.lose = 'cancel';
      final corrected = input('A parcel', priceMinor: 500000);
      await expectLater(
        draft.ensure(requests, corrected),
        throwsA(isA<AppError>()),
      );
      expect(requests.keysOf('create'), hasLength(1));

      final second = await draft.ensure(requests, corrected);
      expect(requests.keysOf('cancel').toSet(), hasLength(1));
      expect(requests.db.requests[first]!.status, JobStatus.cancelled);
      expect(requests.db.requests[second]!.preferredPrice!.minorUnits, 500000);
    });

    test('is found again when its own answer was lost', () async {
      requests.loseAnswer = 'create';
      await expectLater(
        draft.ensure(requests, input('A parcel')),
        throwsA(isA<AppError>()),
      );
      final lost = requests.db.requests.values.last.id;
      await draft.ensure(requests, input('A small parcel'));
      expect(requests.db.requests[lost]!.status, JobStatus.cancelled);
    });
  });

  testWidgets('the form posts the correction, not the refused text', (
    tester,
  ) async {
    late _Requests requests;
    final app = await TestApp.pump(
      tester,
      prefs: const <String, Object>{'welcome_seen': true},
      overrides: [
        requestRepositoryProvider.overrideWith(
          (ref) => requests = _Requests(
            ref.watch(mockDatabaseProvider),
            ref.watch(mockBehaviorProvider),
          ),
        ),
        homePlaceProvider.overrideWith(
          (ref) async => const HomePlace(
            id: 'home',
            label: 'Opebi Road',
            point: GeoPoint(latitude: 6.6, longitude: 3.35),
          ),
        ),
      ],
    );
    await signInThroughUi(tester);
    await goTo(
      tester,
      app,
      '${AppRoutes.customerRequestsNew}?categoryId=errands_delivery'
      '&description=Two%20fireworks',
    );
    final before = app.database.requests.length;
    await tapOn(tester, find.text(l10n.createPublish));
    expect(find.text(l10n.errContentNotAllowed), findsWidgets);

    await enterInto(tester, l10n.createDescriptionLabel, 'Two candles');
    await tapOn(tester, find.text(l10n.createPublish));
    final posted = app.database.requests.values
        .skip(before)
        .where((r) => r.status == JobStatus.published)
        .toList();
    expect(posted.map((r) => r.description), <String>['Two candles']);
    expect(
      app.container.read(routerProvider).state.uri.path,
      AppRoutes.customerRequestDetailPath(posted.single.id),
    );
    expect(requests.keysOf('cancel'), hasLength(1));
    await app.dispose(tester);
  });
}
