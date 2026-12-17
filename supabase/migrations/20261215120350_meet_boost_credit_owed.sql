-- Audit 2026-12-14 M.2: a paid Meet boost stored `not_credited` stayed so for good, and the app was
-- told it had been credited.
--
-- `gateway_meet_boost_purchase_apply` stores a purchase `not_credited` when RevenueCat's record
-- arrives while the buyer has no Meet profile (`no_profile`, e.g. deleted between paying and the
-- record reaching us) or it is a store test purchase this environment refuses (`sandbox`). Nothing
-- looked at such a row again. Applying the record a second time (a replayed webhook, the app's
-- `boost_sync`) answered `already_applied`, which `meet-subscription` reports to the app as
-- `credited`, and a profile made again never got the boost its owner had paid for.
--
-- An owed purchase is now credited once a boost on the buyer's profile would be seen: the profile
-- is `active`, discoverable, not paused and not held (the discovery pool's own test), and Meet's
-- access check passes. Credited earlier, during onboarding or a pause, its minutes would run out
-- on a profile nobody is shown. It queues behind any boost already running, like every boost, and
-- is credited at most once: the row moves to `credited` under its row lock, and a refund that
-- reaches it first leaves it `refunded`. Two paths:
--   * `meet-owed-boosts`, every minute, credits whatever has become creditable: purchases owed
--     before this shipped, a member who came back, a store test purchase once its environment
--     accepts them. It runs in its own transaction and takes every lock without waiting, so it
--     cannot deadlock a member's request or a webhook; a purchase somebody else holds waits for
--     the next run.
--   * RevenueCat's record applied again credits the purchase there and then when it can, and the
--     answer says what is true: `credited`, or `not_credited` while it still cannot be.
-- Nothing is credited inside the transaction that makes a profile visible. That transaction holds
-- the profile's row lock and often the audit chain's, and crediting there deadlocks against a
-- purchase landing in the same instant.
--
-- Sorts after 20261215120300 (audit M.3), which restates the same gateway function: the
-- restatement below starts from that one and reads the sandbox switch through its helper.

-- The one reader of `meet.vip.accept_sandbox`, exactly as 20261215120300 defines it: only a JSON
-- `true` opts in. Restated so that this migration also stands on its own.
CREATE OR REPLACE FUNCTION private.meet_accepts_sandbox()
RETURNS boolean
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT coalesce(private.remote_config_json('meet.vip.accept_sandbox') = 'true'::jsonb, false);
$$;
REVOKE ALL ON FUNCTION private.meet_accepts_sandbox() FROM PUBLIC;

CREATE INDEX meet_boost_purchases_owed ON public.meet_boost_purchases (created_at)
  WHERE status = 'not_credited';

-- The buyer's profile when a boost on it would be seen now; NULL otherwise.
CREATE FUNCTION private.meet_boost_owed_profile(p_user uuid)
RETURNS uuid
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT mp.id FROM public.meet_profiles mp
  WHERE mp.user_id = p_user
    AND mp.status = 'active' AND mp.discoverable AND mp.paused_at IS NULL AND mp.hold_reason IS NULL
    AND private.meet_access_refusal(p_user, 'meet.v5', false) IS NULL;
$$;
REVOKE ALL ON FUNCTION private.meet_boost_owed_profile(uuid) FROM PUBLIC, anon, authenticated;

-- A review database may hold this fix's first draft (as 20261215120200, never shipped): a trigger
-- on `meet_profiles` that credited inside the activation, and a crediting function with the same
-- argument types as the one below. Neither may survive, or every activation calls the wrong one.
DROP TRIGGER IF EXISTS meet_profiles_credit_owed_boosts ON public.meet_profiles;
DROP FUNCTION IF EXISTS private.meet_profiles_credit_owed_boosts();
DROP FUNCTION IF EXISTS private.meet_boost_credit_owed(uuid, text, text);

-- Credits one owed purchase now. The caller holds the purchase's row lock. False when it is not
-- owed, or cannot be credited yet.
CREATE FUNCTION private.meet_boost_credit_owed(p_purchase_id uuid, p_source text,
                                               p_event_id text DEFAULT NULL)
RETURNS boolean
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_purchase public.meet_boost_purchases%ROWTYPE;
  v_profile  uuid;
  v_start    timestamptz;
  v_boost    public.meet_boosts%ROWTYPE;
BEGIN
  SELECT * INTO v_purchase FROM public.meet_boost_purchases p WHERE p.id = p_purchase_id FOR UPDATE;
  IF v_purchase.status IS DISTINCT FROM 'not_credited'
     OR (v_purchase.environment = 'sandbox' AND NOT private.meet_accepts_sandbox()) THEN
    RETURN false;
  END IF;
  v_profile := private.meet_boost_owed_profile(v_purchase.user_id);
  IF v_profile IS NULL THEN
    RETURN false;
  END IF;
  -- The lock `meet_boost` and the gateway take, so no two boosts overlap.
  PERFORM pg_advisory_xact_lock(hashtextextended('meet_boost:' || v_profile::text, 0));
  SELECT greatest(now(), coalesce(max(b.ends_at), now())) INTO v_start
  FROM public.meet_boosts b WHERE b.profile_id = v_profile AND b.ends_at > now();
  INSERT INTO public.meet_boosts (profile_id, source, starts_at, ends_at)
  VALUES (v_profile, 'purchase', v_start, v_start + make_interval(mins => v_purchase.minutes))
  RETURNING * INTO v_boost;
  UPDATE public.meet_boost_purchases p
     SET status = 'credited', not_credited_reason = NULL, boost_id = v_boost.id,
         last_event_id = coalesce(left(p_event_id, 200), p.last_event_id)
   WHERE p.id = v_purchase.id;
  PERFORM private.audit_write('meet_boost_purchase.credited', 'meet_boost_purchases',
    v_purchase.id::text, jsonb_build_object('minutes', v_purchase.minutes,
      'environment', v_purchase.environment, 'event_id', p_event_id, 'source', p_source,
      'owed_since', v_purchase.created_at, 'not_credited_reason', v_purchase.not_credited_reason));
  RETURN true;
END $$;
REVOKE ALL ON FUNCTION private.meet_boost_credit_owed(uuid, text, text) FROM PUBLIC, anon, authenticated;

-- `meet-owed-boosts`: owed purchases whose buyer can be seen again, oldest first. Each lock is
-- tried rather than waited for (the purchase, the profile the boost's foreign key locks, the boost
-- queue and `audit_write`'s chain lock), so the sweep never waits while it holds one.
CREATE FUNCTION private.meet_credit_owed_boosts()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_owed     record;
  v_credited integer := 0;
BEGIN
  FOR v_owed IN
    SELECT p.id, private.meet_boost_owed_profile(p.user_id) AS profile_id
    FROM public.meet_boost_purchases p
    WHERE p.status = 'not_credited'
      AND (p.environment IS DISTINCT FROM 'sandbox' OR private.meet_accepts_sandbox())
      AND private.meet_boost_owed_profile(p.user_id) IS NOT NULL
    ORDER BY p.created_at, p.id
    LIMIT 100
    FOR UPDATE SKIP LOCKED
  LOOP
    BEGIN
      PERFORM 1 FROM public.meet_profiles mp WHERE mp.id = v_owed.profile_id FOR KEY SHARE NOWAIT;
      IF NOT FOUND
         OR NOT pg_try_advisory_xact_lock(hashtextextended('meet_boost:' || v_owed.profile_id::text, 0))
         OR NOT pg_try_advisory_xact_lock(hashtextextended('audit.log', 0)) THEN
        RAISE lock_not_available;
      END IF;
      IF private.meet_boost_credit_owed(v_owed.id, 'sweep') THEN
        v_credited := v_credited + 1;
      END IF;
    EXCEPTION WHEN lock_not_available THEN
      -- Rolling back to here releases what this purchase took; the next run tries again.
      NULL;
    END;
  END LOOP;
  RETURN v_credited;
END $$;
REVOKE ALL ON FUNCTION private.meet_credit_owed_boosts() FROM PUBLIC, anon, authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.schedule('meet-owed-boosts', '* * * * *',
      $cron$SELECT private.meet_credit_owed_boosts()$cron$);
  END IF;
END $$;

-- gateway_meet_boost_purchase_apply (20261215120300), restated whole: an `owned` record of a purchase
-- stored `not_credited` credits it when it can and says which, never `already_applied`.
CREATE OR REPLACE FUNCTION public.gateway_meet_boost_purchase_apply(
  p_customer_ref text, p_purchase jsonb, p_event_id text DEFAULT NULL)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_user     uuid := public.gateway_meet_customer(p_customer_ref);
  v_pid      text;
  v_tx       text;
  v_store    text;
  v_product  text;
  v_status   text;
  v_env      text;
  v_minutes  integer;
  v_qty      integer;
  v_bought   timestamptz;
  v_row      public.meet_boost_purchases%ROWTYPE;
  v_profile  uuid;
  v_boost    public.meet_boosts%ROWTYPE;
  v_start    timestamptz;
  v_outcome  text;
BEGIN
  IF v_user IS NULL THEN
    RETURN 'unknown_customer';
  END IF;
  IF p_purchase IS NULL OR jsonb_typeof(p_purchase) <> 'object' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = 'P0001';
  END IF;
  v_pid := p_purchase ->> 'id';
  v_tx := p_purchase ->> 'store_purchase_identifier';
  v_store := lower(p_purchase ->> 'store');
  v_product := p_purchase ->> 'product_id';
  v_status := p_purchase ->> 'status';
  IF v_pid IS NULL OR v_pid !~ '^[\x21-\x7e]{1,255}$'
     OR v_tx IS NULL OR v_tx !~ '^[\x21-\x7e]{1,255}$'
     OR v_store IS NULL OR v_store !~ '^[a-z_]{1,40}$' THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = 'P0001';
  END IF;
  -- The Edge Function matched the owner already; this is the second lock on the same door.
  IF p_customer_ref IS DISTINCT FROM p_purchase ->> 'customer_id'
     AND p_customer_ref IS DISTINCT FROM p_purchase ->> 'original_customer_id' THEN
    RETURN 'not_owner';
  END IF;
  v_minutes := private.meet_boost_product_minutes(v_product);
  IF v_minutes IS NULL THEN
    RETURN 'not_a_boost';
  END IF;
  IF v_status IS NULL OR v_status NOT IN ('owned', 'refunded') THEN
    RETURN 'unknown_status';
  END IF;
  v_qty := CASE WHEN p_purchase ->> 'quantity' ~ '^[0-9]{1,2}$'
                THEN least(10, greatest(1, (p_purchase ->> 'quantity')::integer)) ELSE 1 END;
  v_env := CASE WHEN lower(p_purchase ->> 'environment') IN ('production', 'sandbox')
                THEN lower(p_purchase ->> 'environment') END;
  v_bought := CASE WHEN p_purchase ->> 'purchased_at' ~ '^[0-9]{10,15}$'
                   THEN to_timestamp((p_purchase ->> 'purchased_at')::numeric / 1000) END;

  PERFORM pg_advisory_xact_lock(hashtextextended('meet_boost_purchase:' || v_pid, 0));
  SELECT * INTO v_row FROM public.meet_boost_purchases p WHERE p.rc_purchase_id = v_pid FOR UPDATE;

  IF v_row.id IS NOT NULL AND v_row.user_id <> v_user THEN
    PERFORM private.audit_write('meet_boost_purchase.owner_mismatch', 'meet_boost_purchases',
      v_row.id::text, jsonb_build_object('event_id', p_event_id));
    RETURN 'owner_mismatch';
  END IF;
  IF v_row.id IS NULL AND EXISTS (SELECT 1 FROM public.meet_boost_purchases p
                                  WHERE p.store = v_store AND p.store_transaction_id = v_tx) THEN
    RETURN 'duplicate_transaction';
  END IF;

  IF v_status = 'owned' THEN
    IF v_row.id IS NOT NULL THEN
      IF v_row.status = 'refunded' THEN
        -- A reversed refund (App Store only) is recorded, not re-granted: support decides.
        PERFORM private.audit_write('meet_boost_purchase.refund_reversed', 'meet_boost_purchases',
          v_row.id::text, jsonb_build_object('event_id', p_event_id));
      ELSIF v_row.status = 'not_credited' THEN
        RETURN CASE WHEN private.meet_boost_credit_owed(v_row.id, 'replay', p_event_id)
                    THEN 'credited' ELSE 'not_credited' END;
      END IF;
      RETURN 'already_applied';
    END IF;

    SELECT mp.id INTO v_profile FROM public.meet_profiles mp WHERE mp.user_id = v_user;
    IF v_profile IS NULL OR (v_env = 'sandbox' AND NOT private.meet_accepts_sandbox()) THEN
      INSERT INTO public.meet_boost_purchases (user_id, rc_purchase_id, store, store_transaction_id,
        product_id, minutes, environment, purchased_at, status, not_credited_reason, last_event_id)
      VALUES (v_user, v_pid, v_store, v_tx, left(v_product, 255), v_minutes * v_qty, v_env, v_bought,
              'not_credited', CASE WHEN v_profile IS NULL THEN 'no_profile' ELSE 'sandbox' END,
              left(p_event_id, 200))
      RETURNING * INTO v_row;
      PERFORM private.audit_write('meet_boost_purchase.not_credited', 'meet_boost_purchases',
        v_row.id::text, jsonb_build_object('reason', v_row.not_credited_reason, 'event_id', p_event_id));
      RETURN 'not_credited';
    END IF;

    -- The same lock `meet_boost` takes, so a free boost and a paid one never overlap.
    PERFORM pg_advisory_xact_lock(hashtextextended('meet_boost:' || v_profile::text, 0));
    SELECT greatest(now(), coalesce(max(b.ends_at), now())) INTO v_start
    FROM public.meet_boosts b WHERE b.profile_id = v_profile AND b.ends_at > now();
    INSERT INTO public.meet_boosts (profile_id, source, starts_at, ends_at)
    VALUES (v_profile, 'purchase', v_start, v_start + make_interval(mins => v_minutes * v_qty))
    RETURNING * INTO v_boost;
    INSERT INTO public.meet_boost_purchases (user_id, rc_purchase_id, store, store_transaction_id,
      product_id, minutes, environment, purchased_at, status, boost_id, last_event_id)
    VALUES (v_user, v_pid, v_store, v_tx, left(v_product, 255), v_minutes * v_qty, v_env, v_bought,
            'credited', v_boost.id, left(p_event_id, 200))
    RETURNING * INTO v_row;
    PERFORM private.audit_write('meet_boost_purchase.credited', 'meet_boost_purchases', v_row.id::text,
      jsonb_build_object('minutes', v_row.minutes, 'environment', v_env, 'event_id', p_event_id));
    RETURN 'credited';
  END IF;

  -- Refunded.
  IF v_row.id IS NULL THEN
    INSERT INTO public.meet_boost_purchases (user_id, rc_purchase_id, store, store_transaction_id,
      product_id, minutes, environment, purchased_at, status, refund_outcome, refunded_at,
      last_event_id)
    VALUES (v_user, v_pid, v_store, v_tx, left(v_product, 255), v_minutes * v_qty, v_env, v_bought,
            'refunded', 'before_credit', now(), left(p_event_id, 200))
    RETURNING * INTO v_row;
    v_outcome := 'before_credit';
  ELSIF v_row.status = 'refunded' THEN
    RETURN 'already_applied';
  ELSE
    SELECT * INTO v_boost FROM public.meet_boosts b WHERE b.id = v_row.boost_id FOR UPDATE;
    IF v_boost.id IS NULL THEN
      v_outcome := 'unused';
    ELSIF v_boost.starts_at >= now() THEN
      DELETE FROM public.meet_boosts b WHERE b.id = v_boost.id;
      v_outcome := 'unused';
    ELSIF v_boost.ends_at > now() THEN
      UPDATE public.meet_boosts b SET ends_at = now() WHERE b.id = v_boost.id;
      v_outcome := 'ended_early';
    ELSE
      v_outcome := 'after_use';
    END IF;
    UPDATE public.meet_boost_purchases p
       SET status = 'refunded', refund_outcome = v_outcome, refunded_at = now(),
           not_credited_reason = NULL, last_event_id = coalesce(left(p_event_id, 200), p.last_event_id)
     WHERE p.id = v_row.id;
  END IF;
  PERFORM private.audit_write('meet_boost_purchase.refunded', 'meet_boost_purchases', v_row.id::text,
    jsonb_build_object('outcome', v_outcome, 'event_id', p_event_id));
  RETURN 'refunded';
END $$;
REVOKE ALL ON FUNCTION public.gateway_meet_boost_purchase_apply(text, jsonb, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.gateway_meet_boost_purchase_apply(text, jsonb, text) TO service_role;
