-- Direct payment is removed (owner, 2026-12-15). Every errand is paid in the app through the
-- Flutterwave checkout: the money is held until the errand is done, and the provider is paid out
-- after it. No country runs in direct mode any more; this retires 20261121120000 (ADR-0025).
--
--   * It refuses to run while a direct job is still open. Such a job was hired with nothing held,
--     so the paid path cannot finish it, and the direct path goes here. `requests` is locked
--     from that count until the countries stop being direct, so nothing can be hired directly in
--     between.
--   * A country that was direct loses `config.client.payment_mode` (absent means in the app) and
--     gains Flutterwave as its payment and payout provider where it names none, as the wave-1
--     packs did (20261210130000). The CHECK then allows `in_app` or nothing.
--   * The five functions that still branched on direct are replaced without the branch before
--     anything they call is dropped: a plpgsql body is not dependency-tracked. Signatures and
--     grants are unchanged.
--   * The goods money now runs only in the app, so its in-app path is made to work end to end:
--     the provider can upload the receipt, cannot say the job is done before filing it, and a
--     job confirmed or disputed without one can still file a first one, and the customer's day to
--     look at a receipt runs from when it was filed. A receipt of nothing needs no photo.
--     Once goods are receipted, `cancel_job` refuses as it already did once the float was
--     released: the provider has paid for them, so the way out is a dispute, and
--     `resolve_dispute` now settles the goods money on the receipt before deciding the price.
--   * Dropped: confirm_hire, record_goods_receipt, close_direct_jobs and its cron job, the three
--     triggers that refused a payment, a dispute or completion on a direct job,
--     country_payment_mode, and the index of confirmed direct jobs.
--   * Kept, expand then contract (ADR-0040 §4): `jobs.direct_payment`, `goods_spent_minor`,
--     `goods_receipt_path` and `goods_recorded_at`. Installed app builds select `direct_payment`
--     and `goods_spent_minor`, so the columns go in a later migration, once
--     `min_supported_app_version` has passed every such build. Nothing writes them any more.
--   * `do_assign_job` and `assign_job` are unchanged; the paid path is their only caller now.

-- ---------------------------------------------------------------------------------------------
-- Nothing direct may still be open, and nothing can become direct while this runs. Then every
-- country pays in the app: providers only where the pack names none, so an approved change is
-- never undone.
-- ---------------------------------------------------------------------------------------------
DO $$
DECLARE
  v_open   integer;
  v_counts text;
  v_ids    text;
  v_capped integer;
BEGIN
  -- confirm_hire locks its request row before it reads the country's mode, so this waits for any
  -- hire already past that read, and holds every new one until the countries below have stopped
  -- being direct (to the end of the migration where it runs as one transaction).
  -- Every table this migration alters is locked here, in one statement, rather than upgraded
  -- halfway through: a webhook holding a payment row while it waits on `requests` would otherwise
  -- deadlock with the DROP TRIGGER on `payments` below, and an upload whose policy reads `jobs`
  -- with the DROP POLICY on `storage.objects`. The order is theirs: an upload's insert before the
  -- tables its policy reads, and confirm_payment's payments, then requests, then jobs. A deadlock
  -- that still happens aborts the whole transaction, so applying the migration again is safe; a
  -- quiet window makes it unlikely.
  LOCK TABLE storage.objects, public.payments, public.disputes, public.requests, public.jobs
    IN ACCESS EXCLUSIVE MODE;

  SELECT sum(s.n)::integer, string_agg(s.status::text || ' ' || s.n, ', ' ORDER BY s.status)
  INTO v_open, v_counts
  FROM (SELECT r.status, count(*) AS n
        FROM public.jobs j
        JOIN public.requests r ON r.id = j.request_id
        WHERE j.direct_payment AND r.status NOT IN ('closed', 'cancelled')
        GROUP BY r.status) s;
  IF coalesce(v_open, 0) > 0 THEN
    SELECT string_agg(x.id::text, ', ' ORDER BY x.created_at, x.id) INTO v_ids
    FROM (SELECT r.id, r.created_at
          FROM public.jobs j
          JOIN public.requests r ON r.id = j.request_id
          WHERE j.direct_payment AND r.status NOT IN ('closed', 'cancelled')
          ORDER BY r.created_at, r.id
          LIMIT 10) x;
    RAISE EXCEPTION 'direct payment cannot be removed: % direct job(s) still open (%)',
      v_open, v_counts
      USING DETAIL = 'oldest request ids: ' || v_ids,
            HINT = 'First stop new direct hires: set config.client.payment_mode to ''in_app'', '
                   || 'with its payment and payout providers, in each direct country through an '
                   || 'approved config change. confirm_hire then refuses, and a job already hired '
                   || 'keeps the direct path to its end. Then let the open ones finish: assigned, '
                   || 'en_route, arrived or in_progress, either side cancels with cancel_job; '
                   || 'completed_by_provider, the customer confirms, or auto_confirm_jobs does '
                   || 'after job_auto_confirm_hours; confirmed, private.close_direct_jobs() closes '
                   || 'it once chat_window_hours_after_confirm has passed. Nothing else cancels '
                   || 'one. Apply this migration again when none is open.';
  END IF;

  -- Not yet hired, so not counted above: a request still collecting offers or agreed under
  -- direct terms keeps its goods cap in item_float_minor, which from here is the item float the
  -- customer prepays (on the quote before paying; the unspent part comes back after the
  -- receipt). Nothing is charged until they pay, so they are reported rather than changed. A
  -- country switched to in_app ahead of this, as the hint above asks, is found by its direct jobs.
  SELECT sum(s.n)::integer, string_agg(s.status::text || ' ' || s.n, ', ' ORDER BY s.status)
  INTO v_capped, v_counts
  FROM (SELECT r.status, count(*) AS n
        FROM public.requests r
        WHERE r.item_float_minor > 0
          AND r.status IN ('draft', 'published', 'offers_received', 'negotiating', 'agreed')
          AND r.country_code IN (
                SELECT c.code FROM public.countries c
                WHERE c.config -> 'client' ->> 'payment_mode' = 'direct'
                UNION
                SELECT d.country_code FROM public.requests d
                JOIN public.jobs j ON j.request_id = d.id
                WHERE j.direct_payment)
        GROUP BY r.status) s;
  IF coalesce(v_capped, 0) > 0 THEN
    RAISE NOTICE 'direct payment removed: % request(s) not yet hired in a country that paid directly carry a goods cap (%)',
      v_capped, v_counts
      USING HINT = 'A cap set under direct terms is now the item float the customer prepays. '
                   || 'Tell them before they pay.';
  END IF;

  UPDATE public.countries c
  SET config = jsonb_set(c.config, '{client}', (c.config -> 'client') - 'payment_mode')
               || jsonb_build_object('server',
                    '{"payment_providers": ["flutterwave"], "payout_providers": ["flutterwave"]}'::jsonb
                    || coalesce(c.config -> 'server', '{}'::jsonb))
  WHERE c.config -> 'client' ->> 'payment_mode' = 'direct';
