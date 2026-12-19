-- =============================================================================================
-- Dispute evidence (ADR-0058, owner's request of 2026-12-19): each side of a dispute uploads its
-- photos to a private bucket of its own, inside an evidence window, and an officer can ask either
-- side for more. Who sees what was decided by the owner on 2026-12-19: each side sees its own
-- evidence and only a count of the other side's; dispute officers in scope see both.
--
-- Nothing in this file moves money.
-- =============================================================================================

INSERT INTO public.remote_config (key, country_code, value, client_visible) VALUES
  ('dispute.evidence_hours', NULL, '48', false),
  ('dispute.info_request_hours', NULL, '24', false),
  ('dispute.evidence_max_files', NULL, '10', false)
ON CONFLICT DO NOTHING;

-- Bounded, so a typo in remote config cannot close every window or open one for a year.
CREATE FUNCTION private.dispute_evidence_hours()
RETURNS integer
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT least(greatest(private.alarm_threshold('dispute.evidence_hours', 48), 1), 168);
$$;

CREATE FUNCTION private.dispute_info_request_hours()
RETURNS integer
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT least(greatest(private.alarm_threshold('dispute.info_request_hours', 24), 1), 168);
$$;

CREATE FUNCTION private.dispute_evidence_max_files()
RETURNS integer
LANGUAGE sql STABLE
SET search_path = ''
AS $$
  SELECT least(greatest(private.alarm_threshold('dispute.evidence_max_files', 10), 1), 50);
$$;

REVOKE ALL ON FUNCTION private.dispute_evidence_hours(), private.dispute_info_request_hours(),
  private.dispute_evidence_max_files() FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------------------------
-- The evidence window, one per side. Participants can read these like every other column of
-- `disputes` (its grant is table-level), which is fine for a deadline and is why nothing
-- staff-only is ever added to this table: that lives in `dispute_notes`.
-- ---------------------------------------------------------------------------------------------
ALTER TABLE public.disputes
  ADD COLUMN customer_evidence_due_at timestamptz,
  ADD COLUMN provider_evidence_due_at timestamptz,
  ADD COLUMN customer_reminded_at     timestamptz,
  ADD COLUMN provider_reminded_at     timestamptz,
  -- When retention erased the evidence (20261219150400). Here rather than there so the parties'
  -- summary below can return it: an empty evidence list then says why.
  ADD COLUMN evidence_purged_at       timestamptz;

-- A trigger rather than an edit to `open_dispute` and `staff_open_dispute`: every way a dispute
-- comes into being gets a window, including any added later.
CREATE FUNCTION private.dispute_evidence_windows()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  NEW.customer_evidence_due_at := coalesce(NEW.customer_evidence_due_at,
    coalesce(NEW.created_at, now()) + make_interval(hours => private.dispute_evidence_hours()));
  NEW.provider_evidence_due_at := coalesce(NEW.provider_evidence_due_at,
    coalesce(NEW.created_at, now()) + make_interval(hours => private.dispute_evidence_hours()));
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION private.dispute_evidence_windows() FROM PUBLIC, anon, authenticated;
CREATE TRIGGER disputes_evidence_windows BEFORE INSERT ON public.disputes
  FOR EACH ROW EXECUTE FUNCTION private.dispute_evidence_windows();

-- Disputes already open had no way to upload anything, so both sides get a whole window now.
UPDATE public.disputes d
SET customer_evidence_due_at = now() + make_interval(hours => private.dispute_evidence_hours()),
    provider_evidence_due_at = now() + make_interval(hours => private.dispute_evidence_hours())
WHERE d.status IN ('open', 'under_review');

-- Which side of a dispute somebody is on. A worker on the job is on the provider's side.
CREATE FUNCTION private.dispute_party(p_dispute_id uuid, p_user uuid)
RETURNS text
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT CASE WHEN p_user IS NULL THEN NULL
              WHEN r.customer_id = p_user THEN 'customer'
              WHEN j.provider_id = p_user OR j.worker_id = p_user THEN 'provider' END
  FROM public.disputes d
  JOIN public.requests r ON r.id = d.request_id
  LEFT JOIN public.jobs j ON j.request_id = d.request_id
  WHERE d.id = p_dispute_id;
$$;
REVOKE ALL ON FUNCTION private.dispute_party(uuid, uuid) FROM PUBLIC, anon, authenticated;

-- The caller's side, for policies.
CREATE FUNCTION private.my_dispute_party(p_dispute_id uuid)
RETURNS text
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT private.dispute_party(p_dispute_id, (SELECT auth.uid()));
$$;

-- A dispute officer in the dispute's country, or a super admin, who was not on the job. The same
-- rule as `resolve_dispute`: nobody judges, or reads the case file of, a job they were on.
CREATE FUNCTION private.dispute_officer_may_read(p_dispute_id uuid)
RETURNS boolean
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT coalesce((SELECT private.dispute_scope(d.request_id)
                          AND NOT private.is_job_participant(d.request_id)
                   FROM public.disputes d WHERE d.id = p_dispute_id), false);
$$;

-- ---------------------------------------------------------------------------------------------
-- An officer's request for more, addressed to one side. Reopening that side's window is the
-- point of it; the message is what the party reads.
-- ---------------------------------------------------------------------------------------------
CREATE TABLE public.dispute_info_requests (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  dispute_id   uuid NOT NULL REFERENCES public.disputes (id) ON DELETE CASCADE,
  party        text NOT NULL CHECK (party IN ('customer', 'provider')),
  message      text NOT NULL CHECK (length(message) BETWEEN 1 AND 1000),
  requested_by uuid REFERENCES auth.users (id),
  due_at       timestamptz NOT NULL,
  created_at   timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX dispute_info_requests_dispute
  ON public.dispute_info_requests (dispute_id, created_at DESC);

ALTER TABLE public.dispute_info_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.dispute_info_requests FORCE ROW LEVEL SECURITY;
REVOKE ALL ON public.dispute_info_requests FROM anon, authenticated;
GRANT SELECT ON public.dispute_info_requests TO authenticated;
GRANT ALL ON public.dispute_info_requests TO service_role;
CREATE POLICY dispute_info_requests_read ON public.dispute_info_requests FOR SELECT
  TO authenticated
  USING ((SELECT private.my_dispute_party(dispute_info_requests.dispute_id))
           = dispute_info_requests.party
         OR (SELECT private.dispute_officer_may_read(dispute_info_requests.dispute_id)));

-- ---------------------------------------------------------------------------------------------
-- The bucket. Its own, rather than `chat-media` or `job-proofs`, because both of those are read
-- by the other participant and evidence must not be.
-- ---------------------------------------------------------------------------------------------
INSERT INTO storage.buckets (id, name, public)
VALUES ('dispute-evidence', 'dispute-evidence', false)
ON CONFLICT (id) DO NOTHING;

-- No HEIC: neither metadata stripper handles it, so its location would survive, and the console's
-- browsers cannot render it. The apps convert to JPEG first.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM information_schema.columns
             WHERE table_schema = 'storage' AND table_name = 'buckets'
               AND column_name = 'file_size_limit') THEN
    UPDATE storage.buckets SET file_size_limit = 10 * 1024 * 1024 WHERE id = 'dispute-evidence';
  END IF;
  IF EXISTS (SELECT 1 FROM information_schema.columns
             WHERE table_schema = 'storage' AND table_name = 'buckets'
               AND column_name = 'allowed_mime_types') THEN
    UPDATE storage.buckets
    SET allowed_mime_types = ARRAY['image/jpeg', 'image/png', 'image/webp']
    WHERE id = 'dispute-evidence';
  END IF;
END $$;

-- `<dispute_id>/<uid>/<client uuid>.<jpg|jpeg|png|webp>`, into the caller's own folder, on a
-- dispute they are a side of, while it is open and their window is, under a per-person cap.
CREATE FUNCTION private.may_upload_dispute_evidence(p_name text)
RETURNS boolean
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := auth.uid();
  v_dispute public.disputes%ROWTYPE;
  v_party   text;
  v_due     timestamptz;
BEGIN
  IF v_uid IS NULL OR p_name IS NULL OR private.path_request_id(p_name) IS NULL
     OR p_name !~ ('^[0-9a-f-]{36}/' || v_uid::text || '/[A-Za-z0-9-]{1,64}\.(jpg|jpeg|png|webp)$')
  THEN
    RETURN false;
  END IF;
  -- The first segment is the dispute here; `path_request_id` only reads a uuid off the front.
  SELECT * INTO v_dispute FROM public.disputes d WHERE d.id = private.path_request_id(p_name);
  IF NOT FOUND OR v_dispute.status NOT IN ('open', 'under_review') THEN
    RETURN false;
  END IF;
  v_party := private.dispute_party(v_dispute.id, v_uid);
  v_due := CASE v_party WHEN 'customer' THEN v_dispute.customer_evidence_due_at
                        WHEN 'provider' THEN v_dispute.provider_evidence_due_at END;
  IF v_due IS NULL OR v_due <= now() THEN
    RETURN false;
  END IF;
  -- The limit is the side's filed photos, the number `submit_dispute_evidence` enforces and
  -- `photo_slots_left` reports, so an upload whose filing failed does not take a slot. Unfiled
  -- objects cannot be deleted by a client, so they get a ceiling of their own: twice the limit per
  -- person, which leaves room for retries and still bounds what one account can store.
  RETURN (SELECT count(*) FROM public.dispute_evidence e
          WHERE e.dispute_id = v_dispute.id AND e.storage_path IS NOT NULL
            AND private.dispute_party(v_dispute.id, e.submitted_by) = v_party)
           < private.dispute_evidence_max_files()
     AND (SELECT count(*) FROM storage.objects o
          WHERE o.bucket_id = 'dispute-evidence'
            AND o.name LIKE v_dispute.id::text || '/' || v_uid::text || '/%')
           < 2 * private.dispute_evidence_max_files();
END $$;

CREATE FUNCTION private.may_read_dispute_evidence(p_name text)
RETURNS boolean
LANGUAGE sql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT CASE WHEN private.path_request_id(p_name) IS NULL THEN false
              ELSE private.dispute_officer_may_read(private.path_request_id(p_name)) END;
$$;

REVOKE ALL ON FUNCTION private.my_dispute_party(uuid), private.dispute_officer_may_read(uuid),
  private.may_upload_dispute_evidence(text), private.may_read_dispute_evidence(text)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.my_dispute_party(uuid), private.dispute_officer_may_read(uuid),
  private.may_upload_dispute_evidence(text), private.may_read_dispute_evidence(text)
  TO authenticated;

CREATE POLICY dispute_evidence_bucket_insert ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'dispute-evidence'
              AND private.may_upload_dispute_evidence(name));

