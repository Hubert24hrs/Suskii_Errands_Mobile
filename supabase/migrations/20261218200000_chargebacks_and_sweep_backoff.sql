-- Chargebacks and the two hourly money sweeps (owner's decision 4, 2026-12-18; ADR-0055).
--
--   * **A chargeback while the money is still held ends the job.** The customer's bank has taken
--     the money back, and the owner decided the provider is not paid for the job unless Suskii wins
--     the chargeback. `record_chargeback` already released the hold, but it left the job where it
--     was: a job in `en_route` or `in_progress` carried on as if it were funded, and a `confirmed`
--     one was offered to `recognise_due_earnings` every hour, failed with ERR_PAYMENT_NOT_FOUND
--     every hour, and never left. It now moves to `refunded` (job transition 34), any open dispute
--     on it is closed as `charged_back`, and the provider is told the job has stopped. A job that
--     carries goods money is the exception: its chargeback is still refused for a person (below),
--     so the job is not stopped, but nothing is paid out on it until somebody decides.
--   * **Every chargeback the books take is a task for finance.** Suskii contests it with the job
--     record (owner, 2026-12-18), so each one gets a `chargeback_contest` row in
--     `payment_exceptions`, held or settled, job payment or tip. Paying the provider when a
--     chargeback is won is not built: it needs its own posting in money-flows and a way out of
--     `refunded`, and finance resolves the task with a note until then.
--   * **A chargeback the books cannot take is recorded for a person, not refused to the webhook.**
--     `record_chargeback` still refuses one after a refund, a dispute decision, a cancellation, or
--     on goods money, because which of two repayments to unwind is not arithmetic. The webhook's
--     door, `gateway_record_chargeback`, now catches that refusal and records a
--     `chargeback_needs_review` exception, so the gateway is answered and a person is told, where
--     before the webhook failed and the gateway retried until somebody noticed. While that row is
--     open on any of a job's payments but a tip, neither hourly sweep pays out on the job: no goods
--     money is released and no earnings are recognised, because the bank has taken the money back.
--   * **A job the hourly sweeps cannot settle waits for a person instead of failing every hour.**
--     A failure that will repeat is now recorded once (`earnings_recognise_failed`,
--     `float_release_failed`) and the job is skipped until finance resolves it; resolving it
--     tries again, and a second failure opens the same row again. The earnings sweep also skips a
--     job whose goods money is held that way, because its earnings wait for that money. Goods
--     money not yet released, a top-up the customer has not answered, and a lock or deadlock are
--     retried as before, because each passes on its own.
--   * **Jobs already stuck after a chargeback are moved now.** `private.repair_charged_back_jobs`
--     runs once below, quietly: it notifies nobody about an old job.

-- -----------------------------------------------------------------------------------------------
-- The new exception kinds, and an index for the sweeps' "is this one waiting for a person" test.
-- -----------------------------------------------------------------------------------------------
ALTER TABLE public.payment_exceptions DROP CONSTRAINT payment_exceptions_kind_check;
ALTER TABLE public.payment_exceptions ADD CONSTRAINT payment_exceptions_kind_check
  CHECK (kind IN ('late_capture', 'amount_mismatch', 'currency_mismatch', 'unknown_reference',
                  'customer_overcharged', 'refund_outcome_unknown',
                  'chargeback_contest', 'chargeback_needs_review',
                  'earnings_recognise_failed', 'float_release_failed'));

CREATE INDEX payment_exceptions_open ON public.payment_exceptions (reference, kind)
  WHERE resolved_at IS NULL;

-- Like `record_payment_exception`, but a resolved row opens again when the same thing happens
-- again. For the kinds that can recur: a sweep that fails after finance resolved it, and a
-- refused chargeback that arrives a second time.
CREATE FUNCTION private.open_payment_exception(
  p_payment_id uuid, p_gateway text, p_reference text, p_kind text, p_amount_minor bigint,
  p_currency char(3), p_detail jsonb)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  INSERT INTO public.payment_exceptions AS e (payment_id, gateway, reference, kind, amount_minor,
                                              currency, detail)
  VALUES (p_payment_id, p_gateway, p_reference, p_kind, p_amount_minor, p_currency,
          coalesce(p_detail, '{}'::jsonb))
  ON CONFLICT (gateway, reference, kind) DO UPDATE
  SET resolved_at = NULL, resolved_by = NULL, resolution = NULL,
      detail = EXCLUDED.detail || jsonb_build_object('reopened_at', now(),
                                                     'previous_resolution', e.resolution)
  WHERE e.resolved_at IS NOT NULL;
  PERFORM private.record_health_check('payment_exception', 'warn',
    jsonb_build_object('kind', p_kind, 'gateway', p_gateway));
END $$;

-- -----------------------------------------------------------------------------------------------
-- The job after a chargeback while the money was held (transition 34).
-- -----------------------------------------------------------------------------------------------
CREATE FUNCTION private.end_job_after_chargeback(p_request_id uuid, p_notify boolean)
RETURNS boolean
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_status  public.job_status;
  v_job     public.jobs%ROWTYPE;
  v_dispute uuid;
  v_params  jsonb;
BEGIN
  SELECT r.status INTO v_status FROM public.requests r WHERE r.id = p_request_id FOR UPDATE;
  IF NOT FOUND OR v_status NOT IN ('paid_held', 'assigned', 'en_route', 'arrived', 'in_progress',
                                   'completed_by_provider', 'confirmed', 'disputed') THEN
    RETURN false;
  END IF;

  -- The bank has decided the money question; a dispute about the same money has nothing left to
  -- decide. No refund and no finding: neither applies to money that is no longer here.
  UPDATE public.disputes d
  SET status = 'resolved', resolution_key = 'charged_back', resolved_at = now()
  WHERE d.request_id = p_request_id AND d.status IN ('open', 'under_review')
  RETURNING d.id INTO v_dispute;
  IF v_dispute IS NOT NULL THEN
    PERFORM private.audit_write('dispute.closed_by_chargeback', 'disputes', v_dispute::text, NULL,
      jsonb_build_object('request_id', p_request_id, 'resolution_key', 'charged_back'), NULL);
  END IF;

  PERFORM private.job_transition(p_request_id, v_status, 'refunded', NULL, 'system',
    'charged_back');

  IF p_notify THEN
    -- The cancellation notice, because for the provider that is what this is. No amount: the
    -- push carries only the title key (data-flow rule 1), and the provider is owed nothing here.
    SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = p_request_id;
    v_params := jsonb_build_object('request_id', p_request_id, 'by_provider', false,
                                   'reason', 'payment_reversed');
    PERFORM private.notify(v_job.provider_id, 'job_status', 'notification.job.cancelled.title',
      'notification.job.cancelled.body', v_params, '/provider/jobs/' || p_request_id::text);
    IF v_job.worker_id IS NOT NULL AND v_job.worker_id IS DISTINCT FROM v_job.provider_id THEN
      PERFORM private.notify(v_job.worker_id, 'job_status', 'notification.job.cancelled.title',
        'notification.job.cancelled.body', v_params, '/provider/jobs/' || p_request_id::text);
    END IF;
  END IF;
  RETURN true;
END $$;

-- Finance's task: contest the chargeback with the job record. One per payment.
CREATE FUNCTION private.record_chargeback_contest(
  p_payment_id uuid, p_fee_minor bigint, p_reason_key text)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_payment public.payments%ROWTYPE;
BEGIN
  SELECT * INTO v_payment FROM public.payments p WHERE p.id = p_payment_id;
  PERFORM private.record_payment_exception(p_payment_id, coalesce(v_payment.gateway, 'internal'),
    coalesce(v_payment.gateway_reference, p_payment_id::text), 'chargeback_contest',
    v_payment.amount_minor, v_payment.currency,
    jsonb_build_object('request_id', v_payment.request_id, 'payment_kind', v_payment.kind,
                       'fee_minor', p_fee_minor, 'reason_key', p_reason_key,
                       'settled', EXISTS (SELECT 1 FROM ledger.transactions t
                                          WHERE t.request_id = v_payment.request_id
                                            AND t.kind = 'earnings_recognised')));
END $$;

-- -----------------------------------------------------------------------------------------------
-- record_chargeback, restated whole from 20261208120500. New: a chargeback already booked returns
-- its posting and does nothing twice; every booked chargeback records the contest task; and one
-- while the money is held ends the job. The postings are unchanged.
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.record_chargeback(
  p_payment_id uuid, p_chargeback_fee_minor bigint, p_reason_key text DEFAULT NULL)
RETURNS bigint
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_payment    public.payments%ROWTYPE;
  v_job        public.jobs%ROWTYPE;
  v_fee        bigint := greatest(coalesce(p_chargeback_fee_minor, 0), 0);
  v_net        bigint;
  v_provider   uuid;
  v_entries    jsonb;
  v_recognised boolean;
  v_tx         bigint;
BEGIN
  SELECT * INTO v_payment FROM public.payments p WHERE p.id = p_payment_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_PAYMENT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  -- The same chargeback arriving a second time, by whatever route: the posting it already made,
  -- and no second notice, flag or task.
  SELECT t.id INTO v_tx FROM ledger.transactions t
  WHERE t.kind = 'chargeback' AND t.idempotency_key = 'chargeback:' || p_payment_id::text;
  IF FOUND THEN
    RETURN v_tx;
  END IF;
  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = v_payment.request_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  IF v_payment.float_minor > 0 THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
      DETAIL = 'a chargeback on a job with an item float needs a person';
  END IF;
  -- Refunded already, and now charged back as well: the customer has been paid twice, and which
  -- of the two to unwind is not arithmetic. Refused rather than guessed at, exactly as the item
  -- float is.
  IF EXISTS (SELECT 1 FROM public.refunds r
             WHERE r.payment_id = p_payment_id AND r.status <> 'failed') THEN
    RAISE EXCEPTION 'ERR_CHARGEBACK_NEEDS_REVIEW' USING ERRCODE = 'P0001',
      DETAIL = 'this payment has already been refunded';
  END IF;

  -- A tip is posting 2 reversed, whatever the job's own money has done: its capture went straight
  -- to the provider's earnings and never touched the hold. What the provider was credited is read
  -- back from that posting, because who bore the gateway's fee was configuration at the time. A
  -- tip carries no referral, so none is reversed.
  IF v_payment.kind = 'tip' THEN
    SELECT -e.amount_minor, a.owner_id INTO v_net, v_provider
    FROM ledger.transactions t
    JOIN ledger.entries e ON e.transaction_id = t.id
    JOIN ledger.accounts a ON a.id = e.account_id
    WHERE t.kind = 'tip_captured' AND t.idempotency_key = 'tip:' || p_payment_id::text
      AND a.account_type = 'provider_earnings';
    IF v_net IS NULL THEN
      RAISE EXCEPTION 'ERR_CHARGEBACK_NEEDS_REVIEW' USING ERRCODE = 'P0001',
        DETAIL = 'this tip was never captured';
    END IF;

    v_entries := jsonb_build_array(
      jsonb_build_object('owner_kind', 'user', 'owner_id', v_provider,
                         'account_type', 'provider_earnings', 'amount_minor', v_net),
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_available',
                         'amount_minor', -(v_payment.amount_minor + v_fee)));
    IF v_payment.amount_minor > v_net THEN
      -- The provider bore the collection fee. With the tip gone there is nothing left to recover
      -- it from, so it is the platform's, as in posting 7.
      v_entries := v_entries || jsonb_build_array(
        jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_fees',
                           'amount_minor', v_payment.amount_minor - v_net));
    END IF;
    IF v_fee > 0 THEN
      v_entries := v_entries || jsonb_build_array(
        jsonb_build_object('owner_kind', 'platform', 'account_type', 'chargeback_losses',
                           'amount_minor', v_fee));
    END IF;

    UPDATE public.payments p SET status = 'refunded' WHERE p.id = p_payment_id;
    PERFORM private.raise_fraud_flag('user', v_payment.payer_id::text, 'payment_chargeback',
      80::smallint, jsonb_build_object('payment_id', p_payment_id, 'reason_key', p_reason_key));
    PERFORM private.emit_event('payment', p_payment_id::text, 'payment.charged_back',
      jsonb_build_object('payment_id', p_payment_id, 'request_id', v_payment.request_id,
                         'fee_minor', v_fee, 'reason_key', p_reason_key, 'kind', 'tip'));
    v_tx := ledger.post('chargeback', v_payment.currency, 'chargeback:' || p_payment_id::text,
      v_entries, v_payment.request_id, NULL);
    PERFORM private.record_chargeback_contest(p_payment_id, v_fee, p_reason_key);
    RETURN v_tx;
  END IF;
  -- Everything below reverses a job payment.
  IF v_payment.kind <> 'job' THEN
    RAISE EXCEPTION 'ERR_CHARGEBACK_NEEDS_REVIEW' USING ERRCODE = 'P0001',
      DETAIL = format('a chargeback on a %s payment needs a person', v_payment.kind);
  END IF;

  -- A dispute decision (`refund`) or a cancellation (`cancellation`) has released the hold already,
  -- even one that refunded nothing or whose refund then failed, which the check above cannot see.
  -- Neither branch below undoes what that posting booked, and releasing the hold again would take
  -- it out of `held_funds` twice.
  IF EXISTS (SELECT 1 FROM ledger.transactions t
             WHERE t.request_id = v_payment.request_id
               AND t.kind IN ('refund', 'cancellation')) THEN
    RAISE EXCEPTION 'ERR_CHARGEBACK_NEEDS_REVIEW' USING ERRCODE = 'P0001',
      DETAIL = 'the hold was already released by a dispute decision or a cancellation';
  END IF;

  -- **Which posting this is depends on whether there is anything to reverse.** money-flows 7 is
  -- written for a chargeback *after payout*; a customer can equally dispute with their bank on
  -- the first day, while the money is still held. Reversing commission, provider earnings and
  -- the referral then invents three debts out of postings that were never made - in particular
  -- it leaves the provider owing the platform 84.60 for money they never saw, and leaves
  -- `held_funds` saying the platform still owes a customer who has already been paid by their
  -- bank. The ledger is asked the question, because it is the only thing that knows the answer.
  v_recognised := EXISTS (SELECT 1 FROM ledger.transactions t
                          WHERE t.request_id = v_payment.request_id
                            AND t.kind = 'earnings_recognised');

  IF NOT v_recognised THEN
    -- The hold is released because the money is gone; the gateway takes the charge and its own
    -- fee; and the collection fee recorded at 1a simply stays a platform expense, because there
    -- was no settlement to recover it from and there never will be.
    v_entries := jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'held_funds',
                         'amount_minor', v_payment.job_amount_minor
                                         + v_payment.service_charge_minor),
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_available',
                         'amount_minor', -(v_payment.job_amount_minor
                                         + v_payment.service_charge_minor + v_fee)));
    IF v_fee > 0 THEN
      v_entries := v_entries || jsonb_build_array(
        jsonb_build_object('owner_kind', 'platform', 'account_type', 'chargeback_losses',
                           'amount_minor', v_fee));
    END IF;
    -- Anticipated commissions are closed out even though none was posted, or they would mature
    -- against a job the platform was never paid for.
    v_entries := v_entries || private.reverse_referrals(v_payment.request_id,
                                                        coalesce(p_reason_key, 'chargeback'));

    UPDATE public.payments p SET status = 'refunded' WHERE p.id = p_payment_id;
    PERFORM private.raise_fraud_flag('user', v_payment.payer_id::text, 'payment_chargeback',
      80::smallint, jsonb_build_object('payment_id', p_payment_id, 'reason_key', p_reason_key));
    PERFORM private.emit_event('payment', p_payment_id::text, 'payment.charged_back',
      jsonb_build_object('payment_id', p_payment_id, 'request_id', v_payment.request_id,
                         'fee_minor', v_fee, 'reason_key', p_reason_key, 'settled', false));
    v_tx := ledger.post('chargeback', v_payment.currency, 'chargeback:' || p_payment_id::text,
      v_entries, v_payment.request_id, NULL);
    -- The provider is not paid for this job unless the chargeback is won (owner, 2026-12-18), so
    -- the job stops here rather than carrying on unfunded.
    PERFORM private.end_job_after_chargeback(v_payment.request_id, true);
    PERFORM private.record_chargeback_contest(p_payment_id, v_fee, p_reason_key);
    RETURN v_tx;
  END IF;

  v_net := v_job.net_minor - coalesce(v_job.actual_gateway_fee_minor, 0);

  v_entries := jsonb_build_array(
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'platform_revenue',
                       'amount_minor', v_job.commission_minor),
    jsonb_build_object('owner_kind', 'user', 'owner_id', v_job.provider_id,
                       'account_type', 'provider_earnings', 'amount_minor', v_net),
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_available',
                       'amount_minor', -(v_payment.job_amount_minor
                                         + v_payment.service_charge_minor + v_fee)));
  IF coalesce(v_job.actual_gateway_fee_minor, 0) > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_fees',
                         'amount_minor', v_job.actual_gateway_fee_minor));
  END IF;
  IF v_payment.service_charge_minor > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'service_charge_revenue',
                         'amount_minor', v_payment.service_charge_minor));
  END IF;
  IF v_payment.discount_minor > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'platform_promo_expense',
                         'amount_minor', -v_payment.discount_minor));
  END IF;
  IF v_fee > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'chargeback_losses',
                         'amount_minor', v_fee));
  END IF;
  v_entries := v_entries || private.reverse_referrals(v_payment.request_id,
                                                      coalesce(p_reason_key, 'chargeback'));

  UPDATE public.payments p SET status = 'refunded' WHERE p.id = p_payment_id;
  PERFORM private.raise_fraud_flag('user', v_payment.payer_id::text, 'payment_chargeback',
    80::smallint, jsonb_build_object('payment_id', p_payment_id, 'reason_key', p_reason_key));
  PERFORM private.emit_event('payment', p_payment_id::text, 'payment.charged_back',
    jsonb_build_object('payment_id', p_payment_id, 'request_id', v_payment.request_id,
                       'fee_minor', v_fee, 'reason_key', p_reason_key));

  v_tx := ledger.post('chargeback', v_payment.currency, 'chargeback:' || p_payment_id::text,
    v_entries, v_payment.request_id, NULL);
  PERFORM private.record_chargeback_contest(p_payment_id, v_fee, p_reason_key);
  RETURN v_tx;
