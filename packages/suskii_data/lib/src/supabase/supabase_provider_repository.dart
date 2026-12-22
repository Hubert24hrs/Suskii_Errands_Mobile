import 'dart:async';
import 'dart:math' show min;

import 'package:clock/clock.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';

import 'supabase_gateway.dart';
import 'supabase_mappers.dart';
import 'supabase_request_repository.dart';

/// ProviderRepository over Supabase: the open-requests feed comes from
/// `provider_feed` (approximate locations — the customer's exact pickup is
/// not exposed until assignment), offers from `create_offer`, and the online
/// toggle from `set_online`. Assigned jobs read through the same request-row
/// loader as the customer side.
class SupabaseProviderRepository implements ProviderRepository {
  SupabaseProviderRepository(this._gateway);

  final SupabaseGateway _gateway;

  static const String _offerColumns =
      'id, thread_id, request_id, provider_id, author_side, amount_minor, '
      'currency, message, status, round, expires_at, created_at';

  @override
  Future<ProviderHomeSummary> getHomeSummary() async {
    // One call (CR-20260923-05, contracts 2.0.0): online, standing, today's
    // earnings and completed jobs in the provider's time zone, open requests
    // nearby, and documents within thirty days of expiry.
    final rows = await _gateway.rpc('provider_home_summary');
    final list = List<Map<String, dynamic>>.from(rows as List<dynamic>);
    if (list.isEmpty) throw const AppError(ErrorCodes.unknown);
    return providerHomeSummaryFromRow(list.first);
  }

  @override
  Stream<List<JobRequest>> watchNearbyRequests() {
    // provider_feed is a one-shot RPC; the stream re-runs it at listen time,
    // whenever a notification reaches the provider (a match is one) and on
    // the refresh timer.
    late StreamController<List<JobRequest>> controller;
    StreamSubscription<void>? sub;
    var refreshing = false;
    var dirty = false;
    controller = StreamController<List<JobRequest>>(
      onListen: () {
        Future<void> refresh() async {
          if (refreshing) {
            dirty = true;
            return;
          }
          refreshing = true;
          try {
            if (!controller.isClosed) controller.add(await _feed());
          } on Object catch (error) {
            if (!controller.isClosed) controller.addError(error);
          } finally {
            refreshing = false;
            if (dirty) {
              dirty = false;
              await refresh();
            }
          }
        }

        sub = _gateway
            .refreshes(
              topics: <String>['user:${_gateway.currentAuthUserId}'],
              every: const Duration(seconds: 30),
            )
            .listen((_) => unawaited(refresh()));
      },
      onCancel: () async {
        await sub?.cancel();
        await controller.close();
      },
    );
    return controller.stream;
  }

  Future<List<JobRequest>> _feed() async {
    final rows = await _gateway.rpc('provider_feed');
    return List<Map<String, dynamic>>.from(rows as List<dynamic>)
        .map(jobRequestFromFeedRow)
        .toList(growable: false);
  }

  // Offers are broadcast per thread (`request:<id>:provider:<id>`), never to a
  // provider's own topic, so the timer brings a counter here, at the pace the
  // customer's board refreshes. Only the newest: an offer lapses in minutes,
  // and an open page must not fetch months of them every few seconds.
  @override
  Stream<List<Offer>> watchMyOffers() => _gateway.streamRead(() async {
    final rows = await _gateway.selectList(
      'offers',
      _offerColumns,
      column: 'provider_id',
      value: _gateway.currentAuthUserId!,
      orderBy: 'created_at',
      ascending: false,
      limit: 200,
    );
    // The provider's own offers — the display card is the caller's own, so
    // no get_provider_card lookup.
    return rows.map((row) => offerFromRow(row)).toList(growable: false);
  }, every: const Duration(seconds: 10));

  /// The jobs this person runs, newest first: the ones whose offer was
  /// theirs, and the ones a business handed them (V4). Asked for in one read,
  /// because from the payment on an ordinary job names the same person twice.
  Future<List<Map<String, dynamic>>> _myJobRows({int? limit}) =>
      _gateway.selectWhereAny(
        'jobs',
        'request_id, confirmed_at',
        anyOf: const <String>['provider_id', 'worker_id'],
        value: _gateway.currentAuthUserId!,
        orderBy: 'created_at',
        ascending: false,
        limit: limit,
      );

  /// How many ids go into one read: they travel in the address, which has a
  /// length the server cuts at.
  static const int _idsPerRead = 100;

  Future<List<JobRequest>> _requestsOf(
    Iterable<Map<String, dynamic>> jobs, {
    String? before,
  }) async {
    final ids = jobs
        .map((row) => SupabaseGateway.asId(row['request_id']))
        .toList(growable: false);
    final requests = <JobRequest>[];
    for (var i = 0; i < ids.length; i += _idsPerRead) {
      final rows = await _gateway.selectList(
        'requests',
        requestRowColumns,
        inColumn: 'id',
        inValues: ids.sublist(i, min(i + _idsPerRead, ids.length)),
        ltColumn: before == null ? null : 'created_at',
        ltValue: before,
      );
      requests.addAll(rows.map(jobRequestFromRow));
    }
    return requests..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }

  /// Whether a job can still be among the active ones, by its own row alone:
  /// one finished more than a week ago is not worth reading every few seconds.
  static bool _mayBeActive(Map<String, dynamic> job, DateTime now) {
    final at = job['confirmed_at'];
    return at == null ||
        now.difference(SupabaseGateway.asTimestamp(at)) <
            finishedJobStaysActive;
  }

  @override
  Stream<List<JobRequest>> watchMyJobs() => _gateway.streamRead(() async {
    final now = clock.now();
    final jobs = await _myJobRows(limit: 200);
    final requests = await _requestsOf(
      jobs.where((job) => _mayBeActive(job, now)),
    );
    // Under way, or finished within the week (owner, 2026-12-08).
    return List<JobRequest>.unmodifiable(
      requests.where((request) => request.showsAmongActive(now)),
    );
  }, topics: <String>['user:${_gateway.currentAuthUserId}']);

  @override
  Future<List<JobRequest>> getMyJobsHistory({
    String? cursor,
    int limit = 20,
  }) async {
    // Cursor is the last row's created_at (ISO-8601), same convention as the
    // customer history. Status filtering is client-side: one IN filter per
    // query, and the id list needs it.
    final requests = await _requestsOf(await _myJobRows(), before: cursor);
    return requests
        .where((request) => !request.showsAmongActive(clock.now()))
        .take(limit)
        .toList(growable: false);
  }

  @override
  Future<Offer> submitOffer({
    required String requestId,
    required Money amount,
    required String idempotencyKey,
    String? message,
  }) async {
    final id = await _gateway.rpc('create_offer', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_request_id': requestId,
      'p_amount_minor': amount.minorUnits,
      'p_message': message,
    });
    final row = await _gateway.selectSingle(
      'offers',
      _offerColumns,
      column: 'id',
      value: SupabaseGateway.asId(id),
    );
    if (row == null) throw const AppError(ErrorCodes.unknown);
    return offerFromRow(row);
  }

  @override
  Future<bool> setOnline(bool online, {required String idempotencyKey}) async {
    // set_online takes no idempotency key (a plain state toggle — replays are
    // naturally idempotent); the interface's key is unused here.
    final result = await _gateway.rpc('set_online', <String, Object?>{
      'p_online': online,
    });
    return result as bool;
  }
}
