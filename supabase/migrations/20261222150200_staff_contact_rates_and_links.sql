-- Five things the console, an alert and a dispute said and did not hold (fix round 2026-12-22).
--
--   staff_job_contact    B4. The money alarm and RB-02 tell support to ask both sides of a paid job
--                        that stopped moving, and no page had a number to call.
--   commission           B13. An approved commission change moved the figure the console shows;
--                        `start_payment` reads another row, which stayed as it was (ADR-0040).
--   accepted offer       The alert opened the job before its provider may read it. When a provider
--                        accepted the customer's counter-offer, the provider was told, who had just
--                        accepted it, and not the customer, who has to pay.
--   pre-registered SIMs  D13. The Nigerian rule the terms name was only in the development seed.
--   a worker's dispute   V4. Somebody a business sent read "You received ...", the business's money.

-- ---------------------------------------------------------------------------
-- 1. The two phone numbers of a paid job that needs a call
-- ---------------------------------------------------------------------------
-- Modelled on `sos_contact_phone` (20261220170000): the same source, and the audit row written
-- before the number leaves, without the number in it.
CREATE FUNCTION public.staff_job_contact(p_request_id uuid, p_party text)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_person uuid;
  v_status public.job_status;
  v_reason text;
  v_phone  text;
BEGIN
  PERFORM private.require_user();
  IF NOT private.has_admin_role(ARRAY['super_admin', 'support_agent']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF p_request_id IS NULL OR p_party IS NULL OR p_party NOT IN ('customer', 'provider') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;

  SELECT CASE WHEN p_party = 'customer' THEN r.customer_id ELSE j.provider_id END, r.status
  INTO v_person, v_status
  FROM public.requests r JOIN public.jobs j ON j.request_id = r.id
  WHERE r.id = p_request_id;
  -- One answer for a job that is not there and one in another country, as `staff_open_dispute`.
  IF NOT FOUND
     OR NOT private.admin_may_read_request(p_request_id, ARRAY['support_agent']::public.admin_role[])
  THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF private.is_job_participant(p_request_id) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501', DETAIL = 'you are on this job';
  END IF;

  v_reason := CASE
    WHEN private.chargeback_review_open(p_request_id) THEN 'chargeback_review'
    WHEN EXISTS (SELECT 1 FROM private.stalled_paid_jobs(private.stalled_job_hours()) s
                 WHERE s.request_id = p_request_id) THEN 'stalled' END;
  IF v_reason IS NULL THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001',
      DETAIL = 'not a stalled job or one under a chargeback review';
  END IF;

  PERFORM private.audit_write('job.contact_phone_read', 'public.jobs', p_request_id::text, NULL,
    jsonb_build_object('party', p_party, 'subject_id', v_person, 'status', v_status), v_reason);

  SELECT private.open('contact_phone', c.phone_ciphertext, 'contact_phone:' || c.user_id)
  INTO v_phone
  FROM private.contact_phones c WHERE c.user_id = v_person;
  IF v_phone IS NULL THEN
    SELECT private.normalise_phone('+' || ltrim(u.phone, '+')) INTO v_phone
    FROM auth.users u WHERE u.id = v_person AND coalesce(u.phone, '') <> '';
  END IF;
  RETURN v_phone;
END $$;
REVOKE ALL ON FUNCTION public.staff_job_contact(uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.staff_job_contact(uuid, text) TO authenticated;

-- ---------------------------------------------------------------------------
-- 2. An approved commission is the one charged
-- ---------------------------------------------------------------------------
-- Replaced whole. Otherwise the 20261026195000 definition.
CREATE OR REPLACE FUNCTION private.apply_config_change(p_change public.config_changes)
RETURNS void
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_gaps  text[];
  v_user  uuid;
  v_roles public.admin_role[];
  v_scope char(2)[];
BEGIN
  IF p_change.target = 'admin_user' THEN
    v_user := p_change.target_key::uuid;
    IF p_change.proposed ? 'roles' THEN
      v_roles := ARRAY(SELECT jsonb_array_elements_text(p_change.proposed -> 'roles'))
                   ::public.admin_role[];
    END IF;
    IF jsonb_typeof(p_change.proposed -> 'country_scope') = 'array' THEN
      v_scope := ARRAY(SELECT jsonb_array_elements_text(p_change.proposed -> 'country_scope'))
                   ::char(2)[];
    END IF;
    -- An existing row is updated field by field; a new one is inserted. Not one upsert, because
    -- the insert half would be checked for NOT NULL roles even when the row already exists.
    UPDATE public.admin_users a SET
      roles = coalesce(v_roles, a.roles),
      country_scope = CASE WHEN p_change.proposed ? 'country_scope' THEN v_scope
                           ELSE a.country_scope END,
      disabled_at = CASE
        WHEN NOT p_change.proposed ? 'active' THEN a.disabled_at
        WHEN (p_change.proposed ->> 'active')::boolean THEN NULL
        ELSE coalesce(a.disabled_at, now()) END
    WHERE a.user_id = v_user;
    IF NOT FOUND THEN
      INSERT INTO public.admin_users (user_id, roles, country_scope, disabled_at)
      VALUES (v_user, v_roles, v_scope,
              CASE WHEN (p_change.proposed ->> 'active')::boolean IS FALSE THEN now() END);
    END IF;
    -- Disabling is immediate: every admin function re-reads `admin_users`, and the sessions go
    -- too, so a token minted before the change does not outlive it.
    IF (p_change.proposed ->> 'active')::boolean IS FALSE THEN
      DELETE FROM auth.sessions s WHERE s.user_id = v_user;
    END IF;
    RETURN;
  END IF;

  IF p_change.target = 'promo_code' THEN
    INSERT INTO public.promo_codes (id, code, country_code, currency, discount_kind,
                                    discount_value, max_discount_minor, budget_minor, max_uses,
                                    per_user_limit, stacks_with_referral, starts_at, ends_at,
                                    active)
    VALUES (coalesce(nullif(p_change.target_key, 'new')::uuid, gen_random_uuid()),
            p_change.proposed ->> 'code',
            p_change.country_code,
            coalesce((p_change.proposed ->> 'currency')::char(3),
                     (SELECT c.currency_code FROM public.countries c
                      WHERE c.code = p_change.country_code)),
            (p_change.proposed ->> 'discount_kind')::public.discount_kind,
            (p_change.proposed ->> 'discount_value')::bigint,
            (p_change.proposed ->> 'max_discount_minor')::bigint,
            (p_change.proposed ->> 'budget_minor')::bigint,
            (p_change.proposed ->> 'max_uses')::integer,
            coalesce((p_change.proposed ->> 'per_user_limit')::smallint, 1::smallint),
            coalesce((p_change.proposed ->> 'stacks_with_referral')::boolean, false),
            coalesce((p_change.proposed ->> 'starts_at')::timestamptz, now()),
            (p_change.proposed ->> 'ends_at')::timestamptz,
            coalesce((p_change.proposed ->> 'active')::boolean, true))
    ON CONFLICT (id) DO UPDATE SET
      active = coalesce((p_change.proposed ->> 'active')::boolean, promo_codes.active),
      -- Never below what has been spent; the table's CHECK and `spent_minor` have the last word.
      budget_minor = CASE WHEN p_change.proposed ? 'budget_minor'
                          THEN (p_change.proposed ->> 'budget_minor')::bigint
                          ELSE promo_codes.budget_minor END,
      ends_at = CASE WHEN p_change.proposed ? 'ends_at'
                     THEN (p_change.proposed ->> 'ends_at')::timestamptz
                     ELSE promo_codes.ends_at END,
      max_uses = CASE WHEN p_change.proposed ? 'max_uses'
                      THEN (p_change.proposed ->> 'max_uses')::integer
                      ELSE promo_codes.max_uses END,
      max_discount_minor = CASE WHEN p_change.proposed ? 'max_discount_minor'
                                THEN (p_change.proposed ->> 'max_discount_minor')::bigint
                                ELSE promo_codes.max_discount_minor END;
    RETURN;
  END IF;

  IF p_change.target = 'referral_campaign' THEN
    INSERT INTO public.referral_campaigns (id, country_code, name, rate_bps, currency,
                                           budget_minor, starts_at, ends_at, active, created_by)
    VALUES (coalesce(nullif(p_change.target_key, 'new')::uuid, gen_random_uuid()),
            p_change.country_code,
            p_change.proposed ->> 'name',
            (p_change.proposed ->> 'rate_bps')::integer,
            (p_change.proposed ->> 'currency')::char(3),
            (p_change.proposed ->> 'budget_minor')::bigint,
            (p_change.proposed ->> 'starts_at')::timestamptz,
            (p_change.proposed ->> 'ends_at')::timestamptz,
            coalesce((p_change.proposed ->> 'active')::boolean, true),
            p_change.requested_by)
    ON CONFLICT (id) DO UPDATE SET
      name = coalesce(p_change.proposed ->> 'name', referral_campaigns.name),
      rate_bps = coalesce((p_change.proposed ->> 'rate_bps')::integer,
                          referral_campaigns.rate_bps),
      budget_minor = coalesce((p_change.proposed ->> 'budget_minor')::bigint,
                              referral_campaigns.budget_minor),
      ends_at = coalesce((p_change.proposed ->> 'ends_at')::timestamptz,
                         referral_campaigns.ends_at),
      active = coalesce((p_change.proposed ->> 'active')::boolean, referral_campaigns.active);
    RETURN;
  END IF;

  IF p_change.target = 'country' THEN
    IF p_change.proposed ->> 'status' = 'live' THEN
      v_gaps := private.country_pack_gaps(p_change.target_key::char(2));
      IF cardinality(v_gaps) > 0 THEN
        RAISE EXCEPTION 'ERR_COUNTRY_PACK_INCOMPLETE' USING ERRCODE = 'P0001',
          DETAIL = array_to_string(v_gaps, ', ');
      END IF;
    END IF;
    UPDATE public.countries c SET
      status = coalesce((p_change.proposed ->> 'status')::public.country_status, c.status),
      commission_rate_bps = coalesce((p_change.proposed ->> 'commission_rate_bps')::integer,
                                     c.commission_rate_bps),
      referral_rate_bps = coalesce((p_change.proposed ->> 'referral_rate_bps')::integer,
                                   c.referral_rate_bps),
      config = jsonb_build_object(
        'client', coalesce(p_change.proposed -> 'config' -> 'client', c.config -> 'client'),
        'server', coalesce(p_change.proposed -> 'config' -> 'server', c.config -> 'server')),
      version = c.version + 1,
      -- The last signature, not the proposal: this runs inside that reviewer's
      -- review_config_change, the only caller.
      approved_by = auth.uid(),
      approved_at = now()
    WHERE c.code = p_change.target_key::char(2);
    IF NOT FOUND THEN
      RAISE EXCEPTION 'ERR_COUNTRY_NOT_SUPPORTED' USING ERRCODE = 'P0001';
    END IF;
    -- What `start_payment` charges. The country's row is only what the console and the apps show.
    IF p_change.proposed ->> 'commission_rate_bps' IS NOT NULL THEN
      INSERT INTO public.remote_config (key, country_code, value, client_visible)
      VALUES ('commission_rate_bps_' || lower(p_change.target_key), NULL,
              p_change.proposed -> 'commission_rate_bps', false)
      ON CONFLICT (key, country_code) DO UPDATE SET value = excluded.value;
    END IF;

  ELSIF p_change.target = 'feature_flag' THEN
    INSERT INTO public.feature_flags (key, country_code, enabled, rollout_pct, client_visible,
                                      payload)
    VALUES (p_change.target_key, p_change.country_code,
            coalesce((p_change.proposed ->> 'enabled')::boolean, false),
            coalesce((p_change.proposed ->> 'rollout_pct')::smallint, 100::smallint),
            coalesce((p_change.proposed ->> 'client_visible')::boolean, true),
            coalesce(p_change.proposed -> 'payload', '{}'::jsonb))
    ON CONFLICT (key, country_code) DO UPDATE SET
      enabled = coalesce((p_change.proposed ->> 'enabled')::boolean, feature_flags.enabled),
      rollout_pct = coalesce((p_change.proposed ->> 'rollout_pct')::smallint,
                             feature_flags.rollout_pct),
      client_visible = coalesce((p_change.proposed ->> 'client_visible')::boolean,
                                feature_flags.client_visible),
      payload = coalesce(p_change.proposed -> 'payload', feature_flags.payload);

  ELSIF p_change.target = 'remote_config' THEN
    IF NOT (p_change.proposed ? 'value') THEN
      RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
        DETAIL = 'a remote_config change must name a value';
    END IF;
    INSERT INTO public.remote_config (key, country_code, value, client_visible)
    VALUES (p_change.target_key, p_change.country_code,
            p_change.proposed -> 'value',
            coalesce((p_change.proposed ->> 'client_visible')::boolean, false))
    ON CONFLICT (key, country_code) DO UPDATE SET
      value = p_change.proposed -> 'value',
      client_visible = coalesce((p_change.proposed ->> 'client_visible')::boolean,
                                remote_config.client_visible);

  ELSE
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = format('no apply path for target %s', p_change.target);
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- 3. An accepted offer: whoever wrote it is told, and what the notice opens
-- ---------------------------------------------------------------------------
-- Replaced whole. Otherwise the 20261222120130 definition.
CREATE OR REPLACE FUNCTION private.offers_notify()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_customer uuid;
  v_target   uuid;
BEGIN
  SELECT r.customer_id INTO v_customer FROM public.requests r WHERE r.id = NEW.request_id;

  IF TG_OP = 'INSERT' THEN
    -- A new offer goes to the counterparty: the side that did not write it.
    v_target := CASE WHEN NEW.author_side = 'provider' THEN v_customer ELSE NEW.provider_id END;
    PERFORM private.notify(v_target,
      CASE WHEN NEW.round = 1 THEN 'offer_received'::public.notification_kind
           ELSE 'offer_countered'::public.notification_kind END,
      CASE WHEN NEW.round = 1 THEN 'notifOfferReceivedTitle' ELSE 'notifOfferCounteredTitle' END,
      CASE WHEN NEW.round = 1 THEN 'notifOfferReceivedBody' ELSE 'notifOfferCounteredBody' END,
      jsonb_build_object('request_id', NEW.request_id, 'offer_id', NEW.id,
                         'amount_minor', NEW.amount_minor, 'currency', NEW.currency,
                         'round', NEW.round),
      CASE WHEN NEW.author_side = 'provider'
           THEN '/requests/' || NEW.request_id::text || '/offers'
           ELSE '/offers' END);
    RETURN NEW;
  END IF;

  IF NEW.status = 'accepted' AND OLD.status IS DISTINCT FROM NEW.status THEN
    -- Whoever wrote the offer: the other side has just accepted it and knows. A customer whose
    -- counter-offer is accepted has the next step, to pay, and nothing else told them.
    PERFORM private.notify(
      CASE WHEN NEW.author_side = 'customer' THEN v_customer ELSE NEW.provider_id END,
      'offer_accepted', 'notifOfferAcceptedTitle', 'notifOfferAcceptedBody',
      jsonb_build_object('request_id', NEW.request_id, 'offer_id', NEW.id,
                         'amount_minor', NEW.amount_minor, 'currency', NEW.currency),
      -- Not the job: a provider may read that only once the customer has paid (R-05), so it opened
      -- a page that could never load. The alert that the customer has paid opens it.
      CASE WHEN NEW.author_side = 'customer' THEN '/requests/' || NEW.request_id::text
           ELSE '/offers' END);
  ELSIF NEW.status = 'expired' AND OLD.status = 'pending'
        AND NEW.status_reason = 'sibling_accepted' THEN
    -- The losing provider is told plainly, and told nothing about who won or for how much.
    PERFORM private.notify(NEW.provider_id, 'offer_expired',
      'notifOfferLostTitle', 'notifOfferLostBody',
      jsonb_build_object('request_id', NEW.request_id, 'offer_id', NEW.id), NULL);
  END IF;
  RETURN NEW;
END $$;

-- ---------------------------------------------------------------------------
-- 4. Pre-registered SIM cards, Nigeria
-- ---------------------------------------------------------------------------
-- `[A]` until counsel signs the lists (OD-24). The seed's row, word for word.
INSERT INTO public.prohibited_items (country_code, key, kind, match_terms, action) VALUES
  ('NG', 'sim_cards_preregistered', 'item',
   ARRAY['pre-registered sim', 'preregistered sim', 'registered sim card',
         'already registered sim'], 'block')
ON CONFLICT DO NOTHING;

-- ---------------------------------------------------------------------------
-- 5. What a worker reads about a decided dispute
-- ---------------------------------------------------------------------------
-- From 20261219150000, with one change: the amounts are the business's, so a worker it sent reads
-- the decision without them, as they do on the job itself.
CREATE OR REPLACE FUNCTION private.dispute_summary(p_dispute_id uuid, p_role text, p_user uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SET search_path = ''
AS $$
  SELECT jsonb_build_object(
    'id', d.id,
    'request_id', d.request_id,
    'reason_code', d.reason_code,
    'status', d.status,
    'created_at', d.created_at,
    'sla_due_at', d.sla_due_at,
    'currency', coalesce(j.currency, r.currency),
    'my_role', p_role,
    'opened_by_me', d.opened_by = p_user,
    -- Support opened it (a stalled-job review), not either side: neither party opened it.
    'opened_by_staff', private.dispute_party(d.id, d.opened_by) IS NULL,
    'evidence_purged_at', d.evidence_purged_at,
    'outcome', private.dispute_outcome(d.id, p_role)
      - CASE WHEN p_role = 'provider' AND p_user IS DISTINCT FROM j.provider_id
             THEN ARRAY['provider_received_minor', 'refund_on_job_minor'] ELSE '{}'::text[] END)
  FROM public.disputes d
  JOIN public.requests r ON r.id = d.request_id
  LEFT JOIN public.jobs j ON j.request_id = d.request_id
  WHERE d.id = p_dispute_id;
$$;
