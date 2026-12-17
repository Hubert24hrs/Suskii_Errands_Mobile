-- Audit 2026-12-17 (docs/audit/AUDIT-2026-12-17.md). Two classes, each a check added to a
-- function's latest definition; signatures, grants and every other behaviour are unchanged.
--
-- C.1  Country scope, the remainder of B.1 (20261214120000). has_admin_role lets country_admin
--      stand in for support_agent and verification_officer, and a scoped officer has a
--      country_scope, but these paths checked the role alone: signing any user out, working any
--      country's disputes, reading chats and calls through any country's ticket or dispute, and
--      the user and business look-ups. Each now asks the scope helper its table already uses.
-- C.2  An admin cannot approve the KYC of an account they onboarded themselves, which
--      admin-onboard creates already confirmed on a number the admin chooses.
-- M.1  Meet: a member on a discovery hold (a suspected minor) could still like, and so match
--      with, the admirers in their own set. meet_swipe now checks reachability both ways for a
--      like, as meet_send_message already did.
-- M.2  Meet-ups ignored Meet's refusals: somebody refused as a minor, revoked, held, or
--      suspended from Meet could still host or join in-person events in Meet's Events tab.
-- M.3  create_meetup counted the host's live events without a lock, so two creates at once
--      could both pass the limit.

-- C.1. Latest definition: 20260921120800_support_and_admin.sql.
CREATE OR REPLACE FUNCTION private.support_ticket_scope(p_request_id uuid)
RETURNS boolean
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT p_request_id IS NOT NULL
     AND private.admin_may_read_request(p_request_id, ARRAY['support_agent']::public.admin_role[])
     AND EXISTS (SELECT 1 FROM public.support_tickets t WHERE t.request_id = p_request_id);
$$;

-- C.1. Latest definition: 20260921121400_disputes.sql.
CREATE OR REPLACE FUNCTION private.dispute_scope(p_request_id uuid)
RETURNS boolean
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT p_request_id IS NOT NULL
     AND private.admin_may_read_request(p_request_id, ARRAY['dispute_officer']::public.admin_role[])
     AND EXISTS (SELECT 1 FROM public.disputes d WHERE d.request_id = p_request_id);
$$;

-- C.1. Latest definition: 20260922120600_admin_people.sql.
CREATE OR REPLACE FUNCTION public.admin_revoke_user_sessions(
  p_idempotency_key text, p_user_id uuid, p_reason_key text)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid   uuid := private.require_user();
  v_claim jsonb;
  v_count integer;
BEGIN
  IF NOT private.has_admin_role(
       ARRAY['super_admin', 'support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF p_reason_key IS NULL OR p_reason_key !~ '^[a-z0-9_]{3,60}$' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  -- In the caller's countries only, and never another member of staff unless the caller is a
  -- super admin: signing out the people who would investigate is the abuse this function invites.
  IF NOT private.admin_may_read_user(p_user_id, ARRAY['support_agent']::public.admin_role[])
     OR (EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id = p_user_id)
         AND NOT private.has_admin_role(ARRAY['super_admin']::public.admin_role[])) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'admin_revoke_user_sessions',
    jsonb_build_object('user_id', p_user_id, 'reason_key', p_reason_key));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'revoked')::integer;
  END IF;

  DELETE FROM auth.sessions s WHERE s.user_id = p_user_id;
  GET DIAGNOSTICS v_count = ROW_COUNT;

  PERFORM private.notify(p_user_id, 'system',
    'notification.account.sessions_revoked.title', 'notification.account.sessions_revoked.body',
    jsonb_build_object('reason_key', p_reason_key), '/settings/security');
  PERFORM private.audit_write('admin.revoke_sessions', 'auth.sessions', p_user_id::text,
    NULL, jsonb_build_object('revoked', v_count), p_reason_key);
  PERFORM private.emit_event('admin', p_user_id::text, 'user.sessions_revoked',
    jsonb_build_object('user_id', p_user_id, 'revoked', v_count, 'reason_key', p_reason_key,
                       'by', v_uid));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('revoked', v_count));
  RETURN v_count;
END $$;

