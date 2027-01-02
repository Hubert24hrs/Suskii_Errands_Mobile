import 'dart:async';

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_data/suskii_data.dart';
import 'package:suskii_domain/suskii_domain.dart';
import 'package:suskii_mobile/app/providers.dart';

import 'harness.dart';

/// The mock's errands over a connection that fails when told to. Errands with
/// fireworks are refused when they are posted, as the community rules are
/// (the server checks the words then, never when a draft is saved), and so are
/// those with a pickup north of Nigeria and Rwanda. Ask Suskii's are refused
/// for that before they are written.
class ErrandLine extends MockRequestRepository {
  ErrandLine(super.db, super.behavior) : _before = db.requests.keys.toSet();

  final Set<String> _before;

  /// What the app sent, in order, each with its key.
  final List<(String, String)> sent = <(String, String)>[];

  /// The errands it asked for, in order.
  final List<CreateRequestInput> asked = <CreateRequestInput>[];

  /// The next call of this name reaches nobody.
  String? lose;

  /// The next call of this name is done, and its answer is lost.
  String? loseAnswer;

  /// Holds the answers back until it completes.
  Completer<void>? slow;

  /// The day's limit of new errands is reached.
  bool full = false;

  /// The names of the calls since this was last asked.
  List<String> takeCalls() {
    final names = <String>[for (final (name, _) in sent) name];
    sent.clear();
    return names;
  }

  /// The errands written since the app started: the first first.
  List<JobRequest> get written => <JobRequest>[
    for (final MapEntry(key: id, value: request) in db.requests.entries)
      if (!_before.contains(id)) request,
  ];

  /// Those with their words, as far as nobody cancelled them.
  List<(JobStatus, String)> get open => <(JobStatus, String)>[
    for (final request in written)
      if (!request.status.isTerminal) (request.status, request.description),
  ];

  void _checkPlace(PlaceRef pickup) {
    if ((pickup.point?.latitude ?? 0) > 15) {
      throw const AppError(ErrorCodes.placeOutsideCountry, details: 'pickup');
    }
  }

  Future<T> _call<T>(String name, String key, Future<T> Function() run) async {
    sent.add((name, key));
    if (lose == name) {
      lose = null;
      throw const AppError(ErrorCodes.network);
    }
    final answer = await run();
    await slow?.future;
    if (loseAnswer == name) {
      loseAnswer = null;
      throw const AppError(ErrorCodes.network);
    }
    return answer;
  }

  @override
  Future<JobRequest> createRequest(
    CreateRequestInput input, {
    required String idempotencyKey,
  }) => _call('create', idempotencyKey, () {
    asked.add(input);
    if (full) throw const AppError(ErrorCodes.rateLimited);
    if (input.viaAskSuskii) _checkPlace(input.pickup);
    return super.createRequest(input, idempotencyKey: idempotencyKey);
  });

  @override
  Future<void> setRequestBusinessDetails(
    String jobId,
    RequestBusinessDetails details, {
    required String idempotencyKey,
  }) => _call(
    'details',
    idempotencyKey,
    () => super.setRequestBusinessDetails(
      jobId,
      details,
      idempotencyKey: idempotencyKey,
    ),
  );

  @override
  Future<JobRequest> publishRequest(
    String jobId, {
    required String idempotencyKey,
  }) => _call('publish', idempotencyKey, () {
    if (db.requests[jobId]!.description.contains('fireworks')) {
      throw const AppError(ErrorCodes.contentNotAllowed);
    }
    _checkPlace(db.requests[jobId]!.pickup);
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

/// The app's errands go over an [ErrandLine], which [errandLineOf] gives.
final Override errandLineOverride = requestRepositoryProvider.overrideWith(
  (ref) => ErrandLine(
    ref.watch(mockDatabaseProvider),
    ref.watch(mockBehaviorProvider),
  ),
);

ErrandLine errandLineOf(TestApp app) =>
    app.container.read(requestRepositoryProvider) as ErrandLine;
