-- Security pass 2026-12-18 (owner's instruction): staff powers.
--
-- 1. private.has_admin_role also requires the session behind the token to still exist, and the
--    newest TOTP entry in the token to be under 12 hours old. Revoking a session now ends its
--    staff powers on the next call rather than when the access token expires, and an admin
--    session lapses 12 hours after the last code (OD-22's admin time-box, enforced here because
--    Supabase applies session limits per project and only on paid plans).
-- 2. Country admins and country-scoped support agents read SOS incidents, support tickets,
--    ticket messages and SOS partners only inside their countries (audit 2026-12-18 M2).
-- 3. approve_withdrawal checks the officer's country scope (A2).
-- 4. The ticket queue, replies and updates stay inside the agent's countries, and a ticket can
--    only be assigned to an enabled agent whose scope covers it (A3).
-- 5. resolve_payment_exception and the staff branch of submit_dispute_evidence check the
--    officer's country scope (A4).
-- 6. get_kyc_step_payload asks for a second factor in the last five minutes (A5).
--
-- Unscoped staff (country_scope NULL) and super admins keep the reach they had.

-- 1. A live session and a recent second factor ---------------------------------------------------
CREATE FUNCTION private.admin_session_is_live()
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_claims  jsonb   := coalesce(auth.jwt(), '{}'::jsonb);
  -- GoTrue writes `iss`, `session_id` and `amr` into every access token it issues, so for a
  -- real token every check below runs. Claims with no `iss` were not issued by GoTrue (the
  -- pgTAP suites build them by hand); whatever such claims do carry is still checked.
  v_strict  boolean := v_claims ? 'iss';
  v_session text    := v_claims ->> 'session_id';
  v_amr     jsonb   := v_claims -> 'amr';
  v_last    timestamptz;
BEGIN
  IF v_strict OR v_session IS NOT NULL THEN
    IF v_session IS NULL
       OR v_session !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
       OR NOT EXISTS (SELECT 1 FROM auth.sessions s
                      WHERE s.id = v_session::uuid
                        AND (s.not_after IS NULL OR s.not_after > now())) THEN
      RETURN false;
    END IF;
  END IF;

  IF jsonb_typeof(v_amr) = 'array' THEN
    SELECT max(to_timestamp((e ->> 'timestamp')::double precision)) INTO v_last
    FROM jsonb_array_elements(v_amr) e
    WHERE jsonb_typeof(e) = 'object' AND e ->> 'method' = 'totp'
      AND (e ->> 'timestamp') ~ '^[0-9]{1,12}(\.[0-9]+)?$';
  END IF;
  IF v_last IS NOT NULL THEN
    RETURN v_last >= now() - interval '12 hours';
  END IF;
  -- An aal2 token from GoTrue always names the TOTP that raised it.
  RETURN NOT v_strict;
END $$;

REVOKE ALL ON FUNCTION private.admin_session_is_live() FROM PUBLIC;

CREATE OR REPLACE FUNCTION private.has_admin_role(p_roles public.admin_role[])
RETURNS boolean
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT coalesce(auth.jwt() ->> 'aal', '') = 'aal2'
     AND EXISTS (
       SELECT 1 FROM public.admin_users a
       WHERE a.user_id = auth.uid()
         AND a.disabled_at IS NULL
         AND (a.roles && p_roles
              OR ('country_admin' = ANY (a.roles)
                  AND p_roles && ARRAY['verification_officer',
                                       'support_agent']::public.admin_role[])))
     AND private.admin_session_is_live();
$$;

-- 2. Reads inside the agent's countries (M2) -----------------------------------------------------
-- The role checks stay as once-per-query sub-selects; only the country test runs per row.
DROP POLICY sos_incidents_read ON public.sos_incidents;
CREATE POLICY sos_incidents_read ON public.sos_incidents FOR SELECT TO authenticated
  USING (raised_by = (SELECT auth.uid())
         OR (request_id IS NOT NULL AND (SELECT private.is_job_participant(sos_incidents.request_id)))
         OR (SELECT private.has_admin_role(ARRAY['super_admin']::public.admin_role[]))
         OR ((SELECT private.has_admin_role(ARRAY['support_agent']::public.admin_role[]))
             AND private.admin_scope_allows(
                   (SELECT p.country_code FROM public.profiles p
                    WHERE p.user_id = sos_incidents.raised_by))));

DROP POLICY support_tickets_read ON public.support_tickets;
CREATE POLICY support_tickets_read ON public.support_tickets FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid())
         OR (SELECT private.has_admin_role(ARRAY['super_admin']::public.admin_role[]))
         OR ((SELECT private.has_admin_role(ARRAY['support_agent']::public.admin_role[]))
             AND private.admin_scope_allows(
                   (SELECT p.country_code FROM public.profiles p
                    WHERE p.user_id = support_tickets.user_id))));

