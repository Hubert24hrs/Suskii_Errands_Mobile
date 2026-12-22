-- C6 (fix round 2026-12-22). A scheduled errand that cannot be published told its customer every
-- minute, for ever. The sweep runs every minute, and nothing on the refused draft changed, so the
-- next run found it again and sent another alert.
--
-- The draft now carries when and why it was refused, and its customer is told once for each version
-- of it. The mark goes when they edit the draft, which is a new version, and when it is published,
-- by hand or by the sweep. The time they chose is never touched.
--
-- Until that time the sweep goes on trying without a word, because the cause can go away with no
-- edit: the country opens again, the customer is verified. After it the draft is left alone and stays
-- with them, because posting an errand for an hour that has gone helps nobody. Something that failed
-- on our side, a deadlock for one, is told to nobody while there is still time.

ALTER TABLE public.requests
  ADD COLUMN schedule_failed_at     timestamptz,
  ADD COLUMN schedule_failed_reason text,
  ADD CONSTRAINT requests_schedule_failure_whole
    CHECK ((schedule_failed_at IS NULL) = (schedule_failed_reason IS NULL));
COMMENT ON COLUMN public.requests.schedule_failed_at IS
  'When the scheduled errand could not be published. Cleared by an edit and by publishing.';
COMMENT ON COLUMN public.requests.schedule_failed_reason IS
  'The error code publish_request would have raised, for the screen to explain.';

CREATE FUNCTION private.requests_clear_schedule_failure()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  -- Every column a customer may update on a draft. Values are compared, because a form saved again
  -- unchanged is not a new version.
  IF NEW.status IS DISTINCT FROM OLD.status
     OR NEW.description IS DISTINCT FROM OLD.description
     OR NEW.urgency IS DISTINCT FROM OLD.urgency
     OR NEW.pickup_label IS DISTINCT FROM OLD.pickup_label
     OR NEW.pickup_landmark_note IS DISTINCT FROM OLD.pickup_landmark_note
     OR NEW.destination_label IS DISTINCT FROM OLD.destination_label
     OR NEW.destination_landmark_note IS DISTINCT FROM OLD.destination_landmark_note
     OR NEW.scheduled_at IS DISTINCT FROM OLD.scheduled_at
     OR NEW.preferred_price_minor IS DISTINCT FROM OLD.preferred_price_minor
     OR NEW.item_float_minor IS DISTINCT FROM OLD.item_float_minor
     OR NEW.declared_value_minor IS DISTINCT FROM OLD.declared_value_minor THEN
    NEW.schedule_failed_at := NULL;
    NEW.schedule_failed_reason := NULL;
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION private.requests_clear_schedule_failure() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER requests_clear_schedule_failure BEFORE UPDATE ON public.requests
  FOR EACH ROW
  WHEN (OLD.schedule_failed_at IS NOT NULL)
  EXECUTE FUNCTION private.requests_clear_schedule_failure();

-- Replaced whole. Otherwise the 20260921120700 definition.
CREATE OR REPLACE FUNCTION private.publish_scheduled_requests()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_lead  integer := coalesce(private.remote_config_int('scheduled_publish_lead_minutes'), 60);
  v_count integer := 0;
  v_row   record;
  v_err   text;
BEGIN
  FOR v_row IN
    SELECT r.id, r.customer_id, r.scheduled_at, r.schedule_failed_at, r.schedule_failed_reason
    FROM public.requests r
    WHERE r.status = 'draft'
      AND r.scheduled_at IS NOT NULL
      AND r.scheduled_at - make_interval(mins => v_lead) <= now()
      AND (r.schedule_failed_at IS NULL OR r.scheduled_at > now())
    -- Refused ones last, or a run full of them would hold back the new.
    ORDER BY (r.schedule_failed_at IS NOT NULL), r.scheduled_at
    LIMIT 500
    -- Held until this run commits, so the mark lands on the version that was tried. A draft its
    -- customer is editing or publishing at this moment waits for the next run.
    FOR UPDATE OF r SKIP LOCKED
  LOOP
    BEGIN
      PERFORM private.do_publish_request(v_row.id);
      v_count := v_count + 1;
    EXCEPTION WHEN OTHERS THEN
      -- Only our own error codes are handed back. A raw PostgreSQL message would describe the
      -- schema to whoever booked the errand.
      v_err := CASE WHEN SQLERRM ~ '^ERR_[A-Z_]+$' THEN SQLERRM ELSE 'ERR_INTERNAL' END;
      CONTINUE WHEN v_err = 'ERR_INTERNAL' AND v_row.scheduled_at > now();
      CONTINUE WHEN v_err = v_row.schedule_failed_reason;

      UPDATE public.requests r
      SET schedule_failed_at = now(), schedule_failed_reason = v_err
      WHERE r.id = v_row.id;
      -- A new reason for the same version: the draft says it, and nobody is told twice.
      CONTINUE WHEN v_row.schedule_failed_at IS NOT NULL;

      PERFORM private.notify(v_row.customer_id, 'system',
        'notification.request.scheduled_failed.title',
        'notification.request.scheduled_failed.body',
        jsonb_build_object('request_id', v_row.id, 'reason_key', v_err,
                           'scheduled_at', v_row.scheduled_at),
        '/requests/' || v_row.id::text);
      PERFORM private.emit_event('request', v_row.id::text, 'request.scheduled_publish_failed',
        jsonb_build_object('request_id', v_row.id, 'reason_key', v_err));
    END;
  END LOOP;
  RETURN v_count;
END $$;
