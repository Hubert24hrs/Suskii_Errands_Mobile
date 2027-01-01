-- How long the person at the place is kept (ADR-0074).
--
-- A customer gives the name and the phone number of somebody else, for one errand. They are needed
-- until the work is done and for the questions that come after it. 90 days after the errand has
-- ended (`requests.onsite_contact_retention_days`) they are deleted, on a business errand as on a
-- personal one. The purchase order and the cost centre stay, they are the business's record.
--
-- An errand has ended when it is settled, closed, cancelled, expired or refunded. While a dispute is
-- open the errand is `disputed`, which is not an end, and the days count from its last step, so
-- they start again when the dispute is over. A draft has not ended: its customer may still post it.

INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('requests.onsite_contact_retention_days', NULL, '90', false)
ON CONFLICT DO NOTHING;

-- Returns how many errands lost their contact. Never sooner than a day and never later than a year,
-- whatever the setting says; 90 days when it holds no number.
CREATE FUNCTION private.purge_onsite_contacts()
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_days  integer := least(greatest(
            private.alarm_threshold('requests.onsite_contact_retention_days', 90), 1), 365);
  v_count integer;
BEGIN
  WITH due AS (
    SELECT d.request_id
    FROM public.request_business_details d
    JOIN public.requests r ON r.id = d.request_id
    WHERE (d.onsite_contact_name IS NOT NULL OR d.onsite_contact_phone IS NOT NULL)
      AND r.status IN ('settled', 'closed', 'cancelled', 'expired', 'refunded')
      -- A job's last step is the last line of its history. An errand cancelled before there was a job
      -- has the time on its row, and one that expired only the row's last change.
      AND CASE WHEN r.status = 'expired' THEN r.updated_at
               ELSE coalesce(greatest(r.cancelled_at,
                                      (SELECT max(e.created_at) FROM public.job_events e
                                       WHERE e.request_id = r.id)), r.updated_at)
          END < now() - make_interval(days => v_days)
  ), gone AS (
    -- The row of a personal errand holds nothing else.
    DELETE FROM public.request_business_details d
    USING due
    WHERE d.request_id = due.request_id AND d.organization_id IS NULL
    RETURNING d.request_id
  ), emptied AS (
    UPDATE public.request_business_details d
    SET onsite_contact_name = NULL, onsite_contact_phone = NULL
    FROM due
    WHERE d.request_id = due.request_id AND d.organization_id IS NOT NULL
    RETURNING d.request_id
  )
  SELECT (SELECT count(*) FROM gone) + (SELECT count(*) FROM emptied) INTO v_count;
  RETURN v_count;
END $$;

REVOKE ALL ON FUNCTION private.purge_onsite_contacts() FROM PUBLIC, anon, authenticated, service_role;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.schedule('onsite-contact-retention', '53 3 * * *',
      $cron$SELECT private.purge_onsite_contacts()$cron$);
  END IF;
END $$;
