import 'package:clock/clock.dart';
import 'package:suskii_core/suskii_core.dart';
import 'package:suskii_domain/suskii_domain.dart';

import 'supabase_gateway.dart';
import 'supabase_mappers.dart';

/// Explicit columns (contracts v1 narrows column grants on several tables).
/// `service_categories(key)` embeds the category key via the category_id
/// FK (rows store the uuid; the domain carries the key). `jobs(...)` embeds
/// the to-one job row that exists once an offer has been accepted.
///
/// The job's commission and net are not selected: they are the provider's
/// alone (ADR-0040) and come from `get_job_earnings`, which answers nobody
/// else, so a customer's screen cannot show them by mistake. The columns
/// are revoked from clients once this app is the minimum supported version.
const String requestRowColumns =
    'id, customer_id, is_custom_category, custom_category_label, '
    'description, urgency, status, pickup_point, pickup_label, '
    'pickup_landmark_note, destination_point, destination_label, '
    'destination_landmark_note, scheduled_at, preferred_price_minor, '
    'item_float_minor, declared_value_minor, currency, expires_at, '
    'created_at, picked_thread_id, service_categories(key), '
    'jobs(provider_id, worker_id, agreed_amount_minor, currency, tip_minor, '
    'confirmed_at)';

/// Loads one request row (with embeds) and its media paths, mapped to the
/// domain entity. Shared with the job-progress repository, whose status
/// mutations return the same entity.
Future<JobRequest?> loadJobRequestRow(
  SupabaseGateway gateway,
  String jobId,
) async {
  final row = await gateway.selectSingle(
    'requests',
    requestRowColumns,
    column: 'id',
    value: jobId,
  );
  if (row == null) return null;
  final media = await gateway.selectList(
    'request_media',
    'storage_path',
    column: 'request_id',
    value: jobId,
    orderBy: 'created_at',
  );
  return jobRequestFromRow(
    row,
    mediaPaths: media
        .map((m) => m['storage_path'] as String)
        .toList(growable: false),
  );
}

/// RequestRepository over Supabase: drafts/publish/cancel go through the
/// contract RPCs (the server owns the state machine and fees); reads are
/// RLS-scoped selects on `requests` with the category-key and to-one `jobs`
/// embeds.
class SupabaseRequestRepository implements RequestRepository {
  SupabaseRequestRepository(this._gateway);

  final SupabaseGateway _gateway;

  // Active: everything under way, plus closed, because a job closed within
  // the week since it finished still shows there (owner, 2026-12-08).
  static final List<String> _activeCandidateStatuses = <String>[
    for (final status in JobStatus.values)
      if (!status.isTerminal || status == JobStatus.closed)
        jobStatusToWire(status),
  ];

  // History: what has ended, and what finished more than a week ago.
  static final List<String> _historyCandidateStatuses = <String>[
    for (final status in JobStatus.values)
      if (status.isTerminal || status.isFinished) jobStatusToWire(status),
  ];

  /// A job this person does for somebody else, not a request of theirs. The
  /// server lets the provider and the worker read it, and for good, so these
  /// lists showed it as their own (C10). A request placed for their business
  /// is somebody else's row too, and stays.
  bool _doneByMe(Map<String, dynamic> row) {
    final me = _gateway.currentAuthUserId;
    if (me == null || row['customer_id'] == me) return false;
    final embed = row['jobs'];
    final job = embed is List && embed.isNotEmpty ? embed.first : embed;
    return job is Map && (job['provider_id'] == me || job['worker_id'] == me);
  }

  @override
  Future<List<JobRequest>> getMyActiveJobs() async {
    final rows = await _gateway.selectList(
      'requests',
      requestRowColumns,
      inColumn: 'status',
      inValues: _activeCandidateStatuses,
      orderBy: 'created_at',
      ascending: false,
    );
    final now = clock.now();
    // Newest first, as the server ordered them.
    return rows
        .where((row) => !_doneByMe(row))
        .map(jobRequestFromRow)
        .where((JobRequest request) => request.showsAmongActive(now))
        .toList(growable: false);
  }

