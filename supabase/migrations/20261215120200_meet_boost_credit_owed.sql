-- Audit 2026-12-14 M.2: a paid Meet boost stored `not_credited` stayed so for good, and the app was
-- told it had been credited.
--
-- `gateway_meet_boost_purchase_apply` (20261210120000) stores a purchase `not_credited` when
-- RevenueCat's record arrives while the buyer has no Meet profile (`no_profile`, e.g. deleted
-- between paying and the record reaching us) or is a sandbox purchase while
-- `meet.vip.accept_sandbox` is false (`sandbox`). Nothing looked at such a row again. Applying the
-- record a second time (a replayed webhook, the app's `boost_sync`) returned `already_applied`,
-- which `meet-subscription` reports to the app as `credited`; and a profile made again later never
-- got the boost the member had paid real money for.
--
-- An owed purchase is now credited by `private.meet_boost_credit_owed`, oldest first, each queued
-- behind the boost already running, at two moments:
--   * when the buyer's profile becomes `active` (a trigger on `meet_profiles`). Not when it is
--     created: a profile made again starts as a draft nobody can see until its photo is approved,
--     and minutes spent in onboarding would be minutes paid for and lost;
--   * when RevenueCat's record is applied again, which now answers `credited` when that apply
--     credits it and `not_credited` while it still cannot, never `already_applied`.
-- And once, at the end of this migration, for purchases already owed to a profile that is active.
-- A purchase is credited once: its row moves to `credited` under the row lock, and a refund that
-- reaches it first leaves it `refunded`. A sandbox purchase stays owed while sandbox purchases are
-- refused. One credited late is refunded like any other.

CREATE FUNCTION private.meet_boost_credit_owed(
  p_user uuid, p_rc_purchase_id text DEFAULT NULL, p_event_id text DEFAULT NULL)
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_profile  uuid;
  v_purchase public.meet_boost_purchases%ROWTYPE;
  v_start    timestamptz;
  v_boost    public.meet_boosts%ROWTYPE;
  v_credited integer := 0;
BEGIN
  SELECT mp.id INTO v_profile FROM public.meet_profiles mp
  WHERE mp.user_id = p_user AND mp.status = 'active';
  IF v_profile IS NULL THEN
    RETURN 0;
  END IF;
  FOR v_purchase IN
    SELECT * FROM public.meet_boost_purchases p
    WHERE p.user_id = p_user AND p.status = 'not_credited'
      AND (p_rc_purchase_id IS NULL OR p.rc_purchase_id = p_rc_purchase_id)
      AND (p.environment IS DISTINCT FROM 'sandbox'
           OR coalesce((private.remote_config_json('meet.vip.accept_sandbox') #>> '{}')::boolean, true))
    ORDER BY p.created_at, p.id
    FOR UPDATE
  LOOP
    -- The lock `meet_boost` and the first credit take, so no two boosts overlap.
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
        'environment', v_purchase.environment, 'event_id', p_event_id,
        'owed_since', v_purchase.created_at, 'not_credited_reason', v_purchase.not_credited_reason));
    v_credited := v_credited + 1;
  END LOOP;
  RETURN v_credited;
END $$;
REVOKE ALL ON FUNCTION private.meet_boost_credit_owed(uuid, text, text) FROM PUBLIC, anon, authenticated;

CREATE FUNCTION private.meet_profiles_credit_owed_boosts()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  PERFORM private.meet_boost_credit_owed(NEW.user_id);
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION private.meet_profiles_credit_owed_boosts() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER meet_profiles_credit_owed_boosts
  AFTER INSERT OR UPDATE OF status ON public.meet_profiles
  FOR EACH ROW WHEN (NEW.status = 'active')
  EXECUTE FUNCTION private.meet_profiles_credit_owed_boosts();

-- Restated whole from 20261210120000; only the `not_credited` branch of an `owned` record already
-- stored is new. Signature and grants are unchanged.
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
        RETURN CASE WHEN private.meet_boost_credit_owed(v_user, v_pid, p_event_id) > 0
                    THEN 'credited' ELSE 'not_credited' END;
      END IF;
      RETURN 'already_applied';
    END IF;

    SELECT mp.id INTO v_profile FROM public.meet_profiles mp WHERE mp.user_id = v_user;
    IF v_profile IS NULL OR (v_env = 'sandbox' AND NOT coalesce(
         (private.remote_config_json('meet.vip.accept_sandbox') #>> '{}')::boolean, true)) THEN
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

-- Purchases already owed when this runs, whose buyer's profile is active again: no activation is
-- coming for them, so they are credited now.
DO $$
BEGIN
  PERFORM private.meet_boost_credit_owed(o.user_id)
  FROM (SELECT DISTINCT p.user_id FROM public.meet_boost_purchases p
        WHERE p.status = 'not_credited') o;
END $$;