END $$;

ALTER TABLE public.countries DROP CONSTRAINT countries_payment_mode;
ALTER TABLE public.countries ADD CONSTRAINT countries_payment_mode CHECK (
  config -> 'client' -> 'payment_mode' IS NULL
  OR config -> 'client' ->> 'payment_mode' = 'in_app');

-- ---------------------------------------------------------------------------------------------
-- country_pack_gaps, replaced whole: every country needs its payment and payout providers and
-- its payment methods, and may route neither through the development provider. Otherwise the
-- 20261209120100 definition.
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.country_pack_gaps(p_code char(2))
RETURNS text[]
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT coalesce(array_agg(gap ORDER BY gap), '{}'::text[])
  FROM (
    SELECT 'cities' AS gap WHERE NOT EXISTS (
      SELECT 1 FROM public.cities c WHERE c.country_code = p_code)
    UNION ALL
    SELECT 'legal.terms' WHERE NOT EXISTS (
      SELECT 1 FROM public.legal_documents d
      WHERE d.country_code = p_code AND d.type = 'terms'
        AND d.published_at IS NOT NULL AND d.published_at <= now())
    UNION ALL
    SELECT 'legal.privacy' WHERE NOT EXISTS (
      SELECT 1 FROM public.legal_documents d
      WHERE d.country_code = p_code AND d.type = 'privacy'
        AND d.published_at IS NOT NULL AND d.published_at <= now())
    UNION ALL
    SELECT 'config.client.accepted_id_types' WHERE NOT EXISTS (
      SELECT 1 FROM public.countries c
      WHERE c.code = p_code
        AND jsonb_array_length(coalesce(c.config -> 'client' -> 'accepted_id_types',
                                        '[]'::jsonb)) > 0)
    UNION ALL
    SELECT 'config.server.sms_providers' WHERE NOT EXISTS (
      SELECT 1 FROM public.countries c
      WHERE c.code = p_code
        AND (NOT coalesce(c.config -> 'client' -> 'sign_in_methods' ? 'phone', true)
             OR jsonb_array_length(coalesce(c.config -> 'server' -> 'sms_providers',
                                            '[]'::jsonb)) > 0))
    UNION ALL
    SELECT 'config.server.payment_providers' WHERE NOT EXISTS (
      SELECT 1 FROM public.countries c
      WHERE c.code = p_code
        AND jsonb_array_length(coalesce(c.config -> 'server' -> 'payment_providers',
                                        '[]'::jsonb)) > 0)
    UNION ALL
    SELECT 'config.server.payout_providers' WHERE NOT EXISTS (
      SELECT 1 FROM public.countries c
      WHERE c.code = p_code
        AND jsonb_array_length(coalesce(c.config -> 'server' -> 'payout_providers',
                                        '[]'::jsonb)) > 0)
    UNION ALL
    -- A live country whose only payment provider is the development one would report a customer
    -- paid when nobody did. The Edge Function refuses it too; refusing it here means nobody has
    -- to find out that way.
    SELECT 'config.server.payment_providers.console_only' WHERE EXISTS (
      SELECT 1 FROM public.countries c
      WHERE c.code = p_code
        AND coalesce(c.config -> 'server' -> 'payment_providers', '[]'::jsonb) = '["console"]'::jsonb)
    UNION ALL
    -- The same for payouts (owner, 2026-12-09: money goes through Flutterwave in every country,
    -- never the test gateway): a provider would be told they were paid when nobody paid them.
    SELECT 'config.server.payout_providers.console_only' WHERE EXISTS (
      SELECT 1 FROM public.countries c
      WHERE c.code = p_code
        AND coalesce(c.config -> 'server' -> 'payout_providers', '[]'::jsonb) = '["console"]'::jsonb)
    UNION ALL
    -- A country taking payments in the app says how its customers pay (2026-12-08): with no list
    -- the app could only guess, and Nigeria must not be offered mobile money.
    SELECT 'config.client.payment_methods' WHERE EXISTS (
      SELECT 1 FROM public.countries c
      WHERE c.code = p_code
        AND CASE WHEN jsonb_typeof(c.config -> 'client' -> 'payment_methods') = 'array'
                 THEN jsonb_array_length(c.config -> 'client' -> 'payment_methods') = 0
                 ELSE true END)
    UNION ALL
    -- A method no app knows how to show would be offered nowhere and refused by `start_payment`.
    SELECT 'config.client.payment_methods.unknown' WHERE EXISTS (
      SELECT 1 FROM public.countries c
      CROSS JOIN LATERAL jsonb_array_elements(
        CASE WHEN jsonb_typeof(c.config -> 'client' -> 'payment_methods') = 'array'
             THEN c.config -> 'client' -> 'payment_methods' ELSE '[]'::jsonb END) m
      WHERE c.code = p_code
        AND (jsonb_typeof(m) <> 'string'
             OR NOT (m #>> '{}') = ANY (private.known_payment_methods())))
  ) gaps;
$$;

-- ---------------------------------------------------------------------------------------------
-- cancel_job, replaced whole without the direct branch: every cancellable job holds a payment.
-- One addition: goods receipted but not yet approved also refuse (see the goods money below).
-- Otherwise the 20261208120100 definition.
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.cancel_job(
  p_idempotency_key text, p_request_id uuid, p_reason_code text)
RETURNS TABLE (refund_minor bigint, fee_minor bigint, currency char(3))
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_claim    jsonb;
  v_request  public.requests%ROWTYPE;
  v_job      public.jobs%ROWTYPE;
  v_payment  public.payments%ROWTYPE;
  v_provider boolean;
  v_fee      bigint;
  v_gwfee    bigint;
  v_refund   bigint;
  v_comm     bigint;
  v_sckept   bigint := 0;
  v_scback   bigint := 0;
  v_shown    bigint;
  v_entries  jsonb;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'cancel_job',
    jsonb_build_object('request_id', p_request_id, 'reason', p_reason_code));
  IF v_claim IS NOT NULL THEN
    RETURN QUERY SELECT (v_claim ->> 'refund_minor')::bigint,
                        (v_claim ->> 'fee_minor')::bigint,
                        (v_claim ->> 'currency')::char(3);
    RETURN;
  END IF;
  IF p_reason_code IS NULL OR p_reason_code !~ '^[a-z0-9_]{3,60}$' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_request FROM public.requests r WHERE r.id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_REQUEST_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = p_request_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  v_provider := v_uid IN (v_job.provider_id, v_job.worker_id);
  IF NOT v_provider AND v_request.customer_id <> v_uid THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  IF v_request.status NOT IN ('paid_held', 'assigned', 'en_route', 'arrived', 'in_progress',
                              'completed_by_provider') THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_CANCELLABLE' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_payment FROM public.payments p
  WHERE p.request_id = p_request_id AND p.kind = 'job' AND p.status = 'held' FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_PAYMENT_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  -- A float already released is money the provider has spent in a shop. Unwinding that is a
  -- dispute, not a cancellation.
  IF v_job.item_float_approved_at IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_CANCELLABLE' USING ERRCODE = 'P0001',
      DETAIL = 'the item float has already been released';
  END IF;
  -- So is one filed but not yet approved: the receipt says the goods are bought, and refunding
  -- the whole float would leave the provider paying for them. A receipt of nothing is no bar.
  IF coalesce(v_job.item_float_spent_minor, 0) > 0
     OR EXISTS (SELECT 1 FROM public.float_top_ups t WHERE t.request_id = p_request_id) THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_CANCELLABLE' USING ERRCODE = 'P0001',
      DETAIL = 'a goods receipt has been filed';
  END IF;

  -- The fee is on the job price, never on the goods money.
  v_fee := private.cancellation_fee_minor(v_payment.job_amount_minor, v_request.status,
                                          v_provider);
  v_gwfee := CASE WHEN v_fee > 0 THEN coalesce(v_job.actual_gateway_fee_minor, 0) ELSE 0 END;
  -- The service charge follows the price (ADR-0040): the platform keeps the charge on the fee
  -- the customer pays, and the rest of it goes back with the refund.
  v_sckept := private.proportional_share(v_payment.service_charge_minor, v_fee,
                                         v_payment.job_amount_minor);
  v_scback := v_payment.service_charge_minor - v_sckept;
  v_refund := v_payment.job_amount_minor + v_payment.service_charge_minor
              + v_payment.float_minor - v_fee - v_sckept - v_gwfee;
  IF v_refund <= 0 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'the fee would consume the whole payment';
  END IF;

  v_entries := jsonb_build_array(
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'held_funds',
                       'amount_minor', v_payment.job_amount_minor
                                       + v_payment.service_charge_minor),
    jsonb_build_object('owner_kind', 'platform', 'account_type', 'refunds_payable',
                       'amount_minor', -v_refund));
  IF v_payment.float_minor > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'item_float',
                         'amount_minor', v_payment.float_minor));
  END IF;
  IF v_fee > 0 THEN
    v_comm := private.apply_bps(v_fee, coalesce(v_job.commission_rate_bps, 1250));
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'platform_revenue',
                         'amount_minor', -v_comm),
      jsonb_build_object('owner_kind', 'user', 'owner_id', v_job.provider_id,
                         'account_type', 'provider_earnings', 'amount_minor', -(v_fee - v_comm)));
  END IF;
  IF v_sckept > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'service_charge_revenue',
                         'amount_minor', -v_sckept));
  END IF;
  IF v_gwfee > 0 THEN
    v_entries := v_entries || jsonb_build_array(
      jsonb_build_object('owner_kind', 'platform', 'account_type', 'gateway_fees',
                         'amount_minor', -v_gwfee));
  END IF;

  PERFORM ledger.post('cancellation', v_payment.currency,
    'cancel:' || p_request_id::text, v_entries, p_request_id, v_uid);

  INSERT INTO public.refunds (payment_id, request_id, amount_minor, currency, reason_code,
                              requested_by)
  -- No `RETURNING`: the id was only ever wanted for the emit, and the trigger reads it off NEW.
  VALUES (v_payment.id, p_request_id, v_refund, v_payment.currency, p_reason_code, v_uid);

  UPDATE public.payments p SET status = 'refunded' WHERE p.id = v_payment.id;
  PERFORM private.job_transition(p_request_id, v_request.status, 'cancelled', v_uid,
    CASE WHEN v_provider THEN 'provider' ELSE 'customer' END::public.job_actor_kind,
    p_reason_code, p_idempotency_key,
    -- Both parties read a job's events, so the refund is in the job's own terms here, without the
    -- service charge that goes back beside it (ADR-0040).
    jsonb_build_object('refund_minor', v_refund - v_scback, 'fee_minor', v_fee));

  PERFORM private.notify(v_request.customer_id, 'job_status',
    'notification.job.cancelled.title', 'notification.job.cancelled.body',
    jsonb_build_object('request_id', p_request_id, 'refund_minor', v_refund,
                       'fee_minor', v_fee, 'currency', v_payment.currency,
                       'by_provider', v_provider), '/requests/' || p_request_id::text);
  PERFORM private.notify(v_job.provider_id, 'job_status',
    'notification.job.cancelled.title', 'notification.job.cancelled.body',
    jsonb_build_object('request_id', p_request_id,
                       'compensation_minor', v_fee - coalesce(v_comm, 0),
                       'currency', v_payment.currency, 'by_provider', v_provider),
    '/jobs/' || p_request_id::text);

  -- The `refund.requested` event belongs to the table now, not to this function. A provider who
  -- cancels is told the refund in the job's terms, like the event above.
  v_shown := CASE WHEN v_provider THEN v_refund - v_scback ELSE v_refund END;
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('refund_minor', v_shown, 'fee_minor', v_fee,
                       'currency', v_payment.currency));

  RETURN QUERY SELECT v_shown, v_fee, v_payment.currency;
