-- =============================================================================================
-- The officer's side of a dispute (ADR-0058): the evidence with where each file lives, the
-- facts the platform already holds about the job, and each party's record. All three are read by
-- a dispute officer in the dispute's country (or a super admin) who was not on the job, and each
-- read is audited before anything is returned, as `job_trail` is.
-- =============================================================================================

INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('dispute.dropoff_radius_m', NULL, '150', false)
ON CONFLICT DO NOTHING;

CREATE FUNCTION private.require_dispute_officer(p_dispute_id uuid)
RETURNS public.disputes
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
DECLARE
  v_dispute public.disputes%ROWTYPE;
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_dispute FROM public.disputes d WHERE d.id = p_dispute_id;
  IF NOT FOUND OR NOT private.dispute_scope(v_dispute.request_id) THEN
    RAISE EXCEPTION 'ERR_DISPUTE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF private.is_job_participant(v_dispute.request_id) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501',
      DETAIL = 'you were on this job';
  END IF;
  RETURN v_dispute;
END $$;
REVOKE ALL ON FUNCTION private.require_dispute_officer(uuid) FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------------------------
-- Every piece of evidence, both sides and staff, with the bucket its file is in so the console
-- signs the right one. Files filed before the dispute bucket existed pointed into the job's own
-- folders; those are looked up where they could be.
-- ---------------------------------------------------------------------------------------------
CREATE FUNCTION public.dispute_evidence_list(p_dispute_id uuid)
RETURNS TABLE (id uuid, party text, submitted_by uuid, kind public.evidence_kind,
               storage_path text, bucket text, note text, created_at timestamptz,
               reference jsonb)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  PERFORM private.require_dispute_officer(p_dispute_id);
  PERFORM private.audit_write('dispute.evidence_read', 'public.dispute_evidence',
    p_dispute_id::text, NULL, jsonb_build_object('dispute_id', p_dispute_id), NULL);

  RETURN QUERY
  SELECT e.id,
         coalesce(private.dispute_party(p_dispute_id, e.submitted_by), 'staff'),
         e.submitted_by, e.kind, e.storage_path,
         CASE WHEN e.storage_path IS NULL THEN NULL
              WHEN e.storage_path LIKE p_dispute_id::text || '/%' THEN 'dispute-evidence'
              ELSE (SELECT o.bucket_id FROM storage.objects o
                    WHERE o.name = e.storage_path
                      AND o.bucket_id IN ('job-proofs', 'request-media', 'receipts')
                    ORDER BY o.created_at DESC
                    LIMIT 1) END,
         e.note, e.created_at, e.reference
  FROM public.dispute_evidence e
  WHERE e.dispute_id = p_dispute_id
  ORDER BY e.created_at, e.id;