-- C.1. Latest definition: 20260921121400_disputes.sql.
CREATE OR REPLACE FUNCTION public.dispute_queue(p_limit integer DEFAULT 50)
RETURNS SETOF public.disputes
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NOT private.has_admin_role(
       ARRAY['super_admin', 'dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  SELECT * FROM public.disputes d WHERE d.status IN ('open', 'under_review')
    AND private.admin_may_read_request(d.request_id, ARRAY['dispute_officer']::public.admin_role[])
  ORDER BY d.sla_due_at
  LIMIT least(greatest(coalesce(p_limit, 50), 1), 200);
END $$;

-- C.1. Latest definition: 20260921121400_disputes.sql.
CREATE OR REPLACE FUNCTION public.assign_dispute(
  p_idempotency_key text, p_dispute_id uuid, p_officer_id uuid)
RETURNS public.dispute_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_dispute public.disputes%ROWTYPE;
BEGIN
  IF NOT private.has_admin_role(
       ARRAY['super_admin', 'dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'assign_dispute',
    jsonb_build_object('dispute_id', p_dispute_id, 'officer_id', p_officer_id));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.dispute_status;
  END IF;

  SELECT * INTO v_dispute FROM public.disputes d WHERE d.id = p_dispute_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_DISPUTE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF NOT private.admin_may_read_request(v_dispute.request_id,
                                        ARRAY['dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF v_dispute.status NOT IN ('open', 'under_review') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  -- An officer who cannot work the queue would make the case disappear from it.
  IF NOT EXISTS (SELECT 1 FROM public.admin_users a
                 WHERE a.user_id = p_officer_id
                   AND a.roles && ARRAY['super_admin',
                                        'dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  -- Nobody adjudicates a job they were on. This is about the officer being assigned, not the
  -- person doing the assigning — `resolve_dispute` checks the caller separately.
  IF EXISTS (SELECT 1 FROM public.jobs j WHERE j.request_id = v_dispute.request_id
               AND p_officer_id IN (j.provider_id, j.worker_id))
     OR EXISTS (SELECT 1 FROM public.requests r WHERE r.id = v_dispute.request_id
                  AND r.customer_id = p_officer_id) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501',
      DETAIL = 'an officer cannot take a dispute about a job they were on';
  END IF;

  UPDATE public.disputes d
  SET assigned_officer_id = p_officer_id, status = 'under_review'
  WHERE d.id = p_dispute_id;

  PERFORM private.audit_write('dispute.assign', 'public.disputes', p_dispute_id::text,
    jsonb_build_object('assigned_officer_id', v_dispute.assigned_officer_id),
    jsonb_build_object('assigned_officer_id', p_officer_id), NULL);
  PERFORM private.emit_event('dispute', p_dispute_id::text, 'dispute.assigned',
    jsonb_build_object('dispute_id', p_dispute_id, 'officer_id', p_officer_id, 'by', v_uid));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', 'under_review'));
  RETURN 'under_review'::public.dispute_status;
END $$;

-- C.1. Latest definition: 20261215130000_remove_direct_payment.sql.
CREATE OR REPLACE FUNCTION public.resolve_dispute(
  p_idempotency_key text, p_dispute_id uuid, p_resolution_key text,
  p_refund_minor bigint, p_note text)
RETURNS public.dispute_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid       uuid := private.require_user();
  v_claim     jsonb;
  v_dispute   public.disputes%ROWTYPE;
  v_job       public.jobs%ROWTYPE;
  v_payment   public.payments%ROWTYPE;
  v_refunded  bigint;
  v_kept      bigint;
  v_comm      bigint;
  v_fee       bigint;
  v_provider  bigint;
  v_scref     bigint;
  v_back      bigint;
  v_promo     bigint;
  v_customer  uuid;
  v_entries   jsonb;
  v_top       uuid;
BEGIN
  IF NOT private.has_admin_role(
       ARRAY['super_admin', 'dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.require_recent_mfa();
  IF p_resolution_key IS NULL OR p_resolution_key !~ '^[a-z0-9_]{3,60}$'
     OR nullif(btrim(coalesce(p_note, '')), '') IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'a resolution needs a key and a written reason';
  END IF;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'resolve_dispute',
    jsonb_build_object('dispute_id', p_dispute_id, 'resolution', p_resolution_key,
                       'refund_minor', p_refund_minor));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.dispute_status;
  END IF;

  SELECT * INTO v_dispute FROM public.disputes d WHERE d.id = p_dispute_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_DISPUTE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF NOT private.admin_may_read_request(v_dispute.request_id,
                                        ARRAY['dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF v_dispute.status NOT IN ('open', 'under_review') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  -- And nobody decides a job they were on, however senior they are.
  IF private.is_job_participant(v_dispute.request_id) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501',
      DETAIL = 'you were on this job';
  END IF;

  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = v_dispute.request_id FOR UPDATE;
  -- The goods money is settled first, on the receipt: the provider is reimbursed what it says
  -- was spent and the rest goes back, exactly as approval would. The officer decides the job's
  -- price; left alone, the float would stay held under a payment no longer `held`, and nothing
  -- could ever release it. No receipt means nothing bought; an unanswered top-up settles as the
  -- sweep would settle it. Only a top-up checkout still in flight makes the officer wait.
  IF v_job.item_float_approved_at IS NULL
     AND EXISTS (SELECT 1 FROM public.payments p
                 WHERE p.request_id = v_dispute.request_id AND p.kind = 'job'
                   AND p.status = 'held' AND p.float_minor > 0) THEN
    IF EXISTS (SELECT 1 FROM public.float_top_ups t
               JOIN public.payments p ON p.id = t.payment_id
               WHERE t.request_id = v_dispute.request_id AND t.status = 'approved'
                 AND p.status = 'pending') THEN
      RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
        DETAIL = 'a top-up payment is still in flight';
    END IF;
    FOR v_top IN SELECT t.id FROM public.float_top_ups t
                 WHERE t.request_id = v_dispute.request_id
                   AND t.status IN ('requested', 'approved') LOOP
      PERFORM private.settle_unpaid_top_up(v_top, 'expired');
    END LOOP;
    UPDATE public.jobs j SET item_float_spent_minor = 0
    WHERE j.request_id = v_dispute.request_id AND j.item_float_spent_minor IS NULL;
    PERFORM private.release_item_float(v_dispute.request_id, v_uid);
    SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = v_dispute.request_id;
  END IF;
  SELECT * INTO v_payment FROM public.payments p
  WHERE p.request_id = v_dispute.request_id AND p.kind = 'job' AND p.status = 'held' FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_PAYMENT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  IF p_refund_minor IS NULL OR p_refund_minor < 0
     OR p_refund_minor > v_payment.job_amount_minor THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'the refund cannot exceed what is held for the job';
  END IF;

  -- **Checked here, catchably.** The `refunds` invariant is a deferred constraint trigger, whose
  -- abort cannot be caught and would take this whole transaction — the audit row, the events,
  -- everything — with it (S-14). A partial refund decided by a person is the first thing in the
  -- system that can actually breach it.
  -- The decision is in the job's own terms. The service charge follows it (ADR-0040): the share
  -- of the job's payment that goes back takes the same share of the charge with it, so what the
  -- customer is actually paid back is `v_back`.
  v_scref := private.proportional_share(v_payment.service_charge_minor, p_refund_minor,
                                        v_payment.job_amount_minor);
  v_back := p_refund_minor + v_scref;
  SELECT coalesce(sum(r.amount_minor), 0)::bigint INTO v_refunded
  FROM public.refunds r WHERE r.payment_id = v_payment.id AND r.status <> 'failed';
  IF v_refunded + v_back > v_payment.amount_minor THEN
    RAISE EXCEPTION 'ERR_REFUND_EXCEEDS_PAYMENT' USING ERRCODE = 'P0001',
      DETAIL = format('%s already refunded against a payment of %s',
                      v_refunded, v_payment.amount_minor);
  END IF;

  -- A promo is funded for what is kept, in proportion. The provider's share used to be taken from
  -- the discounted amount while the whole discount was still posted as the platform's expense, so
  -- the entries did not balance and a dispute on a promo job could not be resolved at all.
  v_promo := CASE WHEN p_refund_minor = 0 THEN v_payment.discount_minor
                  ELSE private.proportional_share(v_payment.discount_minor,
                         v_payment.job_amount_minor - p_refund_minor,
                         v_payment.job_amount_minor) END;
  v_kept := v_payment.job_amount_minor - p_refund_minor + v_promo;
  v_comm := private.apply_bps(v_kept, coalesce(v_job.commission_rate_bps, 1250));
  v_fee  := coalesce(v_job.actual_gateway_fee_minor, 0);
  -- The provider still bears the collection fee on the original charge (ADR-0003), even when
  -- most of it goes back: the gateway kept it either way.
  v_provider := v_kept - v_comm - v_fee;

  v_entries := jsonb_build_array(
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'held_funds',
                       'amount_minor', v_payment.job_amount_minor
                                       + v_payment.service_charge_minor));
  IF v_back > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'refunds_payable',
                         'amount_minor', -v_back));
  END IF;
  IF v_payment.service_charge_minor - v_scref > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'service_charge_revenue',
                         'amount_minor', -(v_payment.service_charge_minor - v_scref)));
  END IF;
  IF v_comm <> 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'platform_revenue',
                         'amount_minor', -v_comm));
  END IF;
  IF v_fee <> 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_fees',
                         'amount_minor', -v_fee));
  END IF;
  IF v_provider <> 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'user', 'owner_id', v_job.provider_id,
                         'account_type', 'provider_earnings', 'amount_minor', -v_provider));
  END IF;
  IF v_promo > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'platform_promo_expense',
                         'amount_minor', v_promo));
  END IF;

  -- money-flows 6a's last two lines: the referral is **recalculated**, not reversed. The job
  -- still happened and the referrer still introduced somebody; what changed is how much the job
  -- was worth, so 2.5% of the reduced net is what is owed. Nothing was posted for it before now,
  -- because a dispute freezes settlement before `recognise_earnings` ever runs.
  v_entries := v_entries || private.accrue_referrals(v_dispute.request_id, v_kept - v_comm,
                                                     v_payment.currency);

  PERFORM ledger.post('refund', v_payment.currency, 'dispute:' || p_dispute_id::text,
    v_entries, v_dispute.request_id, v_uid);

  IF p_refund_minor > 0 THEN
    INSERT INTO public.refunds (payment_id, request_id, amount_minor, currency, reason_code,
                                requested_by, approved_by)
    VALUES (v_payment.id, v_dispute.request_id, v_back, v_payment.currency,
            p_resolution_key, v_dispute.opened_by, v_uid);
  END IF;

  UPDATE public.payments p
  SET status = CASE WHEN p_refund_minor > 0 AND p_refund_minor >= p.job_amount_minor
                    THEN 'refunded'
                    WHEN p_refund_minor > 0 THEN 'partially_refunded'
                    ELSE p.status END::public.payment_status
  WHERE p.id = v_payment.id;

  UPDATE public.disputes d
  SET status = 'resolved', resolution_key = p_resolution_key,
      resolution_note = btrim(p_note), refund_minor = p_refund_minor, resolved_at = now(),
      assigned_officer_id = coalesce(d.assigned_officer_id, v_uid)
  WHERE d.id = p_dispute_id;

  PERFORM private.job_transition(v_dispute.request_id, 'disputed',
    CASE WHEN v_kept > 0 THEN 'settlement_pending' ELSE 'refunded' END::public.job_status,
    v_uid, 'admin', p_resolution_key, p_idempotency_key,
    jsonb_build_object('dispute_id', p_dispute_id, 'refund_minor', p_refund_minor));

  -- Each side is told in its own terms: the customer what comes back to them, service charge
  -- included; the provider the decision on the job's price, which says nothing about the charge.
  SELECT r.customer_id INTO v_customer FROM public.requests r WHERE r.id = v_dispute.request_id;
  PERFORM private.notify(v_customer, 'job_status',
    'notification.dispute.resolved.title', 'notification.dispute.resolved.body',
    jsonb_build_object('dispute_id', p_dispute_id, 'resolution_key', p_resolution_key,
                       'refund_minor', v_back, 'currency', v_payment.currency),
    '/disputes/' || p_dispute_id::text);
  PERFORM private.notify(v_job.provider_id, 'job_status',
    'notification.dispute.resolved.title', 'notification.dispute.resolved.body',
    jsonb_build_object('dispute_id', p_dispute_id, 'resolution_key', p_resolution_key,
                       'refund_minor', p_refund_minor, 'currency', v_payment.currency),
    '/disputes/' || p_dispute_id::text);

  PERFORM private.audit_write('dispute.resolve', 'public.disputes', p_dispute_id::text,
    jsonb_build_object('status', v_dispute.status),
    jsonb_build_object('status', 'resolved', 'refund_minor', p_refund_minor,
                       'resolution_key', p_resolution_key), p_resolution_key);
  PERFORM private.emit_event('dispute', p_dispute_id::text, 'dispute.resolved',
    jsonb_build_object('dispute_id', p_dispute_id, 'request_id', v_dispute.request_id,
                       'refund_minor', p_refund_minor, 'service_charge_refund_minor', v_scref,
                       'resolution_key', p_resolution_key, 'by', v_uid));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', 'resolved'));
  RETURN 'resolved'::public.dispute_status;