-- The uploader reads their own folder; the other side never does. No UPDATE or DELETE policy:
-- what was filed stays as it was filed until retention removes it.
CREATE POLICY dispute_evidence_bucket_read ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'dispute-evidence'
         AND (split_part(name, '/', 2) = (SELECT auth.uid())::text
              OR private.may_read_dispute_evidence(name)));

-- The rows follow the files, by the same rule: a party reads only what they filed, and the other
-- side's rows are read only by a dispute officer in scope (or a super admin) who was not on the
-- job. A provider who is also a dispute officer is a party first, and the other side's notes are
-- evidence too. Restated from 20260922120700, which let any officer or support agent in scope
-- read every row; support no longer does (owner, 2026-12-19: only the admin sees both sides).
DROP POLICY dispute_evidence_read ON public.dispute_evidence;
CREATE POLICY dispute_evidence_read ON public.dispute_evidence FOR SELECT TO authenticated
  USING (submitted_by = (SELECT auth.uid())
         OR (SELECT private.dispute_officer_may_read(dispute_evidence.dispute_id)));

-- ---------------------------------------------------------------------------------------------
-- submit_dispute_evidence, replaced whole. Latest before this:
-- 20261218160000_staff_scope_and_admin_sessions.sql. The signature is unchanged.
--
-- A side of the dispute files inside its window, and a file only from its own folder of
-- `dispute-evidence`. Staff keep the old rule: they point at what the job already holds.
-- ---------------------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.submit_dispute_evidence(
  p_idempotency_key text, p_dispute_id uuid, p_kind public.evidence_kind,
  p_storage_path text DEFAULT NULL, p_reference jsonb DEFAULT '{}'::jsonb,
  p_note text DEFAULT NULL)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_claim    jsonb;
  v_dispute  public.disputes%ROWTYPE;
  v_note     text := nullif(btrim(coalesce(p_note, '')), '');
  v_party    text;
  v_due      timestamptz;
  v_id       uuid;
  v_customer uuid;
  v_job      public.jobs%ROWTYPE;
  v_other    uuid;