END $$;
REVOKE ALL ON FUNCTION public.dispute_evidence_list(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.dispute_evidence_list(uuid) TO authenticated;

-- ---------------------------------------------------------------------------------------------
-- What the platform itself recorded about the job, computed rather than shown raw: the officer
-- gets distances, counts and times, not a trail or a transcript. Unknown is NULL, never zero.
-- Mock-location samples are counted but never prove presence.
-- ---------------------------------------------------------------------------------------------
CREATE FUNCTION public.dispute_case_facts(p_dispute_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_dispute  public.disputes%ROWTYPE;
  v_request  public.requests%ROWTYPE;
  v_job      public.jobs%ROWTYPE;
  v_charge   bigint;
  v_category text;
  v_target   extensions.geography;
  v_radius   integer := least(greatest(
                          private.alarm_threshold('dispute.dropoff_radius_m', 150), 10), 5000);
  v_closest  jsonb;
BEGIN
  v_dispute := private.require_dispute_officer(p_dispute_id);
  SELECT * INTO v_request FROM public.requests r WHERE r.id = v_dispute.request_id;
  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = v_dispute.request_id;
  SELECT p.service_charge_minor INTO v_charge FROM public.payments p
  WHERE p.request_id = v_dispute.request_id AND p.kind = 'job'
  ORDER BY (p.status IN ('held', 'refunded', 'partially_refunded')) DESC, p.created_at DESC
  LIMIT 1;
  SELECT c.key INTO v_category FROM public.service_categories c WHERE c.id = v_request.category_id;
  -- The drop-off, or the one address an errand without a destination has.
  v_target := coalesce(v_request.destination_point, v_request.pickup_point);

  PERFORM private.audit_write('dispute.case_facts_read', 'public.disputes', p_dispute_id::text,
    NULL, jsonb_build_object('dispute_id', p_dispute_id, 'request_id', v_dispute.request_id),
    NULL);

  SELECT jsonb_build_object('closest_m_to_dropoff', round(x.dist)::integer,
                            'closest_at', x.recorded_at)
  INTO v_closest
  FROM (SELECT extensions.ST_Distance(s.pos, v_target) AS dist, s.recorded_at
        FROM public.location_samples s
        WHERE s.request_id = v_dispute.request_id AND NOT s.is_mock AND v_target IS NOT NULL
        ORDER BY 1, s.recorded_at
        LIMIT 1) x;

  RETURN jsonb_build_object(
    'job', jsonb_build_object(
      'request_id', v_dispute.request_id,
      'status', v_request.status,
      'frozen_from', v_dispute.frozen_from,
      'agreed_amount_minor', v_job.agreed_amount_minor,
      'service_charge_minor', v_charge,
      'currency', coalesce(v_job.currency, v_request.currency),
      'category', v_category,
      'custom_category_label', v_request.custom_category_label,
      'delivery_pin_required', v_job.delivery_pin_required,
      'pickup_pin_verified_at', v_job.pickup_pin_verified_at,
      'delivery_pin_verified_at', v_job.delivery_pin_verified_at,
      'timeline', jsonb_build_object(
        'scheduled_at', v_request.scheduled_at,
        'assigned_at', v_job.assigned_at,
        'en_route_at', v_job.en_route_at,
        'arrived_at', v_job.arrived_at,
        'started_at', v_job.started_at,
        'completed_at', v_job.completed_at,
        'confirmed_at', v_job.confirmed_at,
        'arrived_minutes_after_scheduled',
          CASE WHEN v_request.scheduled_at IS NOT NULL AND v_job.arrived_at IS NOT NULL
               THEN round(extract(epoch FROM v_job.arrived_at - v_request.scheduled_at)
                          / 60)::integer END)),
    'proofs', coalesce((
      SELECT jsonb_agg(jsonb_build_object(
               'kind', pr.kind,
               'captured_at', pr.device_captured_at,
               'received_at', pr.server_received_at,
               'distance_m_from_address',
                 CASE WHEN pr.device_point IS NOT NULL AND v_target IS NOT NULL
                      THEN round(extensions.ST_Distance(pr.device_point, v_target))::integer END,
               'distance_m_from_pickup',
                 CASE WHEN pr.device_point IS NOT NULL AND v_request.pickup_point IS NOT NULL
                      THEN round(extensions.ST_Distance(pr.device_point,
                                                        v_request.pickup_point))::integer END)
             ORDER BY pr.server_received_at, pr.id)
      FROM public.proofs pr WHERE pr.request_id = v_dispute.request_id), '[]'::jsonb),
    'trail', (
      SELECT jsonb_build_object(
               'samples', count(*),
               'mock_location_samples', count(*) FILTER (WHERE s.is_mock),
               'first_at', min(s.recorded_at),
               'last_at', max(s.recorded_at),
               'within_radius_m', v_radius,
               'first_within_at', min(s.recorded_at) FILTER (
                 WHERE NOT s.is_mock AND v_target IS NOT NULL
                   AND extensions.ST_DWithin(s.pos, v_target, v_radius)))
      FROM public.location_samples s WHERE s.request_id = v_dispute.request_id)
      || coalesce(v_closest, jsonb_build_object('closest_m_to_dropoff', NULL,
                                                'closest_at', NULL)),
    'chat', (
      SELECT jsonb_build_object(
               'customer_messages', count(*) FILTER (WHERE m.sender_id = v_request.customer_id),
               'provider_messages', count(*) FILTER (
                 WHERE m.sender_id = v_job.provider_id OR m.sender_id = v_job.worker_id),
               'customer_last_at', max(m.created_at) FILTER (
                 WHERE m.sender_id = v_request.customer_id),
               'provider_last_at', max(m.created_at) FILTER (
                 WHERE m.sender_id = v_job.provider_id OR m.sender_id = v_job.worker_id),
               'last_message_at', max(m.created_at))
      FROM public.conversations c JOIN public.messages m ON m.conversation_id = c.id
      WHERE c.request_id = v_dispute.request_id),
    'calls', (
      SELECT jsonb_build_object(
               'count', count(*),
               'answered', count(*) FILTER (WHERE c.answered_at IS NOT NULL),
               'total_seconds', coalesce(sum(c.duration_s), 0))
      FROM public.calls c WHERE c.request_id = v_dispute.request_id),
    'goods', jsonb_build_object(
      'float_minor', v_request.item_float_minor,
      'receipts', (CASE WHEN v_job.item_float_receipt_path IS NOT NULL THEN 1 ELSE 0 END)
                  + (SELECT count(*) FROM public.float_top_ups t
                     WHERE t.request_id = v_dispute.request_id AND t.receipt_path IS NOT NULL),
      'receipts_total_minor', v_job.item_float_spent_minor,
      'submitted_at', v_job.item_float_submitted_at,
      'approved_at', v_job.item_float_approved_at,
      'released_minor', v_job.item_float_released_minor,
      'top_ups', (SELECT count(*) FROM public.float_top_ups t
                  WHERE t.request_id = v_dispute.request_id)),
    'evidence', (
      SELECT jsonb_build_object(
               'customer', count(*) FILTER (
                 WHERE private.dispute_party(p_dispute_id, e.submitted_by) = 'customer'),
               'provider', count(*) FILTER (
                 WHERE private.dispute_party(p_dispute_id, e.submitted_by) = 'provider'),
               'staff', count(*) FILTER (
                 WHERE private.dispute_party(p_dispute_id, e.submitted_by) IS NULL))
      FROM public.dispute_evidence e WHERE e.dispute_id = p_dispute_id),
    'windows', jsonb_build_object(
      'customer_evidence_due_at', v_dispute.customer_evidence_due_at,
      'provider_evidence_due_at', v_dispute.provider_evidence_due_at,
      'sla_due_at', v_dispute.sla_due_at),
    'info_requests', coalesce((
      SELECT jsonb_agg(jsonb_build_object('id', i.id, 'party', i.party, 'message', i.message,
                                          'due_at', i.due_at, 'requested_by', i.requested_by,
                                          'created_at', i.created_at)
                       ORDER BY i.created_at, i.id)
      FROM public.dispute_info_requests i WHERE i.dispute_id = p_dispute_id), '[]'::jsonb),
    'staff_notes', coalesce((
      SELECT jsonb_agg(jsonb_build_object('kind', n.kind, 'note', n.note,
                                          'author_id', n.author_id, 'created_at', n.created_at)
                       ORDER BY n.created_at, n.id)
      FROM public.dispute_notes n WHERE n.dispute_id = p_dispute_id), '[]'::jsonb));
END $$;
REVOKE ALL ON FUNCTION public.dispute_case_facts(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.dispute_case_facts(uuid) TO authenticated;

-- ---------------------------------------------------------------------------------------------
-- Each party's record on the side they are on in this dispute, other disputes only, counts and
-- one money total in the dispute's currency. Aggregates only: no other job, person or case is
-- named, so this cannot be used to browse somebody's history.
-- ---------------------------------------------------------------------------------------------
CREATE FUNCTION private.dispute_side_history(
  p_user uuid, p_side text, p_currency char(3), p_exclude uuid)
RETURNS jsonb
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  WITH jobs AS (
    SELECT j.request_id, j.completed_at, j.currency, r.customer_id, j.provider_id, j.worker_id
    FROM public.jobs j JOIN public.requests r ON r.id = j.request_id
    WHERE (p_side = 'customer' AND r.customer_id = p_user)
       OR (p_side = 'provider' AND (j.provider_id = p_user OR j.worker_id = p_user))
  ), cases AS (
    SELECT d.*, jb.currency,
           CASE WHEN d.opened_by = p_user THEN 'self'
                -- A provider's worker opening it is the provider's side opening it.
                WHEN p_side = 'provider' AND d.opened_by IN (jb.provider_id, jb.worker_id)
                  THEN 'self'
                WHEN p_side = 'customer' AND d.opened_by IN (jb.provider_id, jb.worker_id)
                  THEN 'other'
                WHEN p_side = 'provider' AND d.opened_by = jb.customer_id THEN 'other'
                ELSE 'staff' END AS opener
    FROM public.disputes d JOIN jobs jb ON jb.request_id = d.request_id
    WHERE d.id <> p_exclude
  )
  SELECT CASE WHEN p_user IS NULL THEN NULL ELSE jsonb_build_object(
    'jobs_completed', (SELECT count(*) FROM jobs WHERE jobs.completed_at IS NOT NULL),
    'disputes_opened', (SELECT count(*) FROM cases WHERE cases.opener = 'self'),
    -- Opened by the other side of that job. One support opened is neither side's doing.
    'disputes_against', (SELECT count(*) FROM cases WHERE cases.opener = 'other'),
    'disputes_opened_by_staff', (SELECT count(*) FROM cases WHERE cases.opener = 'staff'),
    'faults_found', (SELECT count(*) FROM cases
                     WHERE cases.status = 'resolved' AND cases.fault = p_side),
    'refunds_minor_total', (SELECT coalesce(sum(cases.refund_minor), 0) FROM cases
                            WHERE cases.status = 'resolved' AND cases.currency = p_currency),
    'outcomes', coalesce((SELECT jsonb_object_agg(o.resolution_key, o.n)
                          FROM (SELECT cases.resolution_key, count(*) AS n FROM cases
                                WHERE cases.status = 'resolved'
                                  AND cases.resolution_key IS NOT NULL
                                GROUP BY cases.resolution_key) o), '{}'::jsonb),
    'currency', p_currency) END;
$$;
REVOKE ALL ON FUNCTION private.dispute_side_history(uuid, text, char, uuid)
  FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.dispute_party_history(p_dispute_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_dispute  public.disputes%ROWTYPE;
  v_customer uuid;
  v_provider uuid;
  v_currency char(3);
BEGIN
  v_dispute := private.require_dispute_officer(p_dispute_id);
  SELECT r.customer_id, j.provider_id, coalesce(j.currency, r.currency)
  INTO v_customer, v_provider, v_currency
  FROM public.requests r LEFT JOIN public.jobs j ON j.request_id = r.id
  WHERE r.id = v_dispute.request_id;

  PERFORM private.audit_write('dispute.party_history_read', 'public.disputes',
    p_dispute_id::text, NULL, jsonb_build_object('dispute_id', p_dispute_id), NULL);

  RETURN jsonb_build_object(
    'customer', private.dispute_side_history(v_customer, 'customer', v_currency, p_dispute_id),
    'provider', private.dispute_side_history(v_provider, 'provider', v_currency, p_dispute_id));
END $$;
REVOKE ALL ON FUNCTION public.dispute_party_history(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.dispute_party_history(uuid) TO authenticated;
