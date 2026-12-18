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
UPDATE public.webhook_events w
SET payload = jsonb_strip_nulls(jsonb_build_object(
      'event', coalesce(w.payload ->> 'event', w.payload ->> 'event.type'),
      'data', jsonb_strip_nulls(jsonb_build_object(
        'id',        coalesce(w.payload #> '{data,id}', w.payload -> 'id', w.payload #> '{transfer,id}'),
        'tx_ref',    coalesce(w.payload #>> '{data,tx_ref}', w.payload ->> 'txRef'),
        'flw_ref',   coalesce(w.payload #>> '{data,flw_ref}', w.payload ->> 'flwRef'),
        'reference', coalesce(w.payload #>> '{data,reference}', w.payload #>> '{transfer,reference}'),
        'status',    coalesce(w.payload #>> '{data,status}', w.payload ->> 'status',
                              w.payload #>> '{transfer,status}'),
        'amount',    coalesce(w.payload #> '{data,amount}', w.payload -> 'amount',
                              w.payload #> '{transfer,amount}'),
        'currency',  coalesce(w.payload #>> '{data,currency}', w.payload ->> 'currency',
                              w.payload #>> '{transfer,currency}'),
        'app_fee',   coalesce(w.payload #> '{data,app_fee}', w.payload -> 'appfee'),
        'fee',       coalesce(w.payload #> '{data,fee}', w.payload #> '{transfer,fee}'))),
      '_stored_sha256', encode(sha256(convert_to(w.payload::text, 'UTF8')), 'hex'),
      '_minimised', 'ADR-0053'))
WHERE w.gateway = 'flutterwave' AND NOT (w.payload ? '_minimised');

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