END $$;

-- ---------------------------------------------------------------------------------------------
-- get_payment_quote, replaced whole without the direct refusal. Otherwise the 20261208120100
-- definition.
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_payment_quote(p_request_id uuid, p_promo_code text DEFAULT NULL)
RETURNS TABLE (price_minor bigint, discount_minor bigint, service_charge_bps integer,
               service_charge_minor bigint, float_minor bigint, float_surcharge_minor bigint,
               total_minor bigint, currency char(3))
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_request  public.requests%ROWTYPE;
  v_job      public.jobs%ROWTYPE;
  v_promo    public.promo_codes%ROWTYPE;
  v_discount bigint := 0;
  v_float    bigint;
BEGIN
  SELECT * INTO v_request FROM public.requests r
  WHERE r.id = p_request_id AND r.customer_id = v_uid;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_REQUEST_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = p_request_id;
  IF NOT FOUND OR v_job.agreed_amount_minor IS NULL THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_request.status NOT IN ('agreed', 'payment_pending') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  IF nullif(btrim(coalesce(p_promo_code, '')), '') IS NOT NULL THEN
    SELECT * INTO v_promo FROM public.promo_codes p
    WHERE p.country_code = v_request.country_code AND p.code = upper(btrim(p_promo_code));
    IF NOT FOUND THEN
      RAISE EXCEPTION 'ERR_PROMO_INVALID' USING ERRCODE = 'P0001';
    END IF;
    PERFORM private.assert_promo_usable(v_promo, v_uid, v_job.agreed_amount_minor, v_job.currency);
    v_discount := private.promo_discount_minor(v_promo, v_job.agreed_amount_minor);
  END IF;

  v_float := coalesce(v_request.item_float_minor, 0);
  RETURN QUERY
  SELECT v_job.agreed_amount_minor, v_discount, c.service_charge_bps, c.service_charge_minor,
         v_float, c.float_surcharge_minor, c.total_minor, v_job.currency
  FROM private.customer_charge(v_job.agreed_amount_minor, v_discount, v_float,
                               v_request.country_code) c;
