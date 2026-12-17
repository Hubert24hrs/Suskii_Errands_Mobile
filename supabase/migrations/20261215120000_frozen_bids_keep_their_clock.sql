-- Audit 2026-12-14, finding B.5: a bid frozen by a pick did not stay frozen.
--
-- While the customer negotiates with the provider they picked, every other bid is frozen
-- (20261210190000): the expiry sweep skips it, and releasing the pick gives it a fresh turn. But
-- counter_offer and accept_offer still read the bid's original clock. Once that had run out, a
-- frozen bid that was still `pending` was refused as ERR_OFFER_EXPIRED: the customer could not
-- accept it at its price, which the pick leaves allowed ("accepting any bid still settles it"),
-- and countering it reported an expiry where the pick guard answers ERR_PICK_ACTIVE.
--
-- Both now ask what the sweep asks: an offer's clock counts when nothing is picked or when the
-- offer is in the picked thread. The picked thread's own turn still runs out, and so does any
-- bid while nothing is picked. Nothing else in either function changes; signatures,
-- SECURITY DEFINER, search_path and grants are as before.

-- Latest definition was in 20260918120100_marketplace_offers.sql; only the clock check changes.
CREATE OR REPLACE FUNCTION public.counter_offer(
  p_idempotency_key text,
  p_offer_id uuid,
  p_amount_minor bigint,
  p_message text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_offer   public.offers%ROWTYPE;
  v_thread  public.offer_threads%ROWTYPE;
  v_request public.requests%ROWTYPE;
  v_side    public.user_mode;
  v_ttl     integer;
  v_max     smallint;
  v_round   smallint;
  v_expires timestamptz;
  v_id      uuid;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'counter_offer',
    jsonb_build_object('offer_id', p_offer_id, 'amount_minor', p_amount_minor,
                       'message', p_message));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'offer_id')::uuid;
  END IF;

  SELECT * INTO v_offer FROM public.offers o WHERE o.id = p_offer_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_OFFER_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  -- Lock request, then thread, then offer — the same order in every function here, so
  -- concurrent calls queue instead of deadlocking.
  SELECT * INTO v_request FROM public.requests r WHERE r.id = v_offer.request_id FOR UPDATE;
  SELECT * INTO v_thread FROM public.offer_threads t WHERE t.id = v_offer.thread_id FOR UPDATE;
  SELECT * INTO v_offer FROM public.offers o WHERE o.id = p_offer_id FOR UPDATE;

  -- Who is calling. Anyone else is told the offer does not exist, rather than that it does.
  IF v_uid = v_request.customer_id THEN
    v_side := 'customer'::public.user_mode;
  ELSIF v_uid = v_thread.provider_id THEN
    v_side := 'provider'::public.user_mode;
  ELSE
    RAISE EXCEPTION 'ERR_OFFER_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_side = v_offer.author_side THEN
    RAISE EXCEPTION 'ERR_OFFER_NOT_YOUR_TURN' USING ERRCODE = 'P0001';
  END IF;

  IF v_offer.status <> 'pending' THEN
    RAISE EXCEPTION 'ERR_OFFER_NOT_ACTIVE' USING ERRCODE = 'P0001';
  END IF;
  -- A bid frozen by a pick on another thread is not ageing, as in expire_offers: countering it is
  -- the pick guard's to refuse (ERR_PICK_ACTIVE), and its clock restarts when the pick ends.
  IF v_offer.expires_at <= now()
     AND (v_request.picked_thread_id IS NULL OR v_request.picked_thread_id = v_offer.thread_id) THEN
    RAISE EXCEPTION 'ERR_OFFER_EXPIRED' USING ERRCODE = 'P0001';
  END IF;
  IF v_thread.status <> 'open'
     OR v_request.status NOT IN ('published', 'offers_received', 'negotiating')
     OR (v_request.expires_at IS NOT NULL AND v_request.expires_at <= now()) THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  SELECT sc.offer_ttl_seconds, sc.max_counter_rounds INTO v_ttl, v_max
  FROM public.service_categories sc WHERE sc.id = v_request.category_id;
  IF v_thread.round_count >= v_max THEN
    RAISE EXCEPTION 'ERR_OFFER_ROUNDS_EXHAUSTED' USING ERRCODE = 'P0001';
  END IF;

  PERFORM private.offer_guardrail_check(v_request.country_code, v_request.category_id,
                                        p_amount_minor);

  UPDATE public.offers o SET status = 'countered', status_changed_at = now()
  WHERE o.id = p_offer_id;

  v_round := v_thread.round_count + 1;
  -- The counterparty needs time to answer, so the offer TTL restarts. The request TTL does not:
  -- a slow negotiation must not keep a stale request alive for ever.
  v_expires := now() + make_interval(secs => v_ttl);
  INSERT INTO public.offers (thread_id, request_id, provider_id, author_side, amount_minor,
                             currency, message, round, expires_at, supersedes_offer_id)
  VALUES (v_thread.id, v_request.id, v_thread.provider_id, v_side, p_amount_minor,
          v_request.currency, p_message, v_round, v_expires, p_offer_id)
  RETURNING id INTO v_id;
  UPDATE public.offer_threads t SET round_count = v_round WHERE t.id = v_thread.id;

  IF v_request.status <> 'negotiating' THEN
    UPDATE public.requests r SET status = 'negotiating', version = r.version + 1
    WHERE r.id = v_request.id;
  END IF;

  PERFORM private.emit_event('request', v_request.id::text, 'offer.countered',
    jsonb_build_object('offer_id', v_id, 'supersedes_offer_id', p_offer_id,
                       'thread_id', v_thread.id, 'provider_id', v_thread.provider_id,
                       'author_side', v_side, 'amount_minor', p_amount_minor,
                       'currency', v_request.currency, 'round', v_round,
                       'expires_at', v_expires));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('offer_id', v_id));
  RETURN v_id;