BEGIN
  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'submit_dispute_evidence',
    jsonb_build_object('dispute_id', p_dispute_id, 'kind', p_kind));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'evidence_id')::uuid;
  END IF;

  -- Locked: the caps below count rows, and two uploads finishing together must not both see nine.
  SELECT * INTO v_dispute FROM public.disputes d WHERE d.id = p_dispute_id FOR UPDATE;
  IF NOT FOUND OR NOT (private.is_job_participant(v_dispute.request_id)
                       OR (private.has_admin_role(
                             ARRAY['super_admin', 'dispute_officer']::public.admin_role[])
                           AND private.dispute_scope(v_dispute.request_id))) THEN
    RAISE EXCEPTION 'ERR_DISPUTE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF v_dispute.status NOT IN ('open', 'under_review') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;
  IF p_storage_path IS NULL AND v_note IS NULL
     AND coalesce(p_reference, '{}'::jsonb) = '{}'::jsonb THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'evidence has to be something';
  END IF;

  v_party := private.dispute_party(p_dispute_id, v_uid);
  IF v_party IS NOT NULL THEN
    v_due := CASE v_party WHEN 'customer' THEN v_dispute.customer_evidence_due_at
                          ELSE v_dispute.provider_evidence_due_at END;
    IF v_due IS NULL OR v_due <= now() THEN
      RAISE EXCEPTION 'ERR_EVIDENCE_WINDOW_CLOSED' USING ERRCODE = 'P0001';
    END IF;
    IF p_kind IN ('photo', 'receipt') AND p_storage_path IS NULL THEN
      RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
        DETAIL = 'a photo needs its file';
    END IF;
    IF p_storage_path IS NOT NULL THEN
      IF p_kind NOT IN ('photo', 'receipt')
         OR p_storage_path !~ ('^' || p_dispute_id::text || '/' || v_uid::text
                               || '/[A-Za-z0-9-]{1,64}\.(jpg|jpeg|png|webp)$') THEN
        RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
          DETAIL = 'a file is a photo in your own folder of this dispute';
      END IF;
      -- Where Storage recorded an owner it has to be the caller; the folder already says so.
      IF NOT EXISTS (SELECT 1 FROM storage.objects o
                     WHERE o.bucket_id = 'dispute-evidence' AND o.name = p_storage_path
                       AND coalesce(o.owner_id, o.owner::text, v_uid::text) = v_uid::text) THEN
        RAISE EXCEPTION 'ERR_EVIDENCE_NOT_UPLOADED' USING ERRCODE = 'P0001';
      END IF;
      -- The same file filed twice under two keys is one piece of evidence.
      SELECT e.id INTO v_id FROM public.dispute_evidence e
      WHERE e.dispute_id = p_dispute_id AND e.storage_path = p_storage_path;
      IF FOUND THEN
        PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
          jsonb_build_object('evidence_id', v_id));
        RETURN v_id;
      END IF;
      IF (SELECT count(*) FROM public.dispute_evidence e
          WHERE e.dispute_id = p_dispute_id AND e.storage_path IS NOT NULL
            AND private.dispute_party(p_dispute_id, e.submitted_by) = v_party)
         >= private.dispute_evidence_max_files() THEN
        RAISE EXCEPTION 'ERR_EVIDENCE_LIMIT_REACHED' USING ERRCODE = 'P0001',
          DETAIL = 'files';
      END IF;
    END IF;
    -- Notes and references have no file, so no storage cost, but a side still cannot bury the
    -- officer in them.
    IF (SELECT count(*) FROM public.dispute_evidence e
        WHERE e.dispute_id = p_dispute_id
          AND private.dispute_party(p_dispute_id, e.submitted_by) = v_party)
       >= 5 * private.dispute_evidence_max_files() THEN
      RAISE EXCEPTION 'ERR_EVIDENCE_LIMIT_REACHED' USING ERRCODE = 'P0001',
        DETAIL = 'items';
    END IF;
  ELSIF p_storage_path IS NOT NULL
        AND p_storage_path NOT LIKE (v_dispute.request_id::text || '/%') THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'evidence lives under this job''s own folder';
  END IF;

  INSERT INTO public.dispute_evidence (dispute_id, kind, storage_path, reference, note,
                                       submitted_by)
  VALUES (p_dispute_id, p_kind, p_storage_path, coalesce(p_reference, '{}'::jsonb), v_note, v_uid)
  RETURNING id INTO v_id;

  -- The other side is told that something was added, never what; the officer is told too. At
  -- most once an hour per person submitting, so ten photos are one notice.
  IF v_party IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM public.dispute_evidence e
                     WHERE e.dispute_id = p_dispute_id AND e.submitted_by = v_uid
                       AND e.id <> v_id AND e.created_at > now() - interval '1 hour') THEN
    SELECT r.customer_id INTO v_customer FROM public.requests r WHERE r.id = v_dispute.request_id;
    SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = v_dispute.request_id;
    FOR v_other IN
      SELECT DISTINCT u FROM unnest(CASE v_party WHEN 'customer'
                                      THEN ARRAY[v_job.provider_id, v_job.worker_id]
                                      ELSE ARRAY[v_customer] END) AS t(u)
      WHERE u IS NOT NULL
    LOOP
      PERFORM private.notify(v_other, 'system',
        'notification.dispute.evidence_added.title', 'notification.dispute.evidence_added.body',
        jsonb_build_object('dispute_id', p_dispute_id, 'request_id', v_dispute.request_id),
        '/disputes/' || p_dispute_id::text);
    END LOOP;
    IF v_dispute.assigned_officer_id IS NOT NULL THEN
      PERFORM private.notify(v_dispute.assigned_officer_id, 'system',
        'notification.dispute.evidence_added_staff.title',
        'notification.dispute.evidence_added_staff.body',
        jsonb_build_object('dispute_id', p_dispute_id, 'party', v_party), NULL);
    END IF;
  END IF;

  PERFORM private.emit_event('dispute', p_dispute_id::text, 'dispute.evidence_submitted',
    jsonb_build_object('dispute_id', p_dispute_id, 'evidence_id', v_id, 'kind', p_kind,
                       'party', coalesce(v_party, 'staff'), 'by', v_uid));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('evidence_id', v_id));
  RETURN v_id;