END $$;

-- ---------------------------------------------------------------------------------------------
-- pay_out_settled_jobs, replaced whole: no job is passed over for being direct. Otherwise the
-- 20261205120000 definition.
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.pay_out_settled_jobs(p_limit integer DEFAULT 100)
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_count integer := 0;
  v_row   record;
  v_owed  bigint;
BEGIN
  IF NOT coalesce((SELECT (rc.value #>> '{}')::boolean FROM public.remote_config rc
                   WHERE rc.key = 'auto_payout_settled_jobs' AND rc.country_code IS NULL
                     AND jsonb_typeof(rc.value) = 'boolean'), true) THEN
    RETURN 0;
  END IF;
  FOR v_row IN
    SELECT j.request_id, j.provider_id, j.currency,
           j.net_minor - coalesce(j.actual_gateway_fee_minor, 0) AS share
    FROM public.jobs j
    JOIN public.requests r ON r.id = j.request_id
    WHERE r.status = 'settlement_pending'
      AND NOT EXISTS (SELECT 1 FROM public.payouts p
                      WHERE p.request_id = j.request_id
                        AND p.status IN ('requested', 'submitted', 'pending', 'succeeded'))
    ORDER BY j.confirmed_at
    LIMIT least(greatest(coalesce(p_limit, 100), 1), 500)
  LOOP
    BEGIN
      PERFORM pg_advisory_xact_lock(hashtextextended(
        'available:' || v_row.provider_id::text || ':' || v_row.currency, 0));
      v_owed := least(v_row.share,
                      private.available_minor(v_row.provider_id, 'provider_earnings',
                                              v_row.currency));
      IF v_owed > 0 THEN
        PERFORM private.create_payout(v_row.provider_id, 'provider_earnings', v_owed,
          v_row.currency, v_row.request_id, NULL);
        v_count := v_count + 1;
      ELSE
        -- Already withdrawn by the provider: the job's money left by another route.
        PERFORM private.job_transition(v_row.request_id, 'settlement_pending', 'settled',
          NULL, 'system', 'paid_by_withdrawal');
      END IF;
    EXCEPTION WHEN OTHERS THEN
      PERFORM private.emit_event('payout', v_row.request_id::text, 'payout.deferred',
        jsonb_build_object('request_id', v_row.request_id,
                           'reason_key', CASE WHEN SQLERRM ~ '^ERR_[A-Z_]+$'
                                              THEN SQLERRM ELSE 'ERR_INTERNAL' END));
    END;
  END LOOP;
  RETURN v_count;
END $$;

-- ---------------------------------------------------------------------------------------------
-- concierge_begin_turn, replaced whole without `payment_mode`: there is one way to pay, so Ask
-- Suskii no longer needs telling which. Otherwise the 20261209120000 definition.
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.concierge_begin_turn(p_conversation_id uuid, p_idempotency_key text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid       uuid := private.require_user();
  v_conv      public.ai_conversations%ROWTYPE;
  v_profile   public.profiles%ROWTYPE;
  v_replay    jsonb;
  v_enabled   boolean;
  v_quota     jsonb;
  v_budget    jsonb;
  v_limits    jsonb;
  v_existing  public.ai_usage%ROWTYPE;
  v_minute    integer;
  v_last      timestamptz;
  v_per_min   integer;
  v_max_turns integer;
  v_limited   text;
  v_reset_at  timestamptz;
  v_funded    text;
  v_reserved  boolean := false;
BEGIN
  IF p_idempotency_key IS NULL OR length(p_idempotency_key) NOT BETWEEN 16 AND 128 THEN
    RAISE EXCEPTION 'ERR_IDEMPOTENCY_KEY_INVALID' USING ERRCODE = '22023';
  END IF;
  SELECT * INTO v_conv FROM public.ai_conversations c
  WHERE c.id = p_conversation_id AND c.user_id = v_uid;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_CONVERSATION_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_profile FROM public.profiles p WHERE p.user_id = v_uid;

  SELECT jsonb_build_object('body', m.body, 'structured_draft', m.structured_draft,
                            'proposed_action', m.proposed_action, 'language', m.language,
                            'created_at', m.created_at, 'id', m.id::text,
                            'action_target', m.action_target)
  INTO v_replay
  FROM public.ai_messages m
  WHERE m.user_id = v_uid AND m.role = 'assistant' AND m.idempotency_key = p_idempotency_key;

  v_enabled := private.concierge_enabled(v_uid, v_conv.country_code);
  v_limits := private.ai_limits();

  IF v_replay IS NULL AND v_enabled THEN
    -- The lock that makes the limit hold: everything from here to the reservation runs one turn
    -- at a time per person, so a second message waits for the first and then counts it.
    v_quota := private.ai_quota(v_uid, true);
    v_budget := private.ai_budget_state();

    SELECT * INTO v_existing FROM public.ai_usage u
    WHERE u.user_id = v_uid AND u.idempotency_key = p_idempotency_key;

    v_per_min := coalesce(private.remote_config_int('concierge.messages_per_minute'), 20);
    v_max_turns := coalesce(private.remote_config_int('concierge.turns_per_conversation'), 30);
    SELECT count(*) FILTER (WHERE u.created_at > now() - interval '1 minute'), max(u.created_at)
    INTO v_minute, v_last
    FROM public.ai_usage u
    WHERE u.user_id = v_uid AND u.status <> 'released' AND u.created_at > now() - interval '1 minute'
      AND u.idempotency_key <> p_idempotency_key;

    IF v_existing.id IS NOT NULL AND v_existing.status = 'reserved'
       AND v_existing.created_at > now() - interval '2 minutes' THEN
      -- The same message is already being answered: a double tap, or a retry racing the first.
      v_limited := 'in_progress';
    ELSIF (v_quota ->> 'suspended_until') IS NOT NULL THEN
      v_limited := 'suspended';
      v_reset_at := (v_quota ->> 'suspended_until')::timestamptz;
    ELSIF (v_budget ->> 'month_exceeded')::boolean THEN
      v_limited := 'budget';
      v_reset_at := (v_budget ->> 'month_resets_at')::timestamptz;
    ELSIF (v_budget ->> 'day_exceeded')::boolean THEN
      v_limited := 'budget';
      v_reset_at := (v_budget ->> 'day_resets_at')::timestamptz;
    ELSIF v_conv.turn_count >= v_max_turns THEN
      v_limited := 'turns';
    -- Only when a cooldown is set: a turn that waited on the lock started before the one it waited
    -- for was stamped, so with no cooldown the comparison below would still refuse it.
    ELSIF (v_limits ->> 'cooldown_seconds')::integer > 0 AND v_last IS NOT NULL
          AND v_last > now() - make_interval(secs => (v_limits ->> 'cooldown_seconds')::integer) THEN
      v_limited := 'cooldown';
      v_reset_at := v_last + make_interval(secs => (v_limits ->> 'cooldown_seconds')::integer);
    ELSIF v_minute >= v_per_min THEN
      v_limited := 'minute';
      v_reset_at := now() + interval '1 minute';
    ELSIF v_existing.id IS NOT NULL AND v_existing.status <> 'released' THEN
      -- A retry of a message already counted (it failed, or the function died): same row, same
      -- funding, not counted twice.
      v_funded := v_existing.funded_by;
    ELSIF (v_quota ->> 'remaining_today')::integer > 0 THEN
      v_funded := 'allowance';
    ELSIF (v_quota ->> 'credits')::integer > 0 THEN
      v_funded := 'credit';
    ELSIF (v_quota ->> 'remaining_this_month')::integer <= 0 THEN
      v_limited := 'month';
      v_reset_at := (v_quota ->> 'month_resets_at')::timestamptz;
    ELSE
      v_limited := 'day';
      v_reset_at := (v_quota ->> 'day_resets_at')::timestamptz;
    END IF;

    IF v_limited IS NULL THEN
      IF v_existing.id IS NOT NULL THEN
        UPDATE public.ai_usage u
        SET status = 'reserved', funded_by = v_funded, created_at = now(), settled_at = NULL
        WHERE u.id = v_existing.id;
      ELSE
        INSERT INTO public.ai_usage (user_id, conversation_id, feature, country_code,
                                     idempotency_key, funded_by)
        VALUES (v_uid, v_conv.id, v_conv.feature, v_conv.country_code, p_idempotency_key, v_funded);
      END IF;
      -- A credit is spent when it newly pays for a message, and only then.
      IF v_funded = 'credit' AND (v_existing.id IS NULL OR v_existing.status = 'released') THEN
        UPDATE public.ai_usage_accounts a SET bonus_credits = a.bonus_credits - 1
        WHERE a.user_id = v_uid AND a.bonus_credits > 0;
      END IF;
      v_reserved := true;
      v_quota := private.ai_quota(v_uid, false);
    END IF;
  ELSIF v_replay IS NULL THEN
    v_quota := private.ai_quota(v_uid, false);
  END IF;

  RETURN jsonb_build_object(
    'conversation_id', v_conv.id,
    'enabled', v_enabled,
    'limited', v_limited,
    'reset_at', v_reset_at,
    'reserved', v_reserved,
    'usage', CASE WHEN v_quota IS NULL THEN NULL ELSE v_quota - 'tier' END,
    'limits', v_limits - 'cooldown_seconds',
    'replay', v_replay,
    'country_code', v_conv.country_code,
    'language', coalesce(v_conv.language,
                         CASE WHEN v_profile.language IN ('en', 'pcm') THEN v_profile.language END, 'en'),
    'currency', (SELECT jsonb_build_object('code', cu.code, 'exponent', cu.exponent)
                 FROM public.countries co JOIN public.currencies cu ON cu.code = co.currency_code
                 WHERE co.code = v_conv.country_code),
    'state', v_conv.state,
    'turn_count', v_conv.turn_count,
    -- ADR-0006: model ids are configuration. No row, no model: the function hands off to the form.
    'routes', coalesce(private.remote_config_json('ai.routes.concierge.text', v_conv.country_code),
                       '[]'::jsonb),
    'history', coalesce((
      SELECT jsonb_agg(jsonb_build_object('role', h.role, 'body', h.body) ORDER BY h.id)
      FROM (SELECT m.id, m.role, m.body FROM public.ai_messages m
            WHERE m.conversation_id = v_conv.id ORDER BY m.id DESC LIMIT 8) h), '[]'::jsonb),
    'categories', coalesce((
      SELECT jsonb_agg(jsonb_build_object('id', sc.id, 'key', sc.key,
                                          'allows_custom', sc.allows_custom) ORDER BY sc.sort_order, sc.key)
      FROM public.service_categories sc WHERE sc.active), '[]'::jsonb));
END $$;

-- ---------------------------------------------------------------------------------------------
-- The goods money, which from here runs only in the app. A shopping errand in Nigeria or Rwanda
-- used to settle its goods at the door; now it prepays an item float, the provider files the
-- receipt, the customer approves it (or the sweep does after a day) and the unspent part goes
-- back (money-flows 3a-3d). Three things stood in the way, and a fourth was untidy:
--
--   * No receipt could be uploaded. The `receipts` insert policy asked `payments` whether the
--     job carries a float as the uploader, and since 20261208120100 a provider reads no payment
--     row (the payer's record, ADR-0040), so the answer was always no. It is asked with definer
--     rights now, and only while there is a float to account for: held, and not yet released.
--   * Nothing tied completion to the receipt once the direct trigger was gone. A float job could
--     be confirmed with none, after which no receipt could be filed, the float could never be
--     released and `recognise_earnings` refused the job every hour for ever. The provider says
--     what the goods cost before saying the job is done, as on a direct job before.
--   * A job confirmed without a receipt before that rule existed had no way back. It may file a
--     first receipt, or ask for a first top-up, while `confirmed`; never a second, because once
--     the customer has confirmed, the figure they were shown stands.
--   * A provider who bought nothing had to attach a photo of nothing. A receipt of zero needs no
--     path, as `record_goods_receipt` allowed.
-- ---------------------------------------------------------------------------------------------
CREATE FUNCTION private.may_upload_float_receipt(p_request_id uuid)
RETURNS boolean
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.jobs j
    JOIN public.payments p ON p.request_id = j.request_id AND p.kind = 'job'
    WHERE j.request_id = p_request_id
      AND p.status = 'held'
      AND p.float_minor > 0
      AND j.item_float_approved_at IS NULL
      AND (j.provider_id = (SELECT auth.uid()) OR j.worker_id = (SELECT auth.uid())));
$$;

DROP POLICY receipts_provider_insert ON storage.objects;
CREATE POLICY receipts_provider_insert ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'receipts'
              AND (SELECT private.may_upload_float_receipt(private.path_request_id(name))));

-- On every path into `completed_by_provider`, like the proofs it sits beside. An open or paid
-- top-up carries its own receipt and settles into the job's either way.
CREATE FUNCTION private.requests_require_float_receipt()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.payments p
             JOIN public.jobs j ON j.request_id = p.request_id
             WHERE p.request_id = NEW.id AND p.kind = 'job' AND p.status = 'held'
               AND p.float_minor > 0 AND j.item_float_spent_minor IS NULL)
     AND NOT EXISTS (SELECT 1 FROM public.float_top_ups t
                     WHERE t.request_id = NEW.id
                       AND t.status IN ('requested', 'approved', 'paid')) THEN
    RAISE EXCEPTION 'ERR_PROOF_REQUIRED' USING ERRCODE = 'P0001', DETAIL = 'float_receipt';
  END IF;
  RETURN NEW;