END $$;

-- -----------------------------------------------------------------------------------------------
-- The webhook's door, restated from 20260921121700 (it was one line of SQL). A chargeback that
-- `record_chargeback` refuses for a person is recorded for one, everything it began undone by the
-- block's rollback, and the webhook is answered. Any other error still fails the webhook.
-- -----------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.gateway_record_chargeback(
  p_payment_id uuid, p_chargeback_fee_minor bigint, p_reason_key text DEFAULT NULL)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_payment public.payments%ROWTYPE;
  v_message text;
  v_detail  text;
BEGIN
  BEGIN
    RETURN private.record_chargeback(p_payment_id, p_chargeback_fee_minor, p_reason_key);
  EXCEPTION WHEN raise_exception THEN
    GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT, v_detail = PG_EXCEPTION_DETAIL;
    IF v_message NOT IN ('ERR_CHARGEBACK_NEEDS_REVIEW', 'ERR_ILLEGAL_TRANSITION') THEN
      RAISE;
    END IF;
  END;

  SELECT * INTO v_payment FROM public.payments p WHERE p.id = p_payment_id;
  PERFORM private.open_payment_exception(p_payment_id, coalesce(v_payment.gateway, 'internal'),
    coalesce(v_payment.gateway_reference, p_payment_id::text), 'chargeback_needs_review',
    v_payment.amount_minor, v_payment.currency,
    jsonb_build_object('request_id', v_payment.request_id, 'payment_kind', v_payment.kind,
                       'reason_key', v_message, 'why', v_detail,
                       'fee_minor', p_chargeback_fee_minor, 'chargeback_reason', p_reason_key));
  RETURN NULL;