END $$;

-- C.1. Latest definition: 20260922120600_admin_people.sql.
CREATE OR REPLACE FUNCTION public.admin_user_summary(p_user_id uuid)
RETURNS TABLE (
  user_id uuid, display_name text, country_code char(2),
  customer_verification public.verification_status,
  provider_verification public.verification_status,
  trust_level text, suspended_until timestamptz, suspension_reason_key text,
  requests integer, jobs_as_provider integer, disputes integer, open_flags integer,
  open_tickets integer, devices integer, organizations integer, created_at timestamptz)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  -- Read-only, so nothing here needs the caller's id; it still needs there to be a caller.
  PERFORM private.require_user();
  IF NOT private.has_admin_role(
       ARRAY['super_admin', 'support_agent', 'verification_officer',
             'finance_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF NOT private.admin_may_read_user(p_user_id, ARRAY['support_agent', 'verification_officer',
                                     'finance_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.audit_write('admin.read_user', 'public.profiles', p_user_id::text,
    NULL, NULL, NULL);

  -- Counts, not contents. Whether somebody has three open disputes is standing; what is in them
  -- is the dispute officer's, through the dispute.
  RETURN QUERY
  SELECT p.user_id, p.display_name, p.country_code,
         p.customer_verification, p.provider_verification, p.trust_level::text,
         pp.suspended_until, pp.suspension_reason_key,
         (SELECT count(*)::integer FROM public.requests r WHERE r.customer_id = p.user_id),
         (SELECT count(*)::integer FROM public.jobs j WHERE j.provider_id = p.user_id),
         (SELECT count(*)::integer FROM public.disputes d WHERE d.opened_by = p.user_id),
         (SELECT count(*)::integer FROM public.fraud_flags f
          WHERE f.subject_kind = 'user' AND f.subject_id = p.user_id::text AND f.status = 'open'),
         (SELECT count(*)::integer FROM public.support_tickets t
          WHERE t.user_id = p.user_id AND t.status <> 'closed'),
         (SELECT count(*)::integer FROM public.user_devices d WHERE d.user_id = p.user_id),
         (SELECT count(*)::integer FROM public.organization_members m
          WHERE m.user_id = p.user_id AND m.status = 'active'),
         p.created_at
  FROM public.profiles p
  LEFT JOIN public.provider_profiles pp ON pp.user_id = p.user_id
  WHERE p.user_id = p_user_id;
END $$;

-- C.1. Latest definition: 20260922120600_admin_people.sql.
CREATE OR REPLACE FUNCTION public.admin_user_search(p_query text, p_limit integer DEFAULT 20)
RETURNS TABLE (user_id uuid, display_name text, country_code char(2),
               customer_verification public.verification_status,
               provider_verification public.verification_status,
               created_at timestamptz)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_term text := btrim(coalesce(p_query, ''));
BEGIN
  -- Read-only, so nothing here needs the caller's id; it still needs there to be a caller.
  PERFORM private.require_user();
  IF NOT private.has_admin_role(
       ARRAY['super_admin', 'support_agent', 'verification_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF length(v_term) < 4 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'give at least four characters; a shorter search is a browse';
  END IF;

  PERFORM private.audit_write('admin.user_search', 'public.profiles', NULL, NULL,
    jsonb_build_object('term_length', length(v_term)), NULL);

  RETURN QUERY
  SELECT p.user_id, p.display_name, p.country_code,
         p.customer_verification, p.provider_verification, p.created_at
  FROM public.profiles p
  JOIN auth.users u ON u.id = p.user_id
  WHERE private.admin_may_read_country(p.country_code, ARRAY['support_agent',
          'verification_officer']::public.admin_role[])
    AND (p.user_id = private.try_uuid(v_term)
     -- The last digits only: a staff member who already has the number confirms an account with
     -- it; nobody discovers a number they did not have.
     OR (v_term ~ '^[0-9]{4,}$' AND u.phone LIKE '%' || v_term)
     OR (v_term !~ '^[0-9]+$' AND p.display_name ILIKE v_term || '%'))
  ORDER BY p.created_at DESC
  LIMIT least(greatest(coalesce(p_limit, 20), 1), 50);
END $$;

-- C.1. Latest definition: 20260922120600_admin_people.sql.
CREATE OR REPLACE FUNCTION public.admin_organization_summary(p_organization_id uuid)
RETURNS TABLE (
  organization_id uuid, legal_name text, country_code char(2),
  verification_status public.verification_status, suspended_until timestamptz,
  members integer, active_workers integer, vehicles integer,
  jobs_completed integer, disputes_open integer, created_at timestamptz)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  -- Read-only, so nothing here needs the caller's id; it still needs there to be a caller.
  PERFORM private.require_user();
  IF NOT private.has_admin_role(
       ARRAY['super_admin', 'verification_officer', 'support_agent',
             'finance_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  -- The registration number is not here and cannot be: it is ciphertext with a blind index
  -- (ADR-0007) and nothing in SQL reads either.
  IF NOT private.admin_may_read_country(
       (SELECT o.country_code FROM public.organizations o WHERE o.id = p_organization_id),
       ARRAY['verification_officer', 'support_agent', 'finance_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.audit_write('admin.read_organization', 'public.organizations',
    p_organization_id::text, NULL, NULL, NULL);

  RETURN QUERY
  SELECT o.id, o.legal_name, o.country_code, o.verification_status, o.suspended_until,
         (SELECT count(*)::integer FROM public.organization_members m
          WHERE m.organization_id = o.id),
         (SELECT count(*)::integer FROM public.organization_members m
          WHERE m.organization_id = o.id AND m.status = 'active'),
         (SELECT count(*)::integer FROM public.vehicles v WHERE v.organization_id = o.id),
         (SELECT count(*)::integer FROM public.jobs j
          JOIN public.organization_members m ON m.user_id = j.provider_id
          WHERE m.organization_id = o.id AND j.confirmed_at IS NOT NULL),
         (SELECT count(*)::integer FROM public.disputes d
          JOIN public.jobs j ON j.request_id = d.request_id
          JOIN public.organization_members m ON m.user_id = j.provider_id
          WHERE m.organization_id = o.id AND d.status IN ('open', 'under_review')),
         o.created_at
  FROM public.organizations o
  WHERE o.id = p_organization_id;
END $$;

-- C.1. Latest definition: 20260921120100_kyc.sql.
CREATE OR REPLACE FUNCTION public.verification_summary(p_user_id uuid)
RETURNS TABLE (
  kind       public.kyc_step_kind,
  status     public.kyc_step_status,
  expires_at timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NOT private.has_admin_role(
       ARRAY['verification_officer', 'support_agent', 'super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF NOT private.admin_may_read_user(p_user_id, ARRAY['verification_officer',
                                     'support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  SELECT s.kind, s.status, s.expires_at FROM kyc.kyc_steps s WHERE s.user_id = p_user_id;
END $$;

-- C.2. Latest definition: 20261214120000_admin_writes_country_scope.sql.
CREATE OR REPLACE FUNCTION public.decide_kyc_step(
  p_idempotency_key text,
  p_step_id uuid,
  p_decision public.kyc_decision,
  p_reason_key text DEFAULT NULL
)
RETURNS public.kyc_step_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_step   kyc.kyc_steps%ROWTYPE;
  v_status public.kyc_step_status;
BEGIN
  IF NOT private.has_admin_role(ARRAY['verification_officer', 'super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'decide_kyc_step',
    jsonb_build_object('step_id', p_step_id, 'decision', p_decision));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.kyc_step_status;
  END IF;

  SELECT * INTO v_step FROM kyc.kyc_steps s WHERE s.id = p_step_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_KYC_STEP_INVALID' USING ERRCODE = 'P0001';
  END IF;
  -- An officer cannot decide their own KYC. The matrix names this as a required deny test, and
  -- it is the one review that nobody else would notice.
  IF v_step.user_id = v_uid THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  -- C.2: nor the KYC of an account they onboarded, which admin-onboard created on a number of
  -- their choosing. Somebody else reviews it.
  IF EXISTS (SELECT 1 FROM public.admin_onboardings o
             WHERE o.user_id = v_step.user_id AND o.onboarded_by = v_uid) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501',
      DETAIL = 'you onboarded this account';
  END IF;
  IF NOT private.admin_may_read_user(v_step.user_id,
                                     ARRAY['verification_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF v_step.status <> 'in_review' THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  IF p_decision = 'rejected' AND (p_reason_key IS NULL OR btrim(p_reason_key) = '') THEN
    -- A rejection the person cannot act on is a rejection that will come back tomorrow.
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  v_status := CASE WHEN p_decision = 'approved' THEN 'verified'::public.kyc_step_status
                   ELSE 'rejected'::public.kyc_step_status END;

  UPDATE kyc.kyc_steps s
  SET status = v_status, reviewer_id = v_uid, reviewed_at = now(),
      rejection_reason_key = CASE WHEN p_decision = 'rejected' THEN p_reason_key END
  WHERE s.id = p_step_id;

  IF v_step.kind = 'police_clearance' THEN
    UPDATE kyc.police_clearances c
    SET decision = p_decision, reviewer_id = v_uid, decided_at = now()
    WHERE c.user_id = v_step.user_id AND c.decision IS NULL;
  END IF;

  -- A decision on someone's identity is exactly the kind of act the hash-chained log is for.
  PERFORM private.audit_write('kyc.decide_step', 'kyc.kyc_steps', p_step_id::text,
    jsonb_build_object('status', v_step.status),
    jsonb_build_object('status', v_status, 'reviewer_id', v_uid),
    p_reason_key);
  PERFORM private.refresh_verification(v_step.user_id);
  PERFORM private.notify(v_step.user_id, 'system',
    CASE WHEN p_decision = 'approved' THEN 'notifKycApprovedTitle' ELSE 'notifKycRejectedTitle' END,
    CASE WHEN p_decision = 'approved' THEN 'notifKycApprovedBody' ELSE 'notifKycRejectedBody' END,
    jsonb_build_object('kind', v_step.kind, 'reason_key', p_reason_key), '/verify');
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', v_status));
  RETURN v_status;
END $$;

-- M.1. Latest definition: 20261206160000_meet_perks.sql.
CREATE OR REPLACE FUNCTION public.meet_swipe(
  p_idempotency_key text, p_profile_id uuid, p_action text, p_like_kind text DEFAULT 'like',
  p_expected_cost integer DEFAULT 0)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_kind     text := CASE WHEN p_action = 'like' THEN p_like_kind END;
  v_claim    jsonb;
  v_me       uuid;
  v_target   uuid;
  v_day      date;
  v_set      public.meet_daily_sets%ROWTYPE;
  v_source   text;
  v_prev     public.meet_swipes%ROWTYPE;
  v_counter  public.meet_daily_counters%ROWTYPE;
  v_new_like boolean;
  v_upgrade  boolean;
  v_match    public.meet_matches%ROWTYPE;
  v_conv     uuid;
  v_result   jsonb;
BEGIN
  PERFORM private.meet_require_access(v_uid, 'meet.discovery', true);
  IF p_profile_id IS NULL OR p_action IS NULL OR p_action NOT IN ('like', 'pass')
     OR (p_action = 'like' AND (v_kind IS NULL OR v_kind NOT IN ('like', 'super_interest')))
     OR p_expected_cost IS DISTINCT FROM 0 THEN
    -- Nothing costs anything in M1 (M2 prices super interest beyond the free one).
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'meet_swipe',
    jsonb_build_object('profile_id', p_profile_id, 'action', p_action, 'like_kind', v_kind));
  IF v_claim IS NOT NULL THEN
    RETURN v_claim;
  END IF;
  IF p_action = 'like' AND private.meet_restricted_until(v_uid, 'likes') IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_MEET_RESTRICTED' USING ERRCODE = 'P0001';
  END IF;

  SELECT mp.id INTO v_me FROM public.meet_profiles mp WHERE mp.user_id = v_uid;
  SELECT mp.user_id INTO v_target FROM public.meet_profiles mp WHERE mp.id = p_profile_id;
  v_day := private.meet_local_today(v_uid);
  SELECT * INTO v_set FROM public.meet_daily_sets s WHERE s.user_id = v_uid AND s.set_date = v_day;
  v_source := CASE
    WHEN p_profile_id = ANY (v_set.candidates || v_set.spotlight) THEN 'set'
    WHEN p_profile_id = ANY (v_set.nearby) THEN 'nearby'
    WHEN EXISTS (SELECT 1 FROM public.meet_swipes s
                 WHERE s.from_profile_id = p_profile_id AND s.to_profile_id = v_me
                   AND s.action = 'like' AND s.like_kind = 'super_interest')
      OR EXISTS (SELECT 1 FROM public.meet_signals g
                 WHERE g.from_profile_id = p_profile_id AND g.to_profile_id = v_me
                   AND g.kind = 'wink' AND g.created_at > now() - interval '7 days')
      OR (private.meet_has_perk(v_uid, 'see_likes') AND EXISTS (
            SELECT 1 FROM public.meet_swipes s
            WHERE s.from_profile_id = p_profile_id AND s.to_profile_id = v_me AND s.action = 'like')) THEN 'likes'
  END;
  IF v_target IS NULL OR v_source IS NULL OR NOT private.meet_reachable(v_me, p_profile_id, true)
     -- M.1: a like needs the target able to reach the swiper too, so a held swiper matches nobody.
     OR (p_action = 'like' AND NOT private.meet_reachable(p_profile_id, v_me, false))
     OR NOT EXISTS (SELECT 1 FROM public.meet_profiles t
                    WHERE t.id = p_profile_id AND t.discoverable AND t.paused_at IS NULL) THEN
    RAISE EXCEPTION 'ERR_MEET_PROFILE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  -- One pair at a time: two people liking each other at the same moment take turns here, so the
  -- second sees the first's like and exactly one match is made (meet_swipe_e2e.sh). An unmatch
  -- takes the same lock, so one that landed while this waited is seen here.
  PERFORM pg_advisory_xact_lock(hashtextextended(
    least(v_me, p_profile_id)::text || greatest(v_me, p_profile_id)::text, 0));
  IF EXISTS (SELECT 1 FROM public.meet_swipes s
             WHERE ((s.from_profile_id = v_me AND s.to_profile_id = p_profile_id)
                    OR (s.from_profile_id = p_profile_id AND s.to_profile_id = v_me))
               AND s.pass_until = 'infinity') THEN
    RAISE EXCEPTION 'ERR_MEET_PROFILE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  -- Today's set row before the counters, the order `meet_nearby` takes them in.
  UPDATE public.meet_daily_sets s SET acted = s.acted || p_profile_id
  WHERE s.user_id = v_uid AND s.set_date = v_day AND NOT (p_profile_id = ANY (s.acted));

  SELECT * INTO v_prev FROM public.meet_swipes s
  WHERE s.from_profile_id = v_me AND s.to_profile_id = p_profile_id;
  v_new_like := p_action = 'like' AND v_prev.action IS DISTINCT FROM 'like';
  v_upgrade := p_action = 'like' AND v_prev.action = 'like' AND v_prev.like_kind = 'like'
               AND v_kind = 'super_interest';
  IF v_prev.like_kind = 'super_interest' AND p_action = 'like' THEN
    v_kind := 'super_interest';
  END IF;

  IF v_new_like OR v_upgrade THEN
    v_counter := private.meet_lock_counters(v_uid, v_day);
    IF v_kind = 'super_interest' THEN
      IF v_counter.super_interests >= private.meet_allowance(
           'meet.limits.super_interest_free_per_day', 'member', 1) THEN
        RAISE EXCEPTION 'ERR_MEET_DAILY_LIMIT' USING ERRCODE = 'P0001';
      END IF;
      UPDATE public.meet_daily_counters c SET super_interests = c.super_interests + 1
      WHERE c.user_id = v_uid AND c.day = v_day;
    ELSE
      IF v_counter.likes >= private.meet_allowance('meet.limits.likes_per_day', 'member', 50) THEN
        RAISE EXCEPTION 'ERR_MEET_DAILY_LIMIT' USING ERRCODE = 'P0001';
      END IF;
      UPDATE public.meet_daily_counters c SET likes = c.likes + 1
      WHERE c.user_id = v_uid AND c.day = v_day;
    END IF;
  END IF;

  INSERT INTO public.meet_swipes AS sw (from_profile_id, to_profile_id, action, like_kind,
                                        pass_until, source)
  VALUES (v_me, p_profile_id, p_action, v_kind,
          CASE WHEN p_action = 'pass' THEN now() + make_interval(days => greatest(1, coalesce(
                 private.remote_config_int('meet.discovery.pass_cooldown_days'), 30))) END,
          v_source)
  ON CONFLICT (from_profile_id, to_profile_id) DO UPDATE
  SET action = EXCLUDED.action, like_kind = EXCLUDED.like_kind, pass_until = EXCLUDED.pass_until,
      source = EXCLUDED.source,
      created_at = CASE WHEN sw.action = EXCLUDED.action AND sw.like_kind IS NOT DISTINCT FROM
                                 EXCLUDED.like_kind THEN sw.created_at ELSE now() END,
      seen_by_target_at = CASE WHEN sw.action = 'like' AND EXCLUDED.action = 'like'
                                AND sw.like_kind = EXCLUDED.like_kind
                               THEN sw.seen_by_target_at END;

  -- Answering somebody's like is seeing it.
  UPDATE public.meet_swipes s SET seen_by_target_at = now()
  WHERE s.from_profile_id = p_profile_id AND s.to_profile_id = v_me AND s.action = 'like'
    AND s.seen_by_target_at IS NULL;

  IF p_action = 'like' THEN
    SELECT * INTO v_match FROM public.meet_matches m
    WHERE m.profile_low = least(v_me, p_profile_id) AND m.profile_high = greatest(v_me, p_profile_id)
      AND m.status IN ('pending', 'active');
    IF v_match.id IS NULL AND EXISTS (
         SELECT 1 FROM public.meet_swipes s
         WHERE s.from_profile_id = p_profile_id AND s.to_profile_id = v_me AND s.action = 'like') THEN
      INSERT INTO public.meet_matches (profile_low, profile_high, origin, expires_at)
      VALUES (least(v_me, p_profile_id), greatest(v_me, p_profile_id), 'mutual_like',
              now() + make_interval(hours => least(168, greatest(1, coalesce(
                private.remote_config_int('meet.match.ttl_hours'), 24)))))
      RETURNING * INTO v_match;
      v_conv := private.meet_open_conversation(v_match.id);
      PERFORM private.meet_notify(u.user_id, 'meet_match', 'notification.meet.match.title',
                                  'notification.meet.match.body',
                                  jsonb_build_object('match_id', v_match.id),
                                  '/meet/matches/' || v_match.id,
                                  'match:' || v_match.id, NULL)
      FROM (VALUES (v_uid), (v_target)) u (user_id);
    ELSIF v_match.id IS NOT NULL THEN
      v_conv := private.meet_match_conversation(v_match.id);
    ELSIF v_new_like OR v_upgrade THEN
      PERFORM private.meet_notify(v_target, 'meet_like',
        CASE WHEN v_kind = 'super_interest' THEN 'notification.meet.super_interest.title'
             ELSE 'notification.meet.like.title' END,
        CASE WHEN v_kind = 'super_interest' THEN 'notification.meet.super_interest.body'
             ELSE 'notification.meet.like.body' END,
        '{}'::jsonb, '/meet/likes', 'like', interval '3 hours');
    END IF;
  END IF;

  v_result := jsonb_build_object(
    'matched', v_match.id IS NOT NULL,
    'match_id', v_match.id,
    'conversation_id', v_conv,
    'expires_at', v_match.expires_at,
    'wallet', NULL);
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key, v_result);
  RETURN v_result;
END $$;

-- M.2. The refusals meet-ups honour. Not meet_require_access: a meet-up does not need Meet's
-- eligibility or a profile, but somebody Meet has refused or held must not reach strangers in
-- person through its Events tab either.
CREATE FUNCTION private.meet_meetup_refusal_raise(p_user uuid)
RETURNS void
LANGUAGE plpgsql
STABLE
SET search_path = ''
AS $$
BEGIN
  IF private.meet_device_refused(p_user)
     OR EXISTS (SELECT 1 FROM public.meet_eligibility e
                WHERE e.user_id = p_user AND e.status IN ('refused_minor', 'revoked'))
     OR EXISTS (SELECT 1 FROM public.meet_profiles mp
                WHERE mp.user_id = p_user AND mp.hold_reason IS NOT NULL) THEN
    RAISE EXCEPTION 'ERR_MEET_UNAVAILABLE' USING ERRCODE = 'P0001';
  END IF;
  IF private.meet_suspended_until(p_user) IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_MEET_SUSPENDED' USING ERRCODE = 'P0001';
  END IF;
END $$;
REVOKE ALL ON FUNCTION private.meet_meetup_refusal_raise(uuid) FROM PUBLIC, anon, authenticated;

-- M.2 and M.3. Latest definitions: 20261024120100_suskii_meet.sql.
CREATE OR REPLACE FUNCTION public.create_meetup(
  p_idempotency_key text, p_title text, p_description text, p_topic public.meetup_topic,
  p_venue_name text, p_venue_lat double precision, p_venue_lng double precision,
  p_starts_at timestamptz, p_ends_at timestamptz, p_capacity integer)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_country char(2);
  v_claim   jsonb;
  v_max     integer;
  v_id      uuid;
BEGIN
  v_country := private.require_profile_country(v_uid);
  PERFORM private.meet_meetup_refusal_raise(v_uid);
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'create_meetup',
    jsonb_build_object('title', p_title, 'starts_at', p_starts_at));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'meetup_id')::uuid;
  END IF;

  IF p_title IS NULL OR p_venue_name IS NULL OR p_starts_at IS NULL OR p_ends_at IS NULL
     OR p_capacity IS NULL OR p_venue_lat IS NULL OR p_venue_lng IS NULL
     OR p_venue_lat NOT BETWEEN -90 AND 90 OR p_venue_lng NOT BETWEEN -180 AND 180
     OR length(btrim(p_title)) NOT BETWEEN 3 AND 80
     OR length(btrim(p_venue_name)) NOT BETWEEN 2 AND 120
     OR length(coalesce(p_description, '')) > 1000
     OR p_capacity NOT BETWEEN 2 AND 500 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  IF p_starts_at < now() + interval '30 minutes' OR p_starts_at > now() + interval '90 days'
     OR p_ends_at <= p_starts_at OR p_ends_at > p_starts_at + interval '24 hours' THEN
    RAISE EXCEPTION 'ERR_MEETUP_TIME_INVALID' USING ERRCODE = 'P0001';
  END IF;

  -- One host's creates run one at a time, so two at once cannot both pass the limit below.
  PERFORM pg_advisory_xact_lock(hashtextextended('create_meetup:' || v_uid::text, 0));
  v_max := greatest(coalesce(private.remote_config_int('meetup_max_active_hosted'), 3), 1);
  IF (SELECT count(*) FROM public.meetups m
      WHERE m.host_id = v_uid AND m.status = 'published' AND m.ends_at > now()) >= v_max THEN
    RAISE EXCEPTION 'ERR_MEETUP_LIMIT_REACHED' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO public.meetups (host_id, country_code, title, description, topic, venue_name,
                              venue_point, starts_at, ends_at, capacity)
  VALUES (v_uid, v_country, btrim(p_title), btrim(coalesce(p_description, '')),
          coalesce(p_topic, 'social'), btrim(p_venue_name),
          extensions.ST_SetSRID(extensions.ST_MakePoint(p_venue_lng, p_venue_lat), 4326)
            ::extensions.geography,
          p_starts_at, p_ends_at, p_capacity)
  RETURNING id INTO v_id;

  PERFORM private.emit_event('meetup', v_id::text, 'meetup.created',
    jsonb_build_object('country_code', v_country, 'starts_at', p_starts_at));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('meetup_id', v_id));
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION public.join_meetup(p_idempotency_key text, p_meetup_id uuid)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_country char(2);
  v_claim   jsonb;
  v_meetup  public.meetups%ROWTYPE;
  v_count   integer;
BEGIN
  v_country := private.require_profile_country(v_uid);
  PERFORM private.meet_meetup_refusal_raise(v_uid);
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'join_meetup',
    jsonb_build_object('meetup_id', p_meetup_id));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'attendee_count')::integer;
  END IF;

  -- The row lock serialises joins, so two people cannot both take the last place.
  SELECT * INTO v_meetup FROM public.meetups m WHERE m.id = p_meetup_id FOR UPDATE;
  IF NOT FOUND OR NOT private.meetup_visible_to(v_meetup, v_uid, v_country) THEN
    RAISE EXCEPTION 'ERR_MEETUP_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_meetup.host_id = v_uid THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  IF v_meetup.status <> 'published' OR v_meetup.starts_at <= now() THEN
    RAISE EXCEPTION 'ERR_MEETUP_CLOSED' USING ERRCODE = 'P0001';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.meetup_attendees a
                 WHERE a.meetup_id = p_meetup_id AND a.user_id = v_uid) THEN
    SELECT count(*)::integer INTO v_count FROM public.meetup_attendees a
    WHERE a.meetup_id = p_meetup_id;
    IF v_count >= v_meetup.capacity THEN
      RAISE EXCEPTION 'ERR_MEETUP_FULL' USING ERRCODE = 'P0001';
    END IF;
    INSERT INTO public.meetup_attendees (meetup_id, user_id) VALUES (p_meetup_id, v_uid);
  END IF;

  SELECT count(*)::integer INTO v_count FROM public.meetup_attendees a
  WHERE a.meetup_id = p_meetup_id;
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('attendee_count', v_count));
  RETURN v_count;
END $$;

-- P.1  A refund whose outcome is unknown is held for a person, never sent again. A timeout (ours
--      or the relay's, which keeps the request open after we give up) does not mean Flutterwave
--      refused: it may have paid. Re-sending a refund has no idempotency key, so a retry could
--      pay the customer twice. The worker now records this exception, which warns through
--      health, and stops; RB-02 says how finance checks the charge and either records the
--      refund or sends it again. The refund stays `pending`, so the books still owe the money.
ALTER TABLE public.payment_exceptions DROP CONSTRAINT payment_exceptions_kind_check;
ALTER TABLE public.payment_exceptions ADD CONSTRAINT payment_exceptions_kind_check
  CHECK (kind IN ('late_capture', 'amount_mismatch', 'currency_mismatch', 'unknown_reference',
                  'customer_overcharged', 'refund_outcome_unknown'));

CREATE FUNCTION public.gateway_refund_outcome_unknown(p_refund_id uuid, p_reason_key text)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_refund  public.refunds%ROWTYPE;
  v_payment public.payments%ROWTYPE;
BEGIN
  IF p_refund_id IS NULL OR p_reason_key IS NULL OR p_reason_key !~ '^[a-z0-9_]{3,60}$' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_refund FROM public.refunds r WHERE r.id = p_refund_id;
  IF NOT FOUND OR v_refund.status <> 'pending' THEN
    RETURN false;
  END IF;
  SELECT * INTO v_payment FROM public.payments p WHERE p.id = v_refund.payment_id;
  -- One exception per refund: the reference names the refund, not the charge, which may carry
  -- several refunds.
  PERFORM private.record_payment_exception(v_payment.id, coalesce(v_payment.gateway, 'unknown'),
    'refund:' || p_refund_id::text, 'refund_outcome_unknown', v_refund.amount_minor,
    v_refund.currency,
    jsonb_build_object('refund_id', p_refund_id, 'reason', p_reason_key,
                       'charge_id', v_payment.gateway_charge_id,
                       'charge_reference', v_payment.gateway_reference));
  RETURN true;
END $$;

REVOKE ALL ON FUNCTION public.gateway_refund_outcome_unknown(uuid, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.gateway_refund_outcome_unknown(uuid, text) TO service_role;

-- P.1, continued. The exception above is only as good as somebody hearing about it: the health
-- snapshot did not read payment_exceptions at all. Restated whole from 20261126120250; the only
-- addition is the `payment_exceptions` check before the status roll-up.
CREATE OR REPLACE FUNCTION private.health_snapshot()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  checks        jsonb := '{}'::jsonb;
  v_outbox_max  integer := private.remote_config_int('ops.outbox_max_age_seconds');
  v_backup_max_h integer := private.remote_config_int('ops.backup_max_age_hours');
  v_oldest_s    integer;
  v_pending     bigint;
  v_ahead       integer;
  v_audit       private.health_checks%ROWTYPE;
  v_cron_failed bigint;
  v_cron_covers boolean;
  v_status      text;
  v_exc_open    bigint;
  v_refund_held bigint;
BEGIN
  -- Outbox backlog. Skipped until a dispatcher exists and ops sets the threshold, otherwise
  -- every environment would report failure for undelivered events nobody consumes yet.
  SELECT count(*), extract(epoch FROM now() - min(created_at))::integer
  INTO v_pending, v_oldest_s
  FROM private.outbox WHERE dispatched_at IS NULL;
  checks := checks || jsonb_build_object('outbox', jsonb_build_object(
    'status', CASE
      WHEN v_outbox_max IS NULL THEN 'skipped'
      WHEN coalesce(v_oldest_s, 0) > v_outbox_max * 3 THEN 'fail'
      WHEN coalesce(v_oldest_s, 0) > v_outbox_max THEN 'warn'
      ELSE 'ok' END,
    'pending', v_pending,
    'oldest_age_seconds', coalesce(v_oldest_s, 0)));

  -- Audit log partitions must exist ahead of time, or audit writes fail at month end.
  SELECT count(*)::integer INTO v_ahead
  FROM pg_catalog.pg_inherits i
  JOIN pg_catalog.pg_class c ON c.oid = i.inhrelid
  WHERE i.inhparent = 'audit.log'::regclass
    AND c.relname >= format('log_y%sm%s', to_char(now() + interval '1 month', 'YYYY'),
                                          to_char(now() + interval '1 month', 'MM'));
  checks := checks || jsonb_build_object('audit_partitions', jsonb_build_object(
    'status', CASE WHEN v_ahead = 0 THEN 'fail' WHEN v_ahead = 1 THEN 'warn' ELSE 'ok' END,
    'months_ahead', v_ahead));

  SELECT * INTO v_audit FROM private.health_checks
  WHERE check_key = 'audit_chain' ORDER BY id DESC LIMIT 1;
  checks := checks || jsonb_build_object('audit_chain', jsonb_build_object(
    'status', CASE
      WHEN v_audit.id IS NULL THEN 'warn'
      WHEN v_audit.status = 'fail' THEN 'fail'
      WHEN v_audit.checked_at < now() - interval '36 hours' THEN 'warn'
      ELSE 'ok' END,
    'last_checked_at', v_audit.checked_at));

  -- Backups (RB-09): the last successful dump and the last successful restore verification must
  -- be recent. Skipped until ops sets the threshold for an environment that runs the worker.
  checks := checks || private.backup_check('backup_dump', v_backup_max_h)
                   || private.backup_check('backup_verify', v_backup_max_h)
                   || private.backup_check('storage_sync', v_backup_max_h);

  -- What the scheduled jobs recorded. Windows are the job's cadence with room for one missed run:
  -- daily jobs at 36 hours, the ten-minute ones at 30 minutes.
  checks := checks || private.recorded_check('ledger_reconcile', interval '36 hours')
                   || private.recorded_check('partitions', interval '36 hours')
                   || private.recorded_check('analytics_export', interval '36 hours')
                   || private.recorded_check('notifications', interval '30 minutes')
                   || private.recorded_check('outbox_stuck', interval '30 minutes');

  -- The newest 5,000 runs by `runid`, which pg_cron allocates in start order: about twelve hours at
  -- the ~410 runs an hour of 2026-11-30, so the last hour is covered with room to spare. A failure
  -- behind them is not counted; that is the price of a probe that costs the same on day 400 as on
  -- day 1. Should the run rate ever pass 5,000 an hour, the window stops reaching back an hour and
  -- the count would quietly under-report, so the check says so and warns instead of reporting `ok`.
  -- Dynamic because a database without pg_cron has no `cron` schema to parse.
  IF EXISTS (SELECT 1 FROM pg_catalog.pg_extension WHERE extname = 'pg_cron') THEN
    EXECUTE $q$SELECT count(*) FILTER (WHERE r.status = 'failed'
                                         AND r.start_time > now() - interval '1 hour'),
                      count(*) < 5000
                        OR coalesce(min(r.start_time) <= now() - interval '1 hour', false)
               FROM (SELECT d.status, d.start_time FROM cron.job_run_details d
                     ORDER BY d.runid DESC LIMIT 5000) r$q$
    INTO v_cron_failed, v_cron_covers;
    checks := checks || jsonb_build_object('scheduled_jobs', jsonb_build_object(
      'status', CASE WHEN v_cron_failed > 0 OR NOT v_cron_covers THEN 'warn' ELSE 'ok' END,
      'failed_last_hour', v_cron_failed,
      'window_covers_hour', v_cron_covers));
  END IF;

  -- Payment exceptions nobody has resolved (P.1, audit 2026-12-17). A refund whose outcome is
  -- unknown is money a customer may still be owed, so it fails the check and the uptime check
  -- pages; any other open exception warns. Small table, resolved_at filtered: cheap.
  SELECT count(*), count(*) FILTER (WHERE e.kind = 'refund_outcome_unknown')
  INTO v_exc_open, v_refund_held
  FROM public.payment_exceptions e WHERE e.resolved_at IS NULL;
  checks := checks || jsonb_build_object('payment_exceptions', jsonb_build_object(
    'status', CASE WHEN v_refund_held > 0 THEN 'fail' WHEN v_exc_open > 0 THEN 'warn' ELSE 'ok' END,
    'open', v_exc_open,
    'refunds_held', v_refund_held));

  SELECT CASE
    WHEN bool_or(value ->> 'status' = 'fail') THEN 'fail'
    WHEN bool_or(value ->> 'status' = 'warn') THEN 'warn'
    ELSE 'ok' END
  INTO v_status
  FROM jsonb_each(checks);

  RETURN jsonb_build_object('status', v_status, 'checked_at', now(), 'checks', checks);
END $$;

-- P.1, continued. The hold above needs the worker to survive to record it. A run killed by the
-- wall-clock limit between sending a refund and hearing back, or a claim whose lease lapsed
-- meanwhile, would leave the event to be claimed again and the refund sent a second time. So the
-- send is written down first, durably, and a second attempt that finds it holds instead of
-- sending. Private: nothing a client reads changes.
CREATE TABLE private.refund_attempts (
  refund_id  uuid PRIMARY KEY REFERENCES public.refunds (id) ON DELETE CASCADE,
  sent_at    timestamptz NOT NULL DEFAULT now()
);
REVOKE ALL ON private.refund_attempts FROM PUBLIC, anon, authenticated;

-- 'send': nothing was sent before, and the attempt is now recorded. 'hold': something was sent and
-- its answer never recorded, so a person decides. 'done': the refund is no longer pending.
CREATE FUNCTION public.gateway_refund_begin(p_refund_id uuid)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_status public.refund_status;
BEGIN
  IF p_refund_id IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = 'P0001';
  END IF;
  SELECT r.status INTO v_status FROM public.refunds r WHERE r.id = p_refund_id FOR UPDATE;
  IF NOT FOUND OR v_status <> 'pending' THEN
    RETURN 'done';
  END IF;
  INSERT INTO private.refund_attempts (refund_id) VALUES (p_refund_id)
  ON CONFLICT (refund_id) DO NOTHING;
  RETURN CASE WHEN FOUND THEN 'send' ELSE 'hold' END;
END $$;

-- The attempt never left our side (our relay refused it before Flutterwave saw it): forget it, so
-- the retry may send. Also the step RB-02 uses to re-issue a refund a person checked was not paid.
CREATE FUNCTION public.gateway_refund_unsent(p_refund_id uuid)
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  WITH d AS (DELETE FROM private.refund_attempts a WHERE a.refund_id = p_refund_id RETURNING 1)
  SELECT EXISTS (SELECT 1 FROM d);
$$;

REVOKE ALL ON FUNCTION public.gateway_refund_begin(uuid), public.gateway_refund_unsent(uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.gateway_refund_begin(uuid), public.gateway_refund_unsent(uuid)
  TO service_role;