END $$;

CREATE TRIGGER requests_require_float_receipt BEFORE UPDATE OF status ON public.requests
  FOR EACH ROW
  WHEN (NEW.status = 'completed_by_provider' AND OLD.status IS DISTINCT FROM NEW.status)
  EXECUTE FUNCTION private.requests_require_float_receipt();

-- submit_float_receipt, replaced whole: a first receipt while confirmed or disputed, and none
-- needed for nothing bought. Otherwise the 20261012120000 definition.
CREATE OR REPLACE FUNCTION public.submit_float_receipt(
  p_idempotency_key text, p_request_id uuid, p_spent_minor bigint, p_storage_path text)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_request public.requests%ROWTYPE;
  v_job     public.jobs%ROWTYPE;
  v_payment public.payments%ROWTYPE;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'submit_float_receipt',
    jsonb_build_object('request_id', p_request_id, 'spent_minor', p_spent_minor));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'spent_minor')::bigint;
  END IF;

  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = p_request_id FOR UPDATE;
  -- coalesce: `x NOT IN (a, NULL)` is NULL, not true, and would let anybody through. Assignment
  -- always sets worker_id today, so this was not reachable; it should not depend on that.
  IF NOT FOUND OR v_uid NOT IN (v_job.provider_id, coalesce(v_job.worker_id, v_job.provider_id)) THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_request FROM public.requests r WHERE r.id = p_request_id;
  -- A dispute opened after the goods were bought but before the receipt was filed would
  -- otherwise settle them as nothing bought (resolve_dispute), so a first receipt is taken while
  -- the job is disputed from the work or its completion, as it is while confirmed.
  IF v_request.status NOT IN ('in_progress', 'completed_by_provider')
     AND NOT (v_request.status = 'confirmed' AND v_job.item_float_spent_minor IS NULL)
     AND NOT (v_request.status = 'disputed' AND v_job.item_float_spent_minor IS NULL
              AND EXISTS (SELECT 1 FROM public.disputes d
                          WHERE d.request_id = p_request_id
                            AND d.status IN ('open', 'under_review')
                            AND d.frozen_from IN ('in_progress', 'completed_by_provider',
                                                  'confirmed'))) THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  IF v_job.item_float_approved_at IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
      DETAIL = 'the float has already been released';
  END IF;
  IF EXISTS (SELECT 1 FROM public.float_top_ups t
             WHERE t.request_id = p_request_id AND t.status IN ('requested', 'approved', 'paid')) THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
      DETAIL = 'the receipt is the one the top-up was asked against';
  END IF;

  SELECT * INTO v_payment FROM public.payments p
  WHERE p.request_id = p_request_id AND p.kind = 'job' AND p.status = 'held';
  IF NOT FOUND OR v_payment.float_minor = 0 THEN
    RAISE EXCEPTION 'ERR_NO_ITEM_FLOAT' USING ERRCODE = 'P0001';
  END IF;
  -- Spending more than the customer prepaid is not something a receipt can authorise: that is
  -- request_float_top_up, which the customer has to approve.
  IF p_spent_minor IS NULL OR p_spent_minor < 0 OR p_spent_minor > v_payment.float_minor THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'spent must be between zero and the float that was prepaid';
  END IF;
  -- Nothing bought needs no receipt; anything bought does, under the job's own folder.
  IF (CASE WHEN p_storage_path IS NULL THEN p_spent_minor > 0
           ELSE p_storage_path NOT LIKE (p_request_id::text || '/%') END) THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'the receipt belongs under this job''s own folder';
  END IF;

  UPDATE public.jobs j
  SET item_float_spent_minor = p_spent_minor, item_float_receipt_path = p_storage_path
  WHERE j.request_id = p_request_id;

  PERFORM private.notify(v_request.customer_id, 'job_status',
    'notification.float.receipt.title', 'notification.float.receipt.body',
    jsonb_build_object('request_id', p_request_id, 'spent_minor', p_spent_minor,
                       'float_minor', v_payment.float_minor, 'currency', v_payment.currency),
    '/jobs/' || p_request_id::text);
  PERFORM private.emit_event('payment', p_request_id::text, 'float.receipt_submitted',
    jsonb_build_object('request_id', p_request_id, 'spent_minor', p_spent_minor,
                       'storage_path', p_storage_path));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('spent_minor', p_spent_minor));
  RETURN p_spent_minor;