END $$;

-- -----------------------------------------------------------------------------------------------
-- The sweeps.
-- -----------------------------------------------------------------------------------------------

-- A failure the next run can get past: a serialisation failure or deadlock, a lock it could not
-- take, or the server short of resources. Anything else fails the same way next time.
CREATE FUNCTION private.sweep_failure_is_transient(p_sqlstate text)
RETURNS boolean
LANGUAGE sql
IMMUTABLE
SET search_path = ''
AS $$
  SELECT coalesce(p_sqlstate LIKE '40%' OR p_sqlstate LIKE '53%' OR p_sqlstate = '55P03', false);
$$;

-- Holds a job a sweep cannot settle for a person: one open row per job and kind, keyed by the
-- request, which is what finance looks the job up by.
CREATE FUNCTION private.hold_sweep_failure(p_request_id uuid, p_kind text, p_reason_key text)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_payment public.payments%ROWTYPE;
BEGIN
  SELECT * INTO v_payment FROM public.payments p
  WHERE p.request_id = p_request_id AND p.kind = 'job'
  ORDER BY p.created_at DESC
  LIMIT 1;
  PERFORM private.open_payment_exception(v_payment.id, coalesce(v_payment.gateway, 'internal'),
    p_request_id::text, p_kind, v_payment.amount_minor, v_payment.currency,
    jsonb_build_object('request_id', p_request_id, 'reason_key', p_reason_key));