DROP POLICY ticket_messages_read ON public.ticket_messages;
CREATE POLICY ticket_messages_read ON public.ticket_messages FOR SELECT TO authenticated
  USING ((NOT internal
          AND EXISTS (SELECT 1 FROM public.support_tickets t
                      WHERE t.id = ticket_messages.ticket_id
                        AND t.user_id = (SELECT auth.uid())))
         OR (SELECT private.has_admin_role(ARRAY['super_admin']::public.admin_role[]))
         OR ((SELECT private.has_admin_role(ARRAY['support_agent']::public.admin_role[]))
             AND private.admin_scope_allows(
                   (SELECT p.country_code
                    FROM public.support_tickets t JOIN public.profiles p ON p.user_id = t.user_id
                    WHERE t.id = ticket_messages.ticket_id))));

DROP POLICY sos_partners_read_ops ON public.sos_partners;
CREATE POLICY sos_partners_read_ops ON public.sos_partners FOR SELECT TO authenticated
  USING ((SELECT private.has_admin_role(ARRAY['super_admin']::public.admin_role[]))
         OR ((SELECT private.has_admin_role(ARRAY['support_agent']::public.admin_role[]))
             AND private.admin_scope_allows(sos_partners.country_code)));

-- 3. approve_withdrawal: the officer's country scope (A2) --------------------------------------
CREATE OR REPLACE FUNCTION public.approve_withdrawal(
  p_idempotency_key text, p_withdrawal_id uuid, p_approve boolean,
  p_reason_key text DEFAULT NULL)
RETURNS public.withdrawal_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_claim    jsonb;
  v_w        public.withdrawals%ROWTYPE;
  v_pending  uuid;
  v_left     integer;
  v_status   public.withdrawal_status;