END $$;

-- request_float_top_up, replaced whole: a first ask while confirmed, as for the receipt.
-- Otherwise the 20261012120000 definition.
CREATE OR REPLACE FUNCTION public.request_float_top_up(
  p_idempotency_key text, p_request_id uuid, p_spent_minor bigint, p_receipt_path text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_job     public.jobs%ROWTYPE;
  v_request public.requests%ROWTYPE;
  v_payment public.payments%ROWTYPE;
  v_max     bigint;
  v_id      uuid;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'request_float_top_up',
    jsonb_build_object('request_id', p_request_id, 'spent_minor', p_spent_minor));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'top_up_id')::uuid;
  END IF;

  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = p_request_id FOR UPDATE;
  IF NOT FOUND OR v_uid NOT IN (v_job.provider_id, coalesce(v_job.worker_id, v_job.provider_id)) THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  SELECT * INTO v_request FROM public.requests r WHERE r.id = p_request_id;
  IF (v_request.status NOT IN ('in_progress', 'completed_by_provider')
      AND NOT (v_request.status = 'confirmed' AND v_job.item_float_spent_minor IS NULL))
     OR v_job.item_float_approved_at IS NOT NULL THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_payment FROM public.payments p
  WHERE p.request_id = p_request_id AND p.kind = 'job' AND p.status = 'held';
  IF NOT FOUND OR v_payment.float_minor = 0 THEN
    RAISE EXCEPTION 'ERR_NO_ITEM_FLOAT' USING ERRCODE = 'P0001';
  END IF;
  IF EXISTS (SELECT 1 FROM public.float_top_ups t WHERE t.request_id = p_request_id) THEN
    RAISE EXCEPTION 'ERR_FLOAT_TOP_UP_EXISTS' USING ERRCODE = 'P0001';
  END IF;
  IF p_spent_minor IS NULL OR p_spent_minor <= v_payment.float_minor THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'a receipt inside the float is filed with submit_float_receipt';
  END IF;
  v_max := private.apply_bps(v_payment.float_minor,
    coalesce(private.remote_config_int('float_top_up_max_bps'), 10000));
  IF p_spent_minor - v_payment.float_minor > v_max THEN
    RAISE EXCEPTION 'ERR_FLOAT_TOP_UP_TOO_LARGE' USING ERRCODE = 'P0001',
      DETAIL = format('at most %s above the float', v_max);
  END IF;
  IF p_receipt_path IS NULL OR p_receipt_path NOT LIKE (p_request_id::text || '/%') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'the receipt belongs under this job''s own folder';
  END IF;

  INSERT INTO public.float_top_ups (request_id, requested_by, float_minor, spent_minor, currency,
                                    receipt_path, respond_by)
  VALUES (p_request_id, v_uid, v_payment.float_minor, p_spent_minor, v_payment.currency,
          p_receipt_path,
          now() + make_interval(hours =>
            coalesce(private.remote_config_int('float_top_up_response_hours'), 24)))
  RETURNING id INTO v_id;

  PERFORM private.notify(v_request.customer_id, 'job_status',
    'notification.float.top_up.requested.title', 'notification.float.top_up.requested.body',
    jsonb_build_object('request_id', p_request_id, 'top_up_id', v_id,
                       'amount_minor', p_spent_minor - v_payment.float_minor,
                       'currency', v_payment.currency),
    '/jobs/' || p_request_id::text);
  PERFORM private.emit_event('payment', p_request_id::text, 'float.top_up_requested',
    jsonb_build_object('request_id', p_request_id, 'top_up_id', v_id,
                       'amount_minor', p_spent_minor - v_payment.float_minor));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('top_up_id', v_id));
  RETURN v_id;