END $$;

-- recognise_due_earnings, restated whole from 20260921121000: a job held for a person is skipped,
-- including one whose goods money is held (its earnings cannot be recognised before that money is
-- released) and one whose chargeback a person is reviewing, and a failure that will repeat holds
-- it.
CREATE OR REPLACE FUNCTION private.recognise_due_earnings(p_limit integer DEFAULT 200)
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_hours  integer := coalesce(private.remote_config_int('settlement_hold_hours'), 24);
  v_count  integer := 0;
  v_row    record;
  v_state  text;
  v_reason text;
BEGIN
  FOR v_row IN
    SELECT j.request_id FROM public.jobs j
    JOIN public.requests r ON r.id = j.request_id
    WHERE r.status = 'confirmed'
      AND j.confirmed_at IS NOT NULL
      AND j.confirmed_at < now() - make_interval(hours => v_hours)
      AND NOT EXISTS (SELECT 1 FROM public.payment_exceptions e
                      WHERE e.reference = j.request_id::text
                        AND e.kind IN ('earnings_recognise_failed', 'float_release_failed')
                        AND e.resolved_at IS NULL)
      AND NOT EXISTS (SELECT 1 FROM public.payment_exceptions e
                      JOIN public.payments p ON p.id = e.payment_id
                      WHERE p.request_id = j.request_id AND p.kind <> 'tip'
                        AND e.kind = 'chargeback_needs_review' AND e.resolved_at IS NULL)
    ORDER BY j.confirmed_at
    LIMIT least(greatest(coalesce(p_limit, 200), 1), 1000)
  LOOP
    BEGIN
      PERFORM private.recognise_earnings(v_row.request_id);
      v_count := v_count + 1;
    EXCEPTION WHEN OTHERS THEN
      GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
      v_reason := CASE WHEN SQLERRM ~ '^ERR_[A-Z_]+$' THEN SQLERRM ELSE 'ERR_INTERNAL' END;
      PERFORM private.emit_event('payment', v_row.request_id::text, 'earnings.recognise_failed',
        jsonb_build_object('request_id', v_row.request_id, 'reason_key', v_reason));
      -- Goods money the float sweep has not released yet, and a lock or a deadlock, pass on their
      -- own and are tried again next run.
      IF v_reason <> 'ERR_ITEM_FLOAT_PENDING'
         AND NOT private.sweep_failure_is_transient(v_state) THEN
        BEGIN
          PERFORM private.hold_sweep_failure(v_row.request_id, 'earnings_recognise_failed',
                                             v_reason);
        EXCEPTION WHEN OTHERS THEN
          -- Recording it must not undo the rest of the run. The event above still names the job,
          -- and it is tried again next run, as before.
          NULL;
        END;
      END IF;
    END;
  END LOOP;
  RETURN v_count;
