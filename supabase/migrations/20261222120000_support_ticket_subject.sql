-- C1 (fix round 2026-12-22). Both apps send the subject a person typed as `p_category`, and the table
-- took only seven fixed words there, so every ticket was refused with a constraint error the apps
-- could only show as "Something went wrong". The apps, the website and the console all show this
-- column as the ticket's title, so it now holds the subject. Changing the server and not the apps
-- repairs the copies already installed.
--
-- A subject is a person's own words. The daily export and the `ticket.opened` event leave the
-- database and are kept free of those, so both say `other` for anything outside the seven words.

ALTER TABLE public.support_tickets DROP CONSTRAINT support_tickets_category_check;
ALTER TABLE public.support_tickets ADD CONSTRAINT support_tickets_subject_length
  CHECK (length(btrim(category)) BETWEEN 1 AND 120);

-- Replaced whole. Otherwise the 20260921120800 definition.
CREATE OR REPLACE FUNCTION public.open_ticket(
  p_idempotency_key text, p_category text, p_body text, p_request_id uuid DEFAULT NULL)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_claim   jsonb;
  v_id      uuid;
  v_subject text := btrim(coalesce(p_category, ''), E' \t\r\n');
  v_body    text := nullif(btrim(coalesce(p_body, '')), '');
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'open_ticket',
    jsonb_build_object('category', p_category, 'request_id', p_request_id));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'ticket_id')::uuid;
  END IF;

  IF length(v_subject) NOT BETWEEN 1 AND 120 OR v_body IS NULL OR length(v_body) > 4000 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023';
  END IF;
  -- A ticket may name a job, but only one of yours: the request id is what widens a support
  -- agent's reach, so it cannot be a number somebody guessed.
  IF p_request_id IS NOT NULL AND NOT private.is_job_participant(p_request_id) THEN
    RAISE EXCEPTION 'ERR_JOB_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;

  INSERT INTO public.support_tickets (user_id, request_id, category)
  VALUES (v_uid, p_request_id, v_subject)
  RETURNING id INTO v_id;

  INSERT INTO public.ticket_messages (ticket_id, author_id, body) VALUES (v_id, v_uid, v_body);

  PERFORM private.emit_event('support', v_id::text, 'ticket.opened',
    jsonb_build_object('ticket_id', v_id, 'user_id', v_uid,
                       'category', CASE WHEN v_subject IN ('payment', 'job', 'account',
                                                           'verification', 'safety', 'provider')
                                        THEN v_subject ELSE 'other' END,
                       'request_id', p_request_id));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('ticket_id', v_id));
  RETURN v_id;
END $$;

-- The words are written out here again: a function called in a view runs with the rights of whoever
-- reads the view, and the exporter holds none on `private`.
CREATE OR REPLACE VIEW analytics.support_daily AS
SELECT date_trunc('day', t.created_at)::date AS day,
       CASE WHEN t.category IN ('payment', 'job', 'account', 'verification', 'safety', 'provider')
            THEN t.category ELSE 'other' END AS category,
       t.status::text AS status,
       count(*)::bigint AS tickets,
       percentile_cont(0.5) WITHIN GROUP (
         ORDER BY extract(epoch FROM t.resolved_at - t.created_at))::bigint AS median_seconds_to_close
FROM public.support_tickets t
GROUP BY 1, 2, 3;