END $$;

REVOKE ALL ON FUNCTION
  private.may_upload_float_receipt(uuid),
  private.requests_require_float_receipt()
  FROM PUBLIC, anon, authenticated;
-- The receipts policy calls it as the uploader, and it answers only for auth.uid().
GRANT EXECUTE ON FUNCTION private.may_upload_float_receipt(uuid) TO authenticated;

-- The customer's day to look at a receipt runs from when it was filed, not only from when the
-- job was completed. A first receipt on a confirmed job is filed after completion, often more
-- than a day after, and the hourly sweep would release it before the customer had seen it; a
-- dispute cannot correct the amount afterwards. Stamped by trigger, so every writer of the
-- receipt counts: submit_float_receipt, a settled or paid top-up, and resolve_dispute.
ALTER TABLE public.jobs ADD COLUMN item_float_submitted_at timestamptz;

CREATE FUNCTION private.jobs_stamp_float_receipt()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  NEW.item_float_submitted_at := now();
  RETURN NEW;
END $$;

CREATE TRIGGER jobs_stamp_float_receipt BEFORE UPDATE OF item_float_spent_minor,
  item_float_receipt_path ON public.jobs
  FOR EACH ROW
  WHEN (NEW.item_float_spent_minor IS NOT NULL
        AND (OLD.item_float_spent_minor IS DISTINCT FROM NEW.item_float_spent_minor
             OR OLD.item_float_receipt_path IS DISTINCT FROM NEW.item_float_receipt_path))
  EXECUTE FUNCTION private.jobs_stamp_float_receipt();