END $$;

-- auto_approve_float_receipts, restated whole from 20261215130000: a job held for a person is
-- skipped, and so is one whose chargeback a person is reviewing; a top-up the customer has not
-- answered yet is left to its own expiry instead of being attempted, and a failure that will
-- repeat holds the job.
CREATE OR REPLACE FUNCTION private.auto_approve_float_receipts(p_limit integer DEFAULT 200)
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_hours  integer := coalesce(private.remote_config_int('float_auto_approve_hours'), 24);
  v_count  integer := 0;
  v_row    record;
  v_state  text;
  v_reason text;
BEGIN
  FOR v_row IN
    SELECT j.request_id FROM public.jobs j
    JOIN public.requests r ON r.id = j.request_id
    WHERE j.item_float_spent_minor IS NOT NULL
      AND j.item_float_approved_at IS NULL
      AND r.status IN ('completed_by_provider', 'confirmed')
      AND j.completed_at IS NOT NULL
      AND greatest(j.completed_at, coalesce(j.item_float_submitted_at, j.completed_at))
          < now() - make_interval(hours => v_hours)
      AND NOT EXISTS (SELECT 1 FROM public.float_top_ups t
                      WHERE t.request_id = j.request_id AND t.status IN ('requested', 'approved'))
      AND NOT EXISTS (SELECT 1 FROM public.payment_exceptions e
                      WHERE e.reference = j.request_id::text
                        AND e.kind = 'float_release_failed' AND e.resolved_at IS NULL)
      AND NOT EXISTS (SELECT 1 FROM public.payment_exceptions e
                      JOIN public.payments p ON p.id = e.payment_id
                      WHERE p.request_id = j.request_id AND p.kind <> 'tip'
                        AND e.kind = 'chargeback_needs_review' AND e.resolved_at IS NULL)
    ORDER BY greatest(j.completed_at, coalesce(j.item_float_submitted_at, j.completed_at))
    LIMIT least(greatest(coalesce(p_limit, 200), 1), 1000)
  LOOP
    BEGIN
      PERFORM private.release_item_float(v_row.request_id, NULL);
      v_count := v_count + 1;
    EXCEPTION WHEN OTHERS THEN
      GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
      v_reason := CASE WHEN SQLERRM ~ '^ERR_[A-Z_]+$' THEN SQLERRM ELSE 'ERR_INTERNAL' END;
      PERFORM private.emit_event('payment', v_row.request_id::text, 'float.auto_release_failed',
        jsonb_build_object('request_id', v_row.request_id, 'reason_key', v_reason));
      IF NOT private.sweep_failure_is_transient(v_state) THEN
        BEGIN
          PERFORM private.hold_sweep_failure(v_row.request_id, 'float_release_failed', v_reason);
        EXCEPTION WHEN OTHERS THEN
          NULL;  -- as in recognise_due_earnings: the event stands and the job is tried again
        END;
      END IF;
    END;
  END LOOP;
  RETURN v_count;