  @override
  Future<List<JobRequest>> getMyRequestHistory({
    String? cursor,
    int limit = 20,
  }) async {
    // Cursor is the last row's created_at (ISO-8601) — an opaque page token,
    // same as the mock's use of the last row's id.
    //
    // A job finished within the week is still among the active ones, and one
    // done for somebody else is not theirs. Only the app can tell: so both
    // filters run before the page limit, reading on until `limit` rows pass
    // them or the server runs out.
    final now = clock.now();
    final out = <JobRequest>[];
    Object? after = cursor;
    while (out.length < limit) {
      final rows = await _gateway.selectList(
        'requests',
        requestRowColumns,
        inColumn: 'status',
        inValues: _historyCandidateStatuses,
        ltColumn: after == null ? null : 'created_at',
        ltValue: after,
        orderBy: 'created_at',
        ascending: false,
        limit: limit,
      );
      out.addAll(
        rows
            .where((row) => !_doneByMe(row))
            .map(jobRequestFromRow)
            .where((JobRequest request) => !request.showsAmongActive(now))
            .take(limit - out.length),
      );
      if (rows.length < limit) break;
      after = rows.last['created_at'];
      if (after == null) break;
    }
    return out.toList(growable: false);
  }

  @override
  Stream<JobRequest> watchJob(String jobId) {
    var shown = false;
    // The requests row carries the status; every jobs-row money change happens
    // in the same transaction as a requests status change, so re-reading the
    // joins on each requests event stays consistent. Media are immutable
    // after creation, but cheap to re-read here (one job only).
    return _gateway
        .streamRows(
          'requests',
          filterColumn: 'id',
          filterValue: jobId,
          topics: <String>['job:$jobId'],
          every: const Duration(seconds: 10),
        )
        .asyncMap((_) async {
          final request = await loadJobRequestRow(_gateway, jobId);
          if (request == null && !shown) {
            throw const AppError(ErrorCodes.requestNotFound);
          }
          shown = true;
          return request;
        })
        .where((request) => request != null)
        .cast<JobRequest>();
  }

  @override
  Future<JobRequest> createRequest(
    CreateRequestInput input, {
    required String idempotencyKey,
  }) async {
    final pickupPoint = input.pickup.point;
    final destinationPoint = input.destination?.point;
    final id = await _gateway.rpc('create_request', <String, Object?>{
      'p_idempotency_key': idempotencyKey,
      'p_category_key': input.categoryId,
      'p_description': input.description,
      'p_pickup_label': input.pickup.label,
      'p_urgency': input.urgency.name,
      'p_is_custom_category': input.isCustomCategory ? true : null,
      'p_custom_category_label': input.customCategoryLabel,
      'p_pickup_landmark_note': input.pickup.landmarkNote,
      'p_pickup_lat': pickupPoint?.latitude,
      'p_pickup_lng': pickupPoint?.longitude,
      'p_destination_label': input.destination?.label,
      'p_destination_landmark_note': input.destination?.landmarkNote,
      'p_destination_lat': destinationPoint?.latitude,
      'p_destination_lng': destinationPoint?.longitude,
      // The customer picks on the phone's clock, and a local time prints no
      // offset: unconverted, the server reads it as UTC.
      'p_scheduled_at': input.scheduledAt?.toUtc().toIso8601String(),
      'p_preferred_price_minor': input.preferredPrice?.minorUnits,
      'p_item_float_minor': input.itemFloat?.minorUnits,
      'p_declared_value_minor': input.declaredValue?.minorUnits,
      'p_media_paths': input.mediaPaths.isEmpty ? null : input.mediaPaths,
      'p_created_via': input.viaAskSuskii ? 'concierge' : null,
    });
    final created = await loadJobRequestRow(_gateway, SupabaseGateway.asId(id));
    if (created == null) throw const AppError(ErrorCodes.unknown);
    return created;
  }