BEGIN
  IF NOT private.has_admin_role(
       ARRAY['super_admin', 'finance_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  PERFORM private.require_recent_mfa();

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'approve_withdrawal',
    jsonb_build_object('withdrawal_id', p_withdrawal_id, 'approve', p_approve));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.withdrawal_status;
  END IF;

  SELECT * INTO v_w FROM public.withdrawals w WHERE w.id = p_withdrawal_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_WITHDRAWAL_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  -- Inside the officer's countries only, as the withdrawals queue already reads.
  IF NOT private.admin_may_read_user(v_w.user_id, ARRAY['finance_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF v_w.status <> 'awaiting_approval' THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  -- Four eyes. The table's own CHECK refuses `approved_by = requested_by`; this refuses the same
  -- approver twice, which the CHECK cannot see.
  IF EXISTS (SELECT 1 FROM public.approvals a
             WHERE a.subject_kind = 'withdrawal' AND a.subject_id = p_withdrawal_id::text
               AND a.approved_by = v_uid) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501',
      DETAIL = 'you have already signed this one';
  END IF;

  SELECT a.id INTO v_pending FROM public.approvals a
  WHERE a.subject_kind = 'withdrawal' AND a.subject_id = p_withdrawal_id::text
    AND a.status = 'pending'
  ORDER BY a.level LIMIT 1;
  IF v_pending IS NULL THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  UPDATE public.approvals a
  SET status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
      approved_by = v_uid, decided_at = now()
  WHERE a.id = v_pending;

  IF NOT p_approve THEN
    v_status := 'rejected';
    UPDATE public.withdrawals w
    SET status = 'rejected', rejection_reason_key = p_reason_key, decided_at = now()
    WHERE w.id = p_withdrawal_id;
    UPDATE public.approvals a SET status = 'cancelled', decided_at = now()
    WHERE a.subject_kind = 'withdrawal' AND a.subject_id = p_withdrawal_id::text
      AND a.status = 'pending';
    PERFORM private.notify(v_w.user_id, 'system',
      'notification.withdrawal.rejected.title', 'notification.withdrawal.rejected.body',
      jsonb_build_object('withdrawal_id', p_withdrawal_id, 'reason_key', p_reason_key),
      '/earnings');
  ELSE
    SELECT count(*)::integer INTO v_left FROM public.approvals a
    WHERE a.subject_kind = 'withdrawal' AND a.subject_id = p_withdrawal_id::text
      AND a.status = 'pending';
    v_status := CASE WHEN v_left = 0 THEN 'approved' ELSE 'awaiting_approval' END
                  ::public.withdrawal_status;
    IF v_left = 0 THEN
      UPDATE public.withdrawals w SET status = 'approved', decided_at = now()
      WHERE w.id = p_withdrawal_id;
    END IF;
  END IF;

  PERFORM private.audit_write('withdrawal.approve', 'public.withdrawals',
    p_withdrawal_id::text, jsonb_build_object('status', v_w.status),
    jsonb_build_object('status', v_status, 'approved', p_approve), p_reason_key);
  PERFORM private.emit_event('withdrawal', p_withdrawal_id::text,
    CASE WHEN p_approve THEN 'withdrawal.approved' ELSE 'withdrawal.rejected' END,
    jsonb_build_object('withdrawal_id', p_withdrawal_id, 'by', v_uid, 'status', v_status));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', v_status));
  RETURN v_status;
END $$;

-- 4. Tickets: worked inside the agent's countries (A3) ----------------------------------------
CREATE OR REPLACE FUNCTION public.ticket_queue(p_limit integer DEFAULT 50)
RETURNS SETOF public.support_tickets
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_super boolean := private.has_admin_role(ARRAY['super_admin']::public.admin_role[]);
BEGIN
  IF NOT private.has_admin_role(
       ARRAY['super_admin', 'support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  SELECT * FROM public.support_tickets t
  WHERE t.status IN ('open', 'waiting_on_support')
    AND (v_super OR private.admin_scope_allows(
                      (SELECT p.country_code FROM public.profiles p WHERE p.user_id = t.user_id)))
  ORDER BY t.priority, t.created_at
  LIMIT least(greatest(coalesce(p_limit, 50), 1), 200);
END $$;

CREATE OR REPLACE FUNCTION public.reply_to_ticket(
  p_idempotency_key text, p_ticket_id uuid, p_body text, p_internal boolean DEFAULT false)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_ticket public.support_tickets%ROWTYPE;
  v_staff  boolean;
  v_id     bigint;
  v_body   text := nullif(btrim(coalesce(p_body, '')), '');
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'reply_to_ticket',
    jsonb_build_object('ticket_id', p_ticket_id, 'internal', p_internal));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'message_id')::bigint;
  END IF;

  IF v_body IS NULL THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_ticket FROM public.support_tickets t WHERE t.id = p_ticket_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_TICKET_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  -- Staff answer inside their countries only; a super admin everywhere (A3).
  v_staff := private.has_admin_role(
               ARRAY['super_admin', 'support_agent']::public.admin_role[])
             AND private.admin_may_read_user(v_ticket.user_id,
                   ARRAY['support_agent']::public.admin_role[]);
  IF NOT v_staff AND v_ticket.user_id <> v_uid THEN
    RAISE EXCEPTION 'ERR_TICKET_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_ticket.status = 'closed' THEN
    RAISE EXCEPTION 'ERR_TICKET_CLOSED' USING ERRCODE = 'P0001';
  END IF;
  -- Only staff write staff notes. A user setting the flag would hide their own message from the
  -- only people who can act on it.
  IF p_internal AND NOT v_staff THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;

  INSERT INTO public.ticket_messages (ticket_id, author_id, body, internal)
  VALUES (p_ticket_id, v_uid, v_body, p_internal AND v_staff)
  RETURNING id INTO v_id;

  -- A note to a colleague is not an answer to the customer, so it does not move the ticket.
  IF NOT p_internal THEN
    UPDATE public.support_tickets t
    -- Cast: a CASE resolves to text, which will not assign to an enum column.
    SET status = (CASE WHEN v_staff THEN 'waiting_on_user'
                       ELSE 'waiting_on_support' END)::public.support_ticket_status,
        resolved_at = NULL
    WHERE t.id = p_ticket_id;

    IF v_staff THEN
      PERFORM private.notify(v_ticket.user_id, 'system',
        'notification.support.reply.title', 'notification.support.reply.body',
        jsonb_build_object('ticket_id', p_ticket_id), '/support/' || p_ticket_id::text);
    END IF;
  END IF;

  PERFORM private.emit_event('support', p_ticket_id::text, 'ticket.replied',
    jsonb_build_object('ticket_id', p_ticket_id, 'message_id', v_id, 'by', v_uid,
                       'internal', p_internal AND v_staff));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('message_id', v_id));
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION public.update_ticket(
  p_idempotency_key text, p_ticket_id uuid,
  p_status public.support_ticket_status DEFAULT NULL,
  p_assignee_id uuid DEFAULT NULL,
  p_priority smallint DEFAULT NULL)
RETURNS public.support_ticket_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid    uuid := private.require_user();
  v_claim  jsonb;
  v_ticket public.support_tickets%ROWTYPE;
  v_status public.support_ticket_status;
BEGIN
  IF NOT private.has_admin_role(
       ARRAY['super_admin', 'support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'update_ticket',
    jsonb_build_object('ticket_id', p_ticket_id, 'status', p_status,
                       'assignee_id', p_assignee_id, 'priority', p_priority));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.support_ticket_status;
  END IF;

  SELECT * INTO v_ticket FROM public.support_tickets t WHERE t.id = p_ticket_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_TICKET_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF NOT private.admin_may_read_user(v_ticket.user_id, ARRAY['support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_TICKET_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  -- An assignee has to be somebody who can work the queue, or the ticket disappears: enabled,
  -- and with this ticket's country inside their scope.
  IF p_assignee_id IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM public.admin_users a
                     WHERE a.user_id = p_assignee_id
                       AND a.disabled_at IS NULL
                       AND a.roles && ARRAY['super_admin',
                                            'support_agent']::public.admin_role[]
                       AND ('super_admin' = ANY (a.roles)
                            OR a.country_scope IS NULL
                            OR (SELECT p.country_code FROM public.profiles p
                                WHERE p.user_id = v_ticket.user_id) = ANY (a.country_scope))) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  v_status := coalesce(p_status, v_ticket.status);
  UPDATE public.support_tickets t
  SET status = v_status,
      assignee_id = coalesce(p_assignee_id, t.assignee_id),
      priority = coalesce(p_priority, t.priority),
      resolved_at = CASE WHEN v_status IN ('resolved', 'closed') THEN now() ELSE NULL END
  WHERE t.id = p_ticket_id;

  PERFORM private.audit_write('support.update_ticket', 'public.support_tickets',
    p_ticket_id::text,
    jsonb_build_object('status', v_ticket.status, 'assignee_id', v_ticket.assignee_id),
    jsonb_build_object('status', v_status, 'assignee_id',
                       coalesce(p_assignee_id, v_ticket.assignee_id)), NULL);
  PERFORM private.emit_event('support', p_ticket_id::text, 'ticket.updated',
    jsonb_build_object('ticket_id', p_ticket_id, 'status', v_status, 'by', v_uid));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', v_status));
  RETURN v_status;
END $$;

-- 5. Payment exceptions and dispute evidence: the officer's country scope (A4) -----------------
CREATE OR REPLACE FUNCTION public.resolve_payment_exception(p_exception_id bigint, p_resolution text)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_request uuid;
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'finance_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF p_resolution IS NULL OR length(btrim(p_resolution)) < 3 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  -- The officer's country scope: the exception's payment decides the country. One with no
  -- payment has no country, so only an unscoped officer may close it.
  SELECT p.request_id INTO v_request
  FROM public.payment_exceptions e LEFT JOIN public.payments p ON p.id = e.payment_id
  WHERE e.id = p_exception_id;
  IF NOT private.admin_may_read_request(v_request, ARRAY['finance_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PAYMENT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  UPDATE public.payment_exceptions e
  SET resolved_at = now(), resolved_by = v_uid, resolution = btrim(p_resolution)
  WHERE e.id = p_exception_id AND e.resolved_at IS NULL;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_PAYMENT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  PERFORM private.audit_write('payment_exception.resolved', 'payment_exceptions',
    p_exception_id::text, NULL, jsonb_build_object('resolution', btrim(p_resolution)), NULL);
  RETURN true;
END $$;

CREATE OR REPLACE FUNCTION public.submit_dispute_evidence(
  p_idempotency_key text, p_dispute_id uuid, p_kind public.evidence_kind,
  p_storage_path text DEFAULT NULL, p_reference jsonb DEFAULT '{}'::jsonb,
  p_note text DEFAULT NULL)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_dispute public.disputes%ROWTYPE;
  v_id      uuid;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'submit_dispute_evidence',
    jsonb_build_object('dispute_id', p_dispute_id, 'kind', p_kind));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'evidence_id')::uuid;
  END IF;

  SELECT * INTO v_dispute FROM public.disputes d WHERE d.id = p_dispute_id;
  IF NOT FOUND OR NOT (private.is_job_participant(v_dispute.request_id)
                       OR (private.has_admin_role(
                             ARRAY['super_admin', 'dispute_officer']::public.admin_role[])
                           AND private.dispute_scope(v_dispute.request_id))) THEN
    RAISE EXCEPTION 'ERR_DISPUTE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_dispute.status NOT IN ('open', 'under_review') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  IF p_storage_path IS NULL AND nullif(btrim(coalesce(p_note, '')), '') IS NULL
     AND coalesce(p_reference, '{}'::jsonb) = '{}'::jsonb THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'evidence has to be something';
  END IF;
  IF p_storage_path IS NOT NULL
     AND p_storage_path NOT LIKE (v_dispute.request_id::text || '/%') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'evidence lives under this job''s own folder';
  END IF;

  INSERT INTO public.dispute_evidence (dispute_id, kind, storage_path, reference, note,
                                       submitted_by)
  VALUES (p_dispute_id, p_kind, p_storage_path, coalesce(p_reference, '{}'::jsonb),
          nullif(btrim(coalesce(p_note, '')), ''), v_uid)
  RETURNING id INTO v_id;

  PERFORM private.emit_event('dispute', p_dispute_id::text, 'dispute.evidence_submitted',
    jsonb_build_object('dispute_id', p_dispute_id, 'evidence_id', v_id, 'kind', p_kind,
                       'by', v_uid));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('evidence_id', v_id));
  RETURN v_id;
END $$;

-- 6. KYC payload: a recent second factor (A5) -------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_kyc_step_payload(p_step_id uuid, p_reason_code text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_step    kyc.kyc_steps%ROWTYPE;
  v_country char(2);
  v_blob    bytea;
BEGIN
  IF NOT private.has_admin_role(ARRAY['verification_officer', 'super_admin']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  -- Decrypted identity data: a second factor in the last five minutes, as document access asks.
  PERFORM private.require_recent_mfa();
  IF p_reason_code IS NULL OR btrim(p_reason_code) = '' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_step FROM kyc.kyc_steps s WHERE s.id = p_step_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_KYC_STEP_INVALID' USING ERRCODE = 'P0001';
  END IF;
  IF v_step.user_id = v_uid THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  -- The officer's country scope, as on the queue (RLS matrix §4).
  SELECT p.country_code INTO v_country FROM public.profiles p WHERE p.user_id = v_step.user_id;
  IF NOT (SELECT a.country_scope IS NULL OR v_country = ANY (a.country_scope)
          FROM public.admin_users a WHERE a.user_id = v_uid) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;

  SELECT pl.payload_ciphertext INTO v_blob FROM kyc.kyc_step_payloads pl
  WHERE pl.user_id = v_step.user_id AND pl.kind = v_step.kind;
  IF v_blob IS NULL THEN
    RETURN NULL;
  END IF;

  INSERT INTO audit.kyc_access (officer_id, subject_id, upload_ref, reason_code)
  VALUES (v_uid, v_step.user_id, 'payload:' || v_step.kind, p_reason_code);
  PERFORM private.audit_write('kyc.payload_access', 'kyc.kyc_step_payloads',
    v_step.user_id || ':' || v_step.kind, NULL,
    jsonb_build_object('subject_id', v_step.user_id), p_reason_code);
  RETURN private.open('kyc_payload', v_blob,
                      'kyc_payload:' || v_step.user_id || ':' || v_step.kind)::jsonb;
END $$;