-- auto_approve_float_receipts, replaced whole: the window runs from the later of completion and
-- filing. A receipt filed before this column existed counts from completion, as before.
-- Otherwise the 20260921121300 definition.
CREATE OR REPLACE FUNCTION private.auto_approve_float_receipts(p_limit integer DEFAULT 200)
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_hours integer := coalesce(private.remote_config_int('float_auto_approve_hours'), 24);
  v_count integer := 0;
  v_row   record;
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
    ORDER BY greatest(j.completed_at, coalesce(j.item_float_submitted_at, j.completed_at))
    LIMIT least(greatest(coalesce(p_limit, 200), 1), 1000)
  LOOP
    BEGIN
      PERFORM private.release_item_float(v_row.request_id, NULL);
      v_count := v_count + 1;
    EXCEPTION WHEN OTHERS THEN
      PERFORM private.emit_event('payment', v_row.request_id::text, 'float.auto_release_failed',
        jsonb_build_object('request_id', v_row.request_id,
                           'reason_key', CASE WHEN SQLERRM ~ '^ERR_[A-Z_]+$'
                                              THEN SQLERRM ELSE 'ERR_INTERNAL' END));
    END;
  END LOOP;
  RETURN v_count;
END $$;

REVOKE ALL ON FUNCTION
  private.jobs_stamp_float_receipt(),
  private.auto_approve_float_receipts(integer)
  FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------------------------
-- resolve_dispute, replaced whole: the goods money is settled before the job's price is decided.
-- A dispute on a float job used to leave the float held for ever, so the receipted-goods refusal
-- in cancel_job above would have pointed at a dead end. Otherwise the 20261208120100 definition.
-- ---------------------------------------------------------------------------------------------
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

-- ---------------------------------------------------------------------------------------------
-- What only direct payment used. Triggers before their functions, and country_payment_mode
-- last, once nothing calls it.
-- ---------------------------------------------------------------------------------------------
DROP TRIGGER payments_refuse_direct ON public.payments;
DROP TRIGGER disputes_refuse_direct ON public.disputes;
DROP TRIGGER requests_require_goods_receipt ON public.requests;
DROP FUNCTION private.refuse_payment_when_direct();
DROP FUNCTION private.refuse_dispute_when_direct();
DROP FUNCTION private.requests_require_goods_receipt();

-- cron.unschedule raises for a job it cannot find, and pg_cron is absent on a plain Postgres.
DO $$
DECLARE
  v_job bigint;
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    FOR v_job IN EXECUTE $q$SELECT jobid FROM cron.job WHERE jobname = 'direct-jobs-close'$q$ LOOP
      PERFORM cron.unschedule(v_job);
    END LOOP;
  END IF;
END $$;

DROP FUNCTION private.close_direct_jobs(integer);
DROP FUNCTION public.confirm_hire(text, uuid);
DROP FUNCTION public.record_goods_receipt(text, uuid, bigint, text);
DROP INDEX public.jobs_direct_confirmed;
DROP FUNCTION private.country_payment_mode(char);