END $$;

-- Latest definition was in 20260918120200_providers_and_matching.sql; only the clock check
-- changes.
CREATE OR REPLACE FUNCTION public.accept_offer(p_idempotency_key text, p_offer_id uuid)
RETURNS public.job_status
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_offer   public.offers%ROWTYPE;
  v_thread  public.offer_threads%ROWTYPE;
  v_request public.requests%ROWTYPE;
  v_side    public.user_mode;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'accept_offer',
    jsonb_build_object('offer_id', p_offer_id));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'status')::public.job_status;
  END IF;

  SELECT * INTO v_offer FROM public.offers o WHERE o.id = p_offer_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'ERR_OFFER_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  SELECT * INTO v_request FROM public.requests r WHERE r.id = v_offer.request_id FOR UPDATE;
  SELECT * INTO v_thread FROM public.offer_threads t WHERE t.id = v_offer.thread_id FOR UPDATE;
  SELECT * INTO v_offer FROM public.offers o WHERE o.id = p_offer_id FOR UPDATE;

  IF v_uid = v_request.customer_id THEN
    v_side := 'customer'::public.user_mode;
  ELSIF v_uid = v_thread.provider_id THEN
    v_side := 'provider'::public.user_mode;
  ELSE
    RAISE EXCEPTION 'ERR_OFFER_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_side = v_offer.author_side THEN
    RAISE EXCEPTION 'ERR_OFFER_NOT_YOUR_TURN' USING ERRCODE = 'P0001';
  END IF;

  -- The offer's own state first: a caller who lost the race is told "this offer is no longer
  -- live", which the apps turn into "another provider was just selected" (S-10 finding 3),
  -- rather than a transition error about a request they may not be able to see.
  IF v_offer.status <> 'pending' THEN
    RAISE EXCEPTION 'ERR_OFFER_NOT_ACTIVE' USING ERRCODE = 'P0001';
  END IF;
  -- A bid frozen by a pick on another thread is not ageing, as in expire_offers, and accepting
  -- any bid still settles the request: the clock counts only with no pick, or for the pick.
  IF v_offer.expires_at <= now()
     AND (v_request.picked_thread_id IS NULL OR v_request.picked_thread_id = v_offer.thread_id) THEN
    RAISE EXCEPTION 'ERR_OFFER_EXPIRED' USING ERRCODE = 'P0001';
  END IF;
  IF v_request.status NOT IN ('published', 'offers_received', 'negotiating') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  -- The provider must still be eligible at the moment of acceptance, not only when they offered:
  -- a suspension between the two is exactly the case this catches.
  PERFORM private.require_active_provider(v_thread.provider_id);

  UPDATE public.offers o SET status = 'accepted', status_changed_at = now()
  WHERE o.id = p_offer_id;

  -- Every other live offer on this request loses, in this transaction.
  WITH lost AS (
    UPDATE public.offers o
    SET status = 'expired', status_reason = 'sibling_accepted', status_changed_at = now()
    WHERE o.request_id = v_request.id AND o.status = 'pending' AND o.id <> p_offer_id
    RETURNING o.id, o.provider_id
  )
  INSERT INTO private.outbox (aggregate, aggregate_id, event_type, payload)
  SELECT 'request', v_request.id::text, 'offer.expired',
         jsonb_build_object('offer_id', l.id, 'provider_id', l.provider_id,
                            'reason', 'sibling_accepted')
  FROM lost l;

  UPDATE public.offer_threads t SET status = 'closed' WHERE t.request_id = v_request.id;
  UPDATE public.requests r
  SET status = 'agreed', expires_at = NULL, version = r.version + 1
  WHERE r.id = v_request.id;

  -- One event per acceptance: payment, notifications and analytics all hang off it, so a double
  -- fire would double-charge (S-10 invariant 3).
  PERFORM private.emit_event('request', v_request.id::text, 'offer.accepted',
    jsonb_build_object('offer_id', p_offer_id, 'thread_id', v_thread.id,
                       'provider_id', v_thread.provider_id, 'customer_id', v_request.customer_id,
                       'amount_minor', v_offer.amount_minor, 'currency', v_offer.currency,
                       'accepted_by', v_side));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('status', 'agreed', 'offer_id', p_offer_id));
  RETURN 'agreed'::public.job_status;
END $$;
