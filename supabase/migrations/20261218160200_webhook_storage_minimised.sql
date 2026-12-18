-- Security pass 2026-12-18 (owner's instruction): payment webhooks are stored minimised, refusals
-- are counted, and old events can be dropped once counsel sets a retention period (ADR-0053).
--
-- payments-webhook now stores a verified event as the fields the platform uses plus a sha256 of
-- the raw body, and stores nothing for a refused signature. This rewrites the Flutterwave events
-- already stored the same way, which removes the customer details and card fragments they
-- carried. Nothing reads `payload` after it is written (confirmation re-fetches the transaction
-- from the gateway), and `_stored_sha256` keeps a fingerprint of what each row held.
-- Console events hold only amounts and references. RevenueCat's receiver has always dropped
-- subscriber attributes, the one place an email or a name can appear; what it keeps is opaque ids,
-- products and prices, so those rows are left as they are.
CREATE FUNCTION private.minimised_flutterwave_payload(p_payload jsonb)
RETURNS jsonb
LANGUAGE sql
IMMUTABLE
SET search_path = ''
AS $$
  SELECT jsonb_strip_nulls(jsonb_build_object(
        'event', coalesce(p_payload ->> 'event', p_payload ->> 'event.type'),
        'data', jsonb_strip_nulls(jsonb_build_object(
          'id',        coalesce(p_payload #> '{data,id}', p_payload -> 'id', p_payload #> '{transfer,id}'),
          'tx_ref',    coalesce(p_payload #>> '{data,tx_ref}', p_payload ->> 'txRef'),
          'flw_ref',   coalesce(p_payload #>> '{data,flw_ref}', p_payload ->> 'flwRef'),
          'reference', coalesce(p_payload #>> '{data,reference}', p_payload #>> '{transfer,reference}'),
          'status',    coalesce(p_payload #>> '{data,status}', p_payload ->> 'status',
                                p_payload #>> '{transfer,status}'),
          'amount',    coalesce(p_payload #> '{data,amount}', p_payload -> 'amount',
                                p_payload #> '{transfer,amount}'),
          'currency',  coalesce(p_payload #>> '{data,currency}', p_payload ->> 'currency',
                                p_payload #>> '{transfer,currency}'),
          'app_fee',   coalesce(p_payload #> '{data,app_fee}', p_payload -> 'appfee'),
          'fee',       coalesce(p_payload #> '{data,fee}', p_payload #> '{transfer,fee}'))),
        '_stored_sha256', encode(sha256(convert_to(p_payload::text, 'UTF8')), 'hex'),
        '_minimised', 'ADR-0053'));
$$;
REVOKE ALL ON FUNCTION private.minimised_flutterwave_payload(jsonb) FROM PUBLIC, anon, authenticated;

UPDATE public.webhook_events w
SET payload = private.minimised_flutterwave_payload(w.payload)
WHERE w.gateway = 'flutterwave' AND NOT (w.payload ? '_minimised') AND NOT (w.payload ? '_raw_sha256');

-- A refused signature leaves no row, so it is counted here instead: one row per gateway per
-- quarter hour, which is what an alert needs and all it needs.
CREATE TABLE private.webhook_rejections (
  gateway      text        NOT NULL CHECK (gateway ~ '^[a-z0-9_]{1,40}$'),
  bucket_start timestamptz NOT NULL,
  rejected     integer     NOT NULL CHECK (rejected BETWEEN 1 AND 1000000),
  PRIMARY KEY (gateway, bucket_start)
);
ALTER TABLE private.webhook_rejections ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.webhook_rejections FORCE ROW LEVEL SECURITY;
REVOKE ALL ON private.webhook_rejections FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.gateway_note_invalid_webhook(p_gateway text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF p_gateway IS NULL OR p_gateway !~ '^[a-z0-9_]{1,40}$' THEN
    RETURN;
  END IF;
  INSERT INTO private.webhook_rejections AS r (gateway, bucket_start, rejected)
  VALUES (p_gateway, date_bin('15 minutes', now(), timestamptz '2000-01-01 00:00:00+00'), 1)
  ON CONFLICT (gateway, bucket_start)
  DO UPDATE SET rejected = least(r.rejected + 1, 1000000);
END $$;

REVOKE ALL ON FUNCTION public.gateway_note_invalid_webhook(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.gateway_note_invalid_webhook(text) TO service_role;

-- The database holds the same line for a receiver deployed before this change (the sandbox runs
-- one until its functions are redeployed). A refused signature is counted and not stored, and no
-- outbox event is queued for it; that receiver answers the gateway 200 on a NULL, as it did for a
-- forgery. A Flutterwave body that arrives whole is minimised on the way in, so the old receiver
-- cannot put back what the rewrite above removed.
CREATE OR REPLACE FUNCTION private.ingest_webhook(
  p_gateway text, p_event_id text, p_signature_valid boolean, p_payload jsonb)
RETURNS bigint
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_id bigint;
  v_processed timestamptz;
  v_valid boolean;
  v_payload jsonb := p_payload;
BEGIN
  IF NOT coalesce(p_signature_valid, false) THEN
    PERFORM public.gateway_note_invalid_webhook(p_gateway);
    RETURN NULL;
  END IF;
  IF p_gateway = 'flutterwave' AND p_payload IS NOT NULL
     AND NOT (p_payload ? '_raw_sha256') AND NOT (p_payload ? '_minimised') THEN
    v_payload := private.minimised_flutterwave_payload(p_payload);
  END IF;

  SELECT w.id, w.processed_at, w.signature_valid INTO v_id, v_processed, v_valid
  FROM public.webhook_events w
  WHERE w.gateway = p_gateway AND w.gateway_event_id = p_event_id
  ORDER BY w.received_at
  LIMIT 1;
  IF FOUND THEN
    -- Seen and finished, or a refusal stored before this change: the gateway is retrying.
    IF v_processed IS NOT NULL OR NOT v_valid THEN
      RETURN NULL;
    END IF;
    UPDATE public.webhook_events w SET attempts = w.attempts + 1 WHERE w.id = v_id;
    RETURN v_id;
  END IF;

  INSERT INTO public.webhook_events (gateway, gateway_event_id, signature_valid, payload)
  VALUES (p_gateway, p_event_id, true, v_payload)
  ON CONFLICT DO NOTHING
  RETURNING id INTO v_id;
  RETURN v_id;
END $$;

-- Retention. How long payment webhooks are kept is counsel's decision (OD-73), so nothing is
-- dropped until `webhook_events.retention_months` is set. A partition goes only when its whole
-- month is older than the cutoff, and only once every verified event in it has been processed
-- (one refused at the signature is never processed, so it does not hold the month back).
CREATE FUNCTION private.drop_expired_webhook_partitions()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_months integer := private.remote_config_int('webhook_events.retention_months');
  v_cutoff date;
  v_part   record;
  v_open   boolean;
  v_count  integer := 0;
BEGIN
  IF v_months IS NULL OR v_months < 1 THEN
    RETURN 0;
  END IF;
  v_cutoff := date_trunc('month', now() - make_interval(months => v_months))::date;
  FOR v_part IN
    SELECT c.relname
    FROM pg_catalog.pg_inherits i
    JOIN pg_catalog.pg_class c ON c.oid = i.inhrelid
    WHERE i.inhparent = 'public.webhook_events'::regclass
      AND c.relname ~ '^webhook_events_y[0-9]{4}m[0-9]{2}$'
      AND c.relname < format('webhook_events_y%sm%s',
                             to_char(v_cutoff, 'YYYY'), to_char(v_cutoff, 'MM'))
  LOOP
    EXECUTE format('SELECT EXISTS (SELECT 1 FROM public.%I WHERE processed_at IS NULL AND signature_valid)',
                   v_part.relname) INTO v_open;
    CONTINUE WHEN v_open;
    EXECUTE format('DROP TABLE public.%I', v_part.relname);
    v_count := v_count + 1;
  END LOOP;
  DELETE FROM private.webhook_rejections r WHERE r.bucket_start < now() - interval '90 days';
  IF v_count > 0 THEN
    PERFORM private.audit_write('webhook.retention', 'public.webhook_events', NULL, NULL,
      jsonb_build_object('partitions_dropped', v_count, 'retention_months', v_months), NULL);
  END IF;
  RETURN v_count;
END $$;

REVOKE ALL ON FUNCTION private.drop_expired_webhook_partitions() FROM PUBLIC, anon, authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.schedule('webhook-retention', '29 3 * * *',
      $cron$SELECT private.drop_expired_webhook_partitions()$cron$);
  END IF;
END $$;