END $$;

-- -----------------------------------------------------------------------------------------------
-- Jobs charged back while held before this migration: still in a working state, or `confirmed`
-- and failing the earnings sweep every hour. Moved quietly; safe to run again.
-- -----------------------------------------------------------------------------------------------
CREATE FUNCTION private.repair_charged_back_jobs()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_count integer := 0;
  v_row   record;
BEGIN
  FOR v_row IN
    SELECT DISTINCT t.request_id
    FROM ledger.transactions t
    JOIN public.payments p ON p.request_id = t.request_id AND p.kind = 'job'
                          AND t.idempotency_key = 'chargeback:' || p.id::text
    JOIN public.requests r ON r.id = t.request_id
    WHERE t.kind = 'chargeback'
      AND r.status IN ('paid_held', 'assigned', 'en_route', 'arrived', 'in_progress',
                       'completed_by_provider', 'confirmed', 'disputed')
      AND NOT EXISTS (SELECT 1 FROM ledger.transactions e
                      WHERE e.request_id = t.request_id AND e.kind = 'earnings_recognised')
  LOOP
    IF private.end_job_after_chargeback(v_row.request_id, false) THEN
      v_count := v_count + 1;
    END IF;
  END LOOP;
  RETURN v_count;
END $$;

REVOKE ALL ON FUNCTION
  private.open_payment_exception(uuid, text, text, text, bigint, char, jsonb),
  private.end_job_after_chargeback(uuid, boolean),
  private.record_chargeback_contest(uuid, bigint, text),
  private.sweep_failure_is_transient(text),
  private.hold_sweep_failure(uuid, text, text),
  private.repair_charged_back_jobs()
  FROM PUBLIC, anon, authenticated;

SELECT private.repair_charged_back_jobs();