END $$;

-- ---------------------------------------------------------------------------------------------
-- request_dispute_info: an officer asks one side for more, which reopens or extends that side's
-- window and never shortens it. The message goes to the party; the audit row does not carry it.
-- ---------------------------------------------------------------------------------------------
CREATE FUNCTION public.request_dispute_info(
  p_idempotency_key text, p_dispute_id uuid, p_party text, p_message text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := private.require_user();
  v_claim    jsonb;
  v_message  text := btrim(coalesce(p_message, ''));
  v_dispute  public.disputes%ROWTYPE;
  v_due      timestamptz;
  v_id       uuid;
  v_customer uuid;
  v_job      public.jobs%ROWTYPE;
  v_user     uuid;
BEGIN
  IF NOT private.has_admin_role(ARRAY['super_admin', 'dispute_officer']::public.admin_role[]) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501';
  END IF;
  IF p_party IS NULL OR p_party NOT IN ('customer', 'provider')
     OR length(v_message) NOT BETWEEN 1 AND 1000 THEN
    RAISE EXCEPTION 'ERR_INVALID_ARGUMENT' USING ERRCODE = '22023',
      DETAIL = 'name the customer or the provider and say what is needed';
  END IF;

  v_claim := private.idempotency_claim(v_uid, p_idempotency_key, 'request_dispute_info',
    jsonb_build_object('dispute_id', p_dispute_id, 'party', p_party));
  IF v_claim IS NOT NULL THEN
    RETURN (v_claim ->> 'info_request_id')::uuid;
  END IF;

  SELECT * INTO v_dispute FROM public.disputes d WHERE d.id = p_dispute_id FOR UPDATE;
  IF NOT FOUND OR NOT private.dispute_scope(v_dispute.request_id) THEN
    RAISE EXCEPTION 'ERR_DISPUTE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  IF private.is_job_participant(v_dispute.request_id) THEN
    RAISE EXCEPTION 'ERR_PERMISSION_DENIED' USING ERRCODE = '42501',
      DETAIL = 'you were on this job';
  END IF;
  IF v_dispute.status NOT IN ('open', 'under_review') THEN
    RAISE EXCEPTION 'ERR_ILLEGAL_TRANSITION' USING ERRCODE = 'P0001';
  END IF;

  v_due := now() + make_interval(hours => private.dispute_info_request_hours());
  -- The request is its own reminder, so the reminder sweep leaves this window alone.
  IF p_party = 'customer' THEN
    UPDATE public.disputes d
    SET customer_evidence_due_at = greatest(coalesce(d.customer_evidence_due_at, v_due), v_due),
        customer_reminded_at = now()
    WHERE d.id = p_dispute_id
    RETURNING d.customer_evidence_due_at INTO v_due;
  ELSE
    UPDATE public.disputes d
    SET provider_evidence_due_at = greatest(coalesce(d.provider_evidence_due_at, v_due), v_due),
        provider_reminded_at = now()
    WHERE d.id = p_dispute_id
    RETURNING d.provider_evidence_due_at INTO v_due;
  END IF;

  INSERT INTO public.dispute_info_requests (dispute_id, party, message, requested_by, due_at)
  VALUES (p_dispute_id, p_party, v_message, v_uid, v_due)
  RETURNING id INTO v_id;

  SELECT r.customer_id INTO v_customer FROM public.requests r WHERE r.id = v_dispute.request_id;
  SELECT * INTO v_job FROM public.jobs j WHERE j.request_id = v_dispute.request_id;
  FOR v_user IN
    SELECT DISTINCT u FROM unnest(CASE p_party WHEN 'customer' THEN ARRAY[v_customer]
                                    ELSE ARRAY[v_job.provider_id, v_job.worker_id] END) AS t(u)
    WHERE u IS NOT NULL
  LOOP
    PERFORM private.notify(v_user, 'job_status',
      'notification.dispute.info_requested.title', 'notification.dispute.info_requested.body',
      jsonb_build_object('dispute_id', p_dispute_id, 'request_id', v_dispute.request_id,
                         'due_at', v_due),
      '/disputes/' || p_dispute_id::text);
  END LOOP;

  PERFORM private.audit_write('dispute.info_requested', 'public.disputes', p_dispute_id::text,
    NULL, jsonb_build_object('party', p_party, 'due_at', v_due, 'info_request_id', v_id), NULL);
  PERFORM private.emit_event('dispute', p_dispute_id::text, 'dispute.info_requested',
    jsonb_build_object('dispute_id', p_dispute_id, 'info_request_id', v_id, 'party', p_party,
                       'due_at', v_due, 'by', v_uid));
  PERFORM private.idempotency_complete(v_uid, p_idempotency_key,
    jsonb_build_object('info_request_id', v_id));
  RETURN v_id;
END $$;
REVOKE ALL ON FUNCTION public.request_dispute_info(text, uuid, text, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.request_dispute_info(text, uuid, text, text) TO authenticated;

-- ---------------------------------------------------------------------------------------------
-- The reminder: once per side, when its window has a day or less left and it has filed nothing.
-- The `*_reminded_at` columns are the record, not the outbox, which is pruned.
-- ---------------------------------------------------------------------------------------------
CREATE FUNCTION private.remind_dispute_evidence(p_limit integer DEFAULT 200)
RETURNS integer
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_count integer := 0;
  v_row   record;
  v_user  uuid;
BEGIN
  FOR v_row IN
    SELECT d.id, d.request_id, s.party, s.due_at
    FROM public.disputes d
    CROSS JOIN LATERAL (VALUES
      ('customer', d.customer_evidence_due_at, d.customer_reminded_at),
      ('provider', d.provider_evidence_due_at, d.provider_reminded_at))
      AS s(party, due_at, reminded_at)
    WHERE d.status IN ('open', 'under_review')
      AND d.created_at < now() - interval '1 hour'
      AND s.reminded_at IS NULL
      AND s.due_at > now() AND s.due_at <= now() + interval '24 hours'
      AND NOT EXISTS (SELECT 1 FROM public.dispute_evidence e
                      WHERE e.dispute_id = d.id
                        AND private.dispute_party(d.id, e.submitted_by) = s.party)
    ORDER BY s.due_at
    LIMIT least(greatest(coalesce(p_limit, 200), 1), 1000)
  LOOP
    IF v_row.party = 'customer' THEN
      UPDATE public.disputes d SET customer_reminded_at = now() WHERE d.id = v_row.id;
    ELSE
      UPDATE public.disputes d SET provider_reminded_at = now() WHERE d.id = v_row.id;
    END IF;
    FOR v_user IN
      SELECT DISTINCT u FROM public.requests r
      LEFT JOIN public.jobs j ON j.request_id = r.id
      CROSS JOIN LATERAL unnest(CASE v_row.party WHEN 'customer' THEN ARRAY[r.customer_id]
                                  ELSE ARRAY[j.provider_id, j.worker_id] END) AS t(u)
      WHERE r.id = v_row.request_id AND u IS NOT NULL
    LOOP
      PERFORM private.notify(v_user, 'system',
        'notification.dispute.evidence_reminder.title',
        'notification.dispute.evidence_reminder.body',
        jsonb_build_object('dispute_id', v_row.id, 'request_id', v_row.request_id,
                           'due_at', v_row.due_at),
        '/disputes/' || v_row.id::text);
    END LOOP;
    v_count := v_count + 1;
  END LOOP;
  RETURN v_count;
END $$;
REVOKE ALL ON FUNCTION private.remind_dispute_evidence(integer) FROM PUBLIC, anon, authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.schedule('dispute-evidence-reminders', '17 * * * *',
      $cron$SELECT private.remind_dispute_evidence()$cron$);
  END IF;
END $$;

-- ---------------------------------------------------------------------------------------------
-- What the parties read: a summary per dispute, the outcome in each side's own terms, and the
-- page for one dispute. Read from the ledger posting the decision made, so a screen never
-- computes money; keys meant for the other side are absent, not null.
-- ---------------------------------------------------------------------------------------------
CREATE FUNCTION private.dispute_outcome(p_dispute_id uuid, p_role text)
RETURNS jsonb
LANGUAGE plpgsql STABLE
SET search_path = ''
AS $$
DECLARE
  v_dispute  public.disputes%ROWTYPE;
  v_tx       bigint;
  v_back     bigint;
  v_received bigint;
  v_out      jsonb;
BEGIN
  SELECT * INTO v_dispute FROM public.disputes d WHERE d.id = p_dispute_id;
  IF NOT FOUND OR v_dispute.status <> 'resolved' THEN
    RETURN NULL;
  END IF;
  v_out := jsonb_build_object(
    'resolution_key', v_dispute.resolution_key,
    'party_reason', v_dispute.resolution_note,
    'fault', v_dispute.fault,
    'resolved_at', v_dispute.resolved_at,
    'refund_on_job_minor', v_dispute.refund_minor);
  -- A chargeback closes a dispute without a decision of ours, so there is no posting to read.
  SELECT t.id INTO v_tx FROM ledger.transactions t
  WHERE t.kind = 'refund' AND t.idempotency_key = 'dispute:' || p_dispute_id::text;

  IF p_role = 'customer' THEN
    IF v_tx IS NOT NULL THEN
      SELECT coalesce(-sum(e.amount_minor), 0)::bigint INTO v_back
      FROM ledger.entries e JOIN ledger.accounts a ON a.id = e.account_id
      WHERE e.transaction_id = v_tx AND a.owner_kind = 'platform'
        AND a.account_type = 'refunds_payable';
    END IF;
    v_out := v_out || jsonb_build_object(
      'customer_returned_minor', v_back,
      'service_charge_returned_minor',
        CASE WHEN v_back IS NOT NULL
             THEN greatest(v_back - coalesce(v_dispute.refund_minor, 0), 0) END);
  ELSIF p_role = 'provider' THEN
    IF v_tx IS NOT NULL THEN
      SELECT coalesce(-sum(e.amount_minor), 0)::bigint INTO v_received
      FROM ledger.entries e
      JOIN ledger.accounts a ON a.id = e.account_id
      JOIN public.jobs j ON j.request_id = v_dispute.request_id
      WHERE e.transaction_id = v_tx AND a.owner_kind = 'user' AND a.owner_id = j.provider_id
        AND a.account_type = 'provider_earnings';
    ELSIF v_dispute.resolution_key = 'charged_back' THEN
      v_received := 0;
    END IF;
    v_out := v_out || jsonb_build_object('provider_received_minor', v_received);
  END IF;
  RETURN v_out;
END $$;

CREATE FUNCTION private.dispute_summary(p_dispute_id uuid, p_role text, p_user uuid)
RETURNS jsonb
LANGUAGE sql STABLE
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
    'outcome', private.dispute_outcome(d.id, p_role))
  FROM public.disputes d
  JOIN public.requests r ON r.id = d.request_id
  LEFT JOIN public.jobs j ON j.request_id = d.request_id
  WHERE d.id = p_dispute_id;
$$;

REVOKE ALL ON FUNCTION private.dispute_outcome(uuid, text),
  private.dispute_summary(uuid, text, uuid) FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.my_disputes(p_limit integer DEFAULT 50)
RETURNS jsonb
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := private.require_user();
BEGIN
  RETURN coalesce((
    SELECT jsonb_agg(private.dispute_summary(m.id, m.role, v_uid)
                     ORDER BY m.created_at DESC, m.id)
    FROM (
      SELECT x.id, x.created_at, x.role
      FROM (SELECT d.id, d.created_at, 'customer'::text AS role
            FROM public.disputes d JOIN public.requests r ON r.id = d.request_id
            WHERE r.customer_id = v_uid
            UNION
            SELECT d.id, d.created_at, 'provider'::text
            FROM public.disputes d JOIN public.jobs j ON j.request_id = d.request_id
            WHERE j.provider_id = v_uid OR j.worker_id = v_uid) x
      ORDER BY x.created_at DESC, x.id
      LIMIT least(greatest(coalesce(p_limit, 50), 1), 200)) m), '[]'::jsonb);
END $$;
REVOKE ALL ON FUNCTION public.my_disputes(integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.my_disputes(integer) TO authenticated;

CREATE FUNCTION public.get_my_dispute(p_dispute_id uuid)
RETURNS jsonb
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid     uuid := private.require_user();
  v_dispute public.disputes%ROWTYPE;
  v_role    text;
  v_other   text;
  v_due     timestamptz;
  v_open    boolean;
BEGIN
  SELECT * INTO v_dispute FROM public.disputes d WHERE d.id = p_dispute_id;
  IF FOUND THEN
    v_role := private.dispute_party(p_dispute_id, v_uid);
  END IF;
  -- An officer asking here gets the same answer as a stranger: this is the parties' page.
  IF v_role IS NULL THEN
    RAISE EXCEPTION 'ERR_DISPUTE_NOT_FOUND' USING ERRCODE = 'P0001';
  END IF;
  v_other := CASE v_role WHEN 'customer' THEN 'provider' ELSE 'customer' END;
  v_due := CASE v_role WHEN 'customer' THEN v_dispute.customer_evidence_due_at
                       ELSE v_dispute.provider_evidence_due_at END;
  v_open := v_dispute.status IN ('open', 'under_review') AND v_due IS NOT NULL AND v_due > now();

  RETURN private.dispute_summary(p_dispute_id, v_role, v_uid) || jsonb_build_object(
    'description', v_dispute.description,
    'evidence_due_at', CASE WHEN v_open THEN v_due END,
    'can_submit_evidence', v_open,
    'can_withdraw', v_dispute.opened_by = v_uid AND v_dispute.status = 'open',
    'photo_slots_left', greatest(private.dispute_evidence_max_files()
      - (SELECT count(*) FROM public.dispute_evidence e
         WHERE e.dispute_id = p_dispute_id AND e.storage_path IS NOT NULL
           AND private.dispute_party(p_dispute_id, e.submitted_by) = v_role), 0),
    'my_evidence', coalesce((
      SELECT jsonb_agg(jsonb_build_object('id', e.id, 'kind', e.kind,
                                          'storage_path', e.storage_path, 'note', e.note,
                                          'created_at', e.created_at)
                       ORDER BY e.created_at, e.id)
      FROM public.dispute_evidence e
      WHERE e.dispute_id = p_dispute_id AND e.submitted_by = v_uid), '[]'::jsonb),
    'other_side_evidence_count', (
      SELECT count(*) FROM public.dispute_evidence e
      WHERE e.dispute_id = p_dispute_id
        AND private.dispute_party(p_dispute_id, e.submitted_by) = v_other),
    'info_requests', coalesce((
      SELECT jsonb_agg(jsonb_build_object('id', i.id, 'message', i.message,
                                          'due_at', i.due_at, 'created_at', i.created_at)
                       ORDER BY i.created_at DESC, i.id)
      FROM public.dispute_info_requests i
      WHERE i.dispute_id = p_dispute_id AND i.party = v_role), '[]'::jsonb));
END $$;
REVOKE ALL ON FUNCTION public.get_my_dispute(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_dispute(uuid) TO authenticated;