  @override
  Future<JobRequest> publishRequest(
    String jobId, {
    required String idempotencyKey,
  }) => _mutate('publish_request', jobId, <String, Object?>{
    'p_idempotency_key': idempotencyKey,
  });

  @override
  Future<void> setRequestBusinessDetails(
    String jobId,
    RequestBusinessDetails details, {
    required String idempotencyKey,
  }) async {
    await _gateway.rpc(
      'set_request_business_details',
      <String, Object?>{
        // The required arguments are named here so the contract check can see them.
        'p_idempotency_key': idempotencyKey,
        'p_request_id': jobId,
        'p_organization_id': details.organizationId,
        ...requestBusinessDetailsParams(jobId, details, idempotencyKey),
      },
      // Before 20261231210000 the business has no default: a call that leaves
      // it out finds no function there, and the errand could not be made
      // personal again. Its null works before and after.
      true,
    );
  }

  @override
  Future<RequestBusinessDetails?> getRequestBusinessDetails(
    String jobId,
  ) async {
    final row = await _gateway.selectSingle(
      'request_business_details',
      'organization_id, po_reference, cost_center, onsite_contact_name, '
          'onsite_contact_phone, invoice_required, organizations(legal_name)',
      column: 'request_id',
      value: jobId,
    );
    if (row == null) return null;
    final org = row['organizations'];
    return RequestBusinessDetails(
      organizationId: row['organization_id'] as String?,
      organizationName: org is Map ? org['legal_name'] as String? : null,
      poReference: row['po_reference'] as String?,
      costCenter: row['cost_center'] as String?,
      onsiteContactName: row['onsite_contact_name'] as String?,
      onsiteContactPhone: row['onsite_contact_phone'] as String?,
      invoiceRequired: row['invoice_required'] as bool? ?? false,
    );
  }

  @override
  Future<JobRequest> cancelRequest(
    String jobId,
    String reasonKey, {
    required String idempotencyKey,
  }) => _mutate('cancel_request', jobId, <String, Object?>{
    'p_idempotency_key': idempotencyKey,
    'p_reason_code': reasonKey,
  });

  /// The transition RPCs return the new status scalar; the entity needs the
  /// full row, so every mutation re-selects.
  Future<JobRequest> _mutate(
    String function,
    String jobId,
    Map<String, Object?> args,
  ) async {
    await _gateway.rpc(function, <String, Object?>{
      'p_request_id': jobId,
      ...args,
    });
    final updated = await loadJobRequestRow(_gateway, jobId);
    if (updated == null) throw const AppError(ErrorCodes.unknown);
    return updated;
  }
}

String? _blankToNull(String? value) {
  final trimmed = value?.trim();
  return trimmed == null || trimmed.isEmpty ? null : trimmed;
}

/// The `set_request_business_details` arguments. A personal request sends
/// only the organization (null), so nothing business-shaped survives on it.
Map<String, Object?> requestBusinessDetailsParams(
  String jobId,
  RequestBusinessDetails details,
  String idempotencyKey,
) {
  final orgId = details.organizationId;
  return <String, Object?>{
    'p_idempotency_key': idempotencyKey,
    'p_request_id': jobId,
    'p_organization_id': orgId,
    'p_po_reference': orgId == null ? null : _blankToNull(details.poReference),
    'p_cost_center': orgId == null ? null : _blankToNull(details.costCenter),
    'p_onsite_contact_name': orgId == null
        ? null
        : _blankToNull(details.onsiteContactName),
    'p_onsite_contact_phone': orgId == null
        ? null
        : _blankToNull(details.onsiteContactPhone),
    'p_invoice_required': orgId != null && details.invoiceRequired,
  };
}
