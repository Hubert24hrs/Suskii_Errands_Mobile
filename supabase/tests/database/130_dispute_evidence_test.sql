-- Dispute evidence (migrations 20261219150000 and 20261219150200, ADR-0058). Each side uploads to
-- its own folder of a private bucket inside its evidence window and sees only its own; the other
-- side is told something was added, never what; a dispute officer in scope who was not on the job
-- sees both, and every officer read is audited.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(94);

CREATE FUNCTION pg_temp.as_user(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1')::text, true);
$fn$;
CREATE FUNCTION pg_temp.as_admin(p_user text) RETURNS void LANGUAGE sql AS $fn$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2',
      'amr', jsonb_build_array(jsonb_build_object(
        'method', 'totp', 'timestamp', extract(epoch FROM now())::bigint)))::text, true);
$fn$;

INSERT INTO auth.users (id, phone) VALUES
  ('d1300001-0000-4000-8000-000000000001', '2348000130001'),   -- customer
  ('d1300002-0000-4000-8000-000000000002', '2348000130002'),   -- provider, also an officer
  ('d1300003-0000-4000-8000-000000000003', '2348000130003'),   -- dispute officer, Nigeria
  ('d1300004-0000-4000-8000-000000000004', '2348000130004'),   -- dispute officer, Rwanda
  ('d1300005-0000-4000-8000-000000000005', '2348000130005'),   -- a stranger
  ('d1300006-0000-4000-8000-000000000006', '2348000130006');   -- support agent, Nigeria
UPDATE public.profiles SET country_code = 'NG'
WHERE user_id::text LIKE 'd13000%';
UPDATE public.profiles SET customer_verification = 'verified'
WHERE user_id = 'd1300001-0000-4000-8000-000000000001';
UPDATE public.profiles SET provider_verification = 'verified'
WHERE user_id = 'd1300002-0000-4000-8000-000000000002';
INSERT INTO public.provider_profiles (user_id) VALUES ('d1300002-0000-4000-8000-000000000002');
INSERT INTO public.admin_users (user_id, roles, country_scope) VALUES
  ('d1300002-0000-4000-8000-000000000002', ARRAY['dispute_officer']::public.admin_role[], NULL),
  ('d1300003-0000-4000-8000-000000000003', ARRAY['dispute_officer']::public.admin_role[],
   ARRAY['NG']::char(2)[]),
  ('d1300004-0000-4000-8000-000000000004', ARRAY['dispute_officer']::public.admin_role[],
   ARRAY['RW']::char(2)[]),
  ('d1300006-0000-4000-8000-000000000006', ARRAY['support_agent']::public.admin_role[],
   ARRAY['NG']::char(2)[]);

CREATE TEMP TABLE de (name text PRIMARY KEY, id uuid);
GRANT ALL ON de TO authenticated, service_role;

-- A paid job, in progress, with a word each way in its chat.
CREATE FUNCTION pg_temp.paid_job(p_tag text) RETURNS uuid LANGUAGE plpgsql AS $fn$
DECLARE
  v_request uuid;
  v_offer   uuid;
  v_payment uuid;
  v_amount  bigint;
BEGIN
  PERFORM pg_temp.as_user('d1300001-0000-4000-8000-000000000001');
  v_request := public.create_request(p_idempotency_key => 'key-de-req-' || p_tag,
    p_category_key => 'personal_assistance', p_description => 'Deliver a parcel',
    p_pickup_label => 'Yaba', p_pickup_lat => 6.5095, p_pickup_lng => 3.3711);
  PERFORM public.publish_request(v_request, 'key-de-pub-' || p_tag);
  PERFORM pg_temp.as_user('d1300002-0000-4000-8000-000000000002');
  v_offer := public.create_offer('key-de-off-' || p_tag, v_request, 500000);
  PERFORM pg_temp.as_user('d1300001-0000-4000-8000-000000000001');
  PERFORM public.accept_offer('key-de-acc-' || p_tag, v_offer);
  SELECT s.payment_id, s.amount_minor INTO v_payment, v_amount
  FROM public.start_payment('key-de-pay-' || p_tag, v_request, 'card') s;
  PERFORM private.record_gateway_checkout(v_payment, 'flutterwave', 'suskii-de-' || p_tag, NULL);
  PERFORM private.capture_payment('flutterwave', 'suskii-de-' || p_tag, v_amount, 'NGN',
    private.apply_bps(v_amount, 140), 'ch-' || p_tag);
  PERFORM public.send_message('key-de-msg-c-' || p_tag, v_request, 'Where is it?');
  PERFORM pg_temp.as_user('d1300002-0000-4000-8000-000000000002');
  PERFORM public.send_message('key-de-msg-p-' || p_tag, v_request, 'On my way.');
  UPDATE public.requests SET status = 'in_progress' WHERE id = v_request;
  RETURN v_request;
END $fn$;

INSERT INTO de VALUES ('r', pg_temp.paid_job('r0000001'));
-- What the platform recorded: one proof 40 m from the address, and a trail that came within
-- about 15 m of it, plus one mocked sample sitting on the address that must not count.
INSERT INTO public.proofs (request_id, kind, storage_path, device_captured_at, device_point,
                           uploaded_by)
SELECT id, 'photo', id::text || '/proof.jpg', now() - interval '20 minutes',
       extensions.ST_SetSRID(extensions.ST_MakePoint(3.3711, 6.50986), 4326)::extensions.geography,
       'd1300002-0000-4000-8000-000000000002'
FROM de WHERE name = 'r';
INSERT INTO public.location_samples (request_id, provider_id, pos, is_mock, recorded_at)
SELECT id, 'd1300002-0000-4000-8000-000000000002',
       extensions.ST_SetSRID(extensions.ST_MakePoint(v.lng, v.lat), 4326)::extensions.geography,
       v.mock, now() - v.ago
FROM de, (VALUES (3.3800, 6.5200, false, interval '50 minutes'),
                 (3.37112, 6.50963, false, interval '30 minutes'),
                 (3.3711, 6.5095, true, interval '25 minutes')) AS v(lng, lat, mock, ago)
WHERE de.name = 'r';

SELECT pg_temp.as_user('d1300001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
INSERT INTO de VALUES ('d', public.open_dispute('key-de-open-0000001',
  (SELECT id FROM de WHERE name = 'r'), 'never_arrived', 'The parcel never came.'));
RESET ROLE;

-- ---------------------------------------------------------------------------
-- The window: opened with the dispute, one per side.
-- ---------------------------------------------------------------------------
SELECT ok((SELECT customer_evidence_due_at BETWEEN now() + interval '47 hours'
                                             AND now() + interval '49 hours'
           FROM public.disputes WHERE id = (SELECT id FROM de WHERE name = 'd')),
  'the customer has 48 hours to file evidence');
SELECT ok((SELECT provider_evidence_due_at = customer_evidence_due_at
           FROM public.disputes WHERE id = (SELECT id FROM de WHERE name = 'd')),
  'and so does the provider');

-- ---------------------------------------------------------------------------
-- The bucket.
-- ---------------------------------------------------------------------------
SELECT is((SELECT public FROM storage.buckets WHERE id = 'dispute-evidence'), false,
  'the bucket is private');
SELECT is((SELECT allowed_mime_types FROM storage.buckets WHERE id = 'dispute-evidence'),
  ARRAY['image/jpeg', 'image/png', 'image/webp'], 'images only, and no HEIC');
SELECT is((SELECT file_size_limit FROM storage.buckets WHERE id = 'dispute-evidence'),
  10485760::bigint, 'up to 10 MiB each');

CREATE FUNCTION pg_temp.put(p_owner text, p_folder text, p_file text) RETURNS void
LANGUAGE sql AS $fn$
  INSERT INTO storage.objects (bucket_id, name, owner)
  SELECT 'dispute-evidence', id::text || '/' || p_folder || '/' || p_file, p_owner::uuid
  FROM de WHERE name = 'd';
$fn$;
GRANT EXECUTE ON FUNCTION pg_temp.put(text, text, text) TO authenticated;

-- What a client deleting or overwriting its own upload would touch. Hosted Storage may refuse a
-- direct DELETE outright, before any policy is asked; a refusal touches nothing either, so it
-- counts as 0 here, and the rows are checked afterwards as the database owner.
CREATE FUNCTION pg_temp.try_delete() RETURNS integer LANGUAGE plpgsql AS $fn$
DECLARE n integer;
BEGIN
  DELETE FROM storage.objects WHERE bucket_id = 'dispute-evidence';
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
EXCEPTION WHEN OTHERS THEN
  RETURN 0;
END $fn$;
CREATE FUNCTION pg_temp.try_update() RETURNS integer LANGUAGE plpgsql AS $fn$
DECLARE n integer;
BEGIN
  UPDATE storage.objects SET metadata = '{"replaced": true}'::jsonb
  WHERE bucket_id = 'dispute-evidence';
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
EXCEPTION WHEN OTHERS THEN
  RETURN 0;
END $fn$;
GRANT EXECUTE ON FUNCTION pg_temp.try_delete(), pg_temp.try_update() TO authenticated;

SELECT pg_temp.as_user('d1300001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT pg_temp.put('d1300001-0000-4000-8000-000000000001',
    'd1300001-0000-4000-8000-000000000001', 'a1.jpg')$$,
  'the customer uploads into their own folder');
SELECT throws_ok($$SELECT pg_temp.put('d1300001-0000-4000-8000-000000000001',
    'd1300002-0000-4000-8000-000000000002', 'planted.jpg')$$,
  '42501', 'new row violates row-level security policy for table "objects"',
  'but not into the provider''s');
SELECT throws_ok($$SELECT pg_temp.put('d1300001-0000-4000-8000-000000000001',
    'd1300001-0000-4000-8000-000000000001', 'a2.heic')$$,
  '42501', 'new row violates row-level security policy for table "objects"',
  'and not a HEIC, which the app''s metadata stripper cannot clean');
RESET ROLE;

SELECT pg_temp.as_user('d1300005-0000-4000-8000-000000000005');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT pg_temp.put('d1300005-0000-4000-8000-000000000005',
    'd1300005-0000-4000-8000-000000000005', 'x.jpg')$$,
  '42501', 'new row violates row-level security policy for table "objects"',
  'a stranger cannot upload to somebody else''s dispute');
RESET ROLE;

SELECT pg_temp.as_user('d1300002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT pg_temp.put('d1300002-0000-4000-8000-000000000002',
    'd1300002-0000-4000-8000-000000000002', 'p1.png')$$,
  'the provider uploads into theirs');
SELECT is((SELECT count(*)::int FROM storage.objects WHERE bucket_id = 'dispute-evidence'), 1,
  'and reads only their own file: evidence you can read is evidence you can answer');
SELECT is(pg_temp.try_delete(), 0, 'nor can they delete what they filed');
SELECT is(pg_temp.try_update(), 0, 'or replace it');
RESET ROLE;
SELECT is((SELECT count(*)::int FROM storage.objects
           WHERE bucket_id = 'dispute-evidence' AND coalesce(metadata, '{}'::jsonb) ? 'replaced'),
  0, 'and both files are still there, unchanged');
SELECT is((SELECT count(*)::int FROM storage.objects WHERE bucket_id = 'dispute-evidence'), 2,
  'both of them');

-- The provider is an officer as well, and that does not open the other side's folder.
SELECT pg_temp.as_admin('d1300002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM storage.objects WHERE bucket_id = 'dispute-evidence'), 1,
  'an officer who was on the job still sees only their own file');
RESET ROLE;

SELECT pg_temp.as_admin('d1300003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM storage.objects WHERE bucket_id = 'dispute-evidence'), 2,
  'the officer in scope sees both sides');
RESET ROLE;

SELECT pg_temp.as_admin('d1300004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM storage.objects WHERE bucket_id = 'dispute-evidence'), 0,
  'an officer for another country sees neither');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Filing it.
-- ---------------------------------------------------------------------------
SELECT pg_temp.as_user('d1300001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
INSERT INTO de VALUES ('e1', public.submit_dispute_evidence('dispute.evidence:c-a1-0000001',
  (SELECT id FROM de WHERE name = 'd'), 'photo',
  (SELECT id::text || '/d1300001-0000-4000-8000-000000000001/a1.jpg' FROM de WHERE name = 'd')));
SELECT ok((SELECT id FROM de WHERE name = 'e1') IS NOT NULL, 'the customer files the photo');
SELECT is(public.submit_dispute_evidence('dispute.evidence:c-a1-0000002',
            (SELECT id FROM de WHERE name = 'd'), 'photo',
            (SELECT id::text || '/d1300001-0000-4000-8000-000000000001/a1.jpg'
             FROM de WHERE name = 'd')),
  (SELECT id FROM de WHERE name = 'e1'),
  'the same file filed again under another key is the same piece of evidence');
SELECT throws_ok(
  format($$SELECT public.submit_dispute_evidence('dispute.evidence:c-zz-0000001', %L, 'photo',
      %L)$$, (SELECT id FROM de WHERE name = 'd'),
    (SELECT id::text || '/d1300001-0000-4000-8000-000000000001/never.jpg' FROM de
     WHERE name = 'd')),
  'P0001', 'ERR_EVIDENCE_NOT_UPLOADED', 'a path with nothing uploaded to it is refused');
SELECT throws_ok(
  format($$SELECT public.submit_dispute_evidence('dispute.evidence:c-pp-0000001', %L, 'photo',
      %L)$$, (SELECT id FROM de WHERE name = 'd'),
    (SELECT id::text || '/d1300002-0000-4000-8000-000000000002/p1.png' FROM de
     WHERE name = 'd')),
  '22023', 'ERR_INVALID_ARGUMENT', 'and so is somebody else''s file');
SELECT throws_ok(
  format($$SELECT public.submit_dispute_evidence('dispute.evidence:c-jp-0000001', %L, 'photo',
      %L)$$, (SELECT id FROM de WHERE name = 'd'),
    (SELECT id::text || '/proof.jpg' FROM de WHERE name = 'r')),
  '22023', 'ERR_INVALID_ARGUMENT',
  'and a party cannot file the job''s own photos as theirs: only staff point at those');
SELECT throws_ok(
  format($$SELECT public.submit_dispute_evidence('dispute.evidence:c-np-0000001', %L, 'photo')$$,
    (SELECT id FROM de WHERE name = 'd')),
  '22023', 'ERR_INVALID_ARGUMENT', 'a photo needs its file');
SELECT ok(public.submit_dispute_evidence('dispute.evidence:c-note-000001',
            (SELECT id FROM de WHERE name = 'd'), 'note', NULL, '{}'::jsonb,
            'The tracking said delivered and nothing came.') IS NOT NULL,
  'a note needs only the note');
RESET ROLE;

SELECT is((SELECT count(*)::int FROM public.notifications
           WHERE user_id = 'd1300002-0000-4000-8000-000000000002'
             AND title_key = 'notification.dispute.evidence_added.title'), 1,
  'the provider is told that evidence was added, once for two items in the hour');
SELECT is((SELECT params - 'dispute_id' - 'request_id' FROM public.notifications
           WHERE user_id = 'd1300002-0000-4000-8000-000000000002'
             AND title_key = 'notification.dispute.evidence_added.title'), '{}'::jsonb,
  'and is told nothing about what it is');
SELECT is((SELECT deep_link FROM public.notifications
           WHERE user_id = 'd1300002-0000-4000-8000-000000000002'
             AND title_key = 'notification.dispute.evidence_added.title'),
  '/disputes/' || (SELECT id FROM de WHERE name = 'd')::text, 'the notice opens the dispute');

-- ---------------------------------------------------------------------------
-- What each party reads.
-- ---------------------------------------------------------------------------
SELECT pg_temp.as_user('d1300002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.dispute_evidence), 0,
  'the provider reads none of the customer''s evidence rows');
SELECT is((public.get_my_dispute((SELECT id FROM de WHERE name = 'd'))
             ->> 'other_side_evidence_count')::int, 2, 'only how many there are');
SELECT is(public.get_my_dispute((SELECT id FROM de WHERE name = 'd')) -> 'my_evidence',
  '[]'::jsonb, 'and none of it as theirs');
SELECT is(public.get_my_dispute((SELECT id FROM de WHERE name = 'd')) ->> 'my_role', 'provider',
  'the provider is on the provider''s side');
SELECT is((public.get_my_dispute((SELECT id FROM de WHERE name = 'd')) ->> 'can_withdraw')::boolean,
  false, 'and cannot withdraw a dispute they did not open');
SELECT is(jsonb_array_length(public.my_disputes()), 1, 'my_disputes lists it');
SELECT is((public.my_disputes() -> 0 ->> 'opened_by_me')::boolean, false,
  'as one the provider did not open');
RESET ROLE;

SELECT pg_temp.as_user('d1300001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT is(jsonb_array_length(public.get_my_dispute((SELECT id FROM de WHERE name = 'd'))
                               -> 'my_evidence'), 2, 'the customer reads their own two');
SELECT is((public.get_my_dispute((SELECT id FROM de WHERE name = 'd'))
             ->> 'other_side_evidence_count')::int, 0, 'and the provider has filed nothing yet');
SELECT is((public.get_my_dispute((SELECT id FROM de WHERE name = 'd'))
             ->> 'can_submit_evidence')::boolean, true, 'their window is open');
SELECT is((public.get_my_dispute((SELECT id FROM de WHERE name = 'd'))
             ->> 'can_withdraw')::boolean, true, 'they opened it, so they can withdraw it');
SELECT is((public.get_my_dispute((SELECT id FROM de WHERE name = 'd'))
             ->> 'photo_slots_left')::int, 9, 'nine more photos');
SELECT ok(public.get_my_dispute((SELECT id FROM de WHERE name = 'd')) ? 'outcome'
          AND public.get_my_dispute((SELECT id FROM de WHERE name = 'd')) -> 'outcome'
              = 'null'::jsonb, 'with no outcome yet');
RESET ROLE;

SELECT pg_temp.as_user('d1300005-0000-4000-8000-000000000005');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$SELECT public.get_my_dispute(%L)$$, (SELECT id FROM de WHERE name = 'd')),
  'P0001', 'ERR_DISPUTE_NOT_FOUND', 'a stranger is told there is no such dispute');
SELECT is(public.my_disputes(), '[]'::jsonb, 'and has none');
RESET ROLE;

SELECT pg_temp.as_admin('d1300003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$SELECT public.get_my_dispute(%L)$$, (SELECT id FROM de WHERE name = 'd')),
  'P0001', 'ERR_DISPUTE_NOT_FOUND', 'and so is an officer: that page is the parties''');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- The window closing, and an officer reopening one side of it.
-- ---------------------------------------------------------------------------
UPDATE public.disputes SET customer_evidence_due_at = now() - interval '1 minute'
WHERE id = (SELECT id FROM de WHERE name = 'd');
SELECT pg_temp.as_user('d1300001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$SELECT public.submit_dispute_evidence('dispute.evidence:c-late-000001', %L, 'note',
      NULL, '{}'::jsonb, 'One more thing.')$$, (SELECT id FROM de WHERE name = 'd')),
  'P0001', 'ERR_EVIDENCE_WINDOW_CLOSED', 'after the window nothing more is filed');
SELECT throws_ok($$SELECT pg_temp.put('d1300001-0000-4000-8000-000000000001',
    'd1300001-0000-4000-8000-000000000001', 'late.jpg')$$,
  '42501', 'new row violates row-level security policy for table "objects"',
  'or uploaded');
SELECT is((public.get_my_dispute((SELECT id FROM de WHERE name = 'd'))
             ->> 'can_submit_evidence')::boolean, false, 'and the page says so');
SELECT ok(public.get_my_dispute((SELECT id FROM de WHERE name = 'd')) -> 'evidence_due_at'
            = 'null'::jsonb, 'with no deadline to show');
RESET ROLE;

SELECT pg_temp.as_admin('d1300004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$SELECT public.request_dispute_info('key-de-info-rw-00001', %L, 'customer',
      'Please send the tracking screenshot.')$$, (SELECT id FROM de WHERE name = 'd')),
  'P0001', 'ERR_DISPUTE_NOT_FOUND', 'an officer for another country cannot ask');
RESET ROLE;
SELECT pg_temp.as_admin('d1300002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$SELECT public.request_dispute_info('key-de-info-pp-00001', %L, 'customer',
      'Please send the tracking screenshot.')$$, (SELECT id FROM de WHERE name = 'd')),
  '42501', 'ERR_PERMISSION_DENIED', 'nor can one who was on the job');
RESET ROLE;
SELECT pg_temp.as_user('d1300001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$SELECT public.request_dispute_info('key-de-info-cc-00001', %L, 'customer',
      'Let me in.')$$, (SELECT id FROM de WHERE name = 'd')),
  '42501', 'ERR_PERMISSION_DENIED', 'nor a party');
RESET ROLE;

SELECT pg_temp.as_admin('d1300003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$SELECT public.request_dispute_info('key-de-info-bad-0001', %L, 'worker', 'x')$$,
    (SELECT id FROM de WHERE name = 'd')),
  '22023', 'ERR_INVALID_ARGUMENT', 'a request names the customer or the provider');
INSERT INTO de VALUES ('i1', public.request_dispute_info('key-de-info-ok-00001',
  (SELECT id FROM de WHERE name = 'd'), 'customer', 'Please send the tracking screenshot.'));
SELECT ok((SELECT id FROM de WHERE name = 'i1') IS NOT NULL, 'the officer asks the customer');
RESET ROLE;

SELECT ok((SELECT customer_evidence_due_at BETWEEN now() + interval '23 hours'
                                             AND now() + interval '25 hours'
           FROM public.disputes WHERE id = (SELECT id FROM de WHERE name = 'd')),
  'which reopens the customer''s window for a day');
SELECT ok((SELECT provider_evidence_due_at > now() + interval '47 hours'
           FROM public.disputes WHERE id = (SELECT id FROM de WHERE name = 'd')),
  'and leaves the provider''s alone');
SELECT is((SELECT count(*)::int FROM public.notifications
           WHERE user_id = 'd1300001-0000-4000-8000-000000000001'
             AND title_key = 'notification.dispute.info_requested.title'), 1,
  'the customer is told');
SELECT is((SELECT count(*)::int FROM audit.log WHERE action = 'dispute.info_requested'
             AND NOT (coalesce(after, '{}'::jsonb)::text LIKE '%screenshot%')), 1,
  'and the request is audited without its message');

SELECT pg_temp.as_user('d1300001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT is(public.get_my_dispute((SELECT id FROM de WHERE name = 'd')) -> 'info_requests' -> 0
            ->> 'message', 'Please send the tracking screenshot.',
  'the customer reads what was asked');
SELECT is((SELECT count(*)::int FROM public.dispute_info_requests), 1, 'and the request itself');
SELECT ok(public.submit_dispute_evidence('dispute.evidence:c-late-000002',
            (SELECT id FROM de WHERE name = 'd'), 'note', NULL, '{}'::jsonb,
            'Screenshot to follow.') IS NOT NULL, 'and can file again');
RESET ROLE;

SELECT pg_temp.as_user('d1300002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT is(public.get_my_dispute((SELECT id FROM de WHERE name = 'd')) -> 'info_requests',
  '[]'::jsonb, 'the provider is not shown a request made of the customer');
SELECT is((SELECT count(*)::int FROM public.dispute_info_requests), 0, 'nor can read it');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- The cap on files.
-- ---------------------------------------------------------------------------
UPDATE public.remote_config SET value = '2'
WHERE key = 'dispute.evidence_max_files' AND country_code IS NULL;
SELECT pg_temp.as_user('d1300001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT pg_temp.put('d1300001-0000-4000-8000-000000000001',
    'd1300001-0000-4000-8000-000000000001', 'a3.webp')$$, 'a second file uploads');
SELECT ok(public.submit_dispute_evidence('dispute.evidence:c-a3-0000001',
            (SELECT id FROM de WHERE name = 'd'), 'photo',
            (SELECT id::text || '/d1300001-0000-4000-8000-000000000001/a3.webp'
             FROM de WHERE name = 'd')) IS NOT NULL, 'the second is filed');
SELECT throws_ok($$SELECT pg_temp.put('d1300001-0000-4000-8000-000000000001',
    'd1300001-0000-4000-8000-000000000001', 'a4.jpg')$$,
  '42501', 'new row violates row-level security policy for table "objects"',
  'a third does not upload: the side has filed its limit');
RESET ROLE;
-- A file that reached the folder some other way still counts against the side.
INSERT INTO storage.objects (bucket_id, name, owner)
SELECT 'dispute-evidence', id::text || '/d1300001-0000-4000-8000-000000000001/a5.jpg',
       'd1300001-0000-4000-8000-000000000001'
FROM de WHERE name = 'd';
SELECT pg_temp.as_user('d1300001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$SELECT public.submit_dispute_evidence('dispute.evidence:c-a5-0000001', %L, 'photo',
      %L)$$, (SELECT id FROM de WHERE name = 'd'),
    (SELECT id::text || '/d1300001-0000-4000-8000-000000000001/a5.jpg' FROM de
     WHERE name = 'd')),
  'P0001', 'ERR_EVIDENCE_LIMIT_REACHED', 'and a side files at most the cap');
RESET ROLE;
-- An upload that was never filed does not take a slot: a5 above sits in the folder unfiled.
UPDATE public.remote_config SET value = '3'
WHERE key = 'dispute.evidence_max_files' AND country_code IS NULL;
SELECT pg_temp.as_user('d1300001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT lives_ok($$SELECT pg_temp.put('d1300001-0000-4000-8000-000000000001',
    'd1300001-0000-4000-8000-000000000001', 'a6.jpg')$$,
  'an unfiled upload does not use up a slot');
RESET ROLE;
UPDATE public.remote_config SET value = '10'
WHERE key = 'dispute.evidence_max_files' AND country_code IS NULL;

-- ---------------------------------------------------------------------------
-- The reminder: the provider has filed nothing and has a day left.
-- ---------------------------------------------------------------------------
UPDATE public.disputes SET provider_evidence_due_at = now() + interval '12 hours',
                           created_at = now() - interval '36 hours'
WHERE id = (SELECT id FROM de WHERE name = 'd');
SELECT is(private.remind_dispute_evidence(), 1, 'the side that has filed nothing is reminded');
SELECT is((SELECT count(*)::int FROM public.notifications
           WHERE user_id = 'd1300002-0000-4000-8000-000000000002'
             AND title_key = 'notification.dispute.evidence_reminder.title'), 1,
  'the provider gets the reminder');
SELECT is(private.remind_dispute_evidence(), 0, 'once');

-- ---------------------------------------------------------------------------
-- The officer's desk: the evidence with its buckets, the facts, the record. Each read audited.
-- ---------------------------------------------------------------------------
SELECT pg_temp.as_user('d1300001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$SELECT * FROM public.dispute_evidence_list(%L)$$, (SELECT id FROM de WHERE name = 'd')),
  '42501', 'ERR_PERMISSION_DENIED', 'a party cannot read the case file');
RESET ROLE;
SELECT pg_temp.as_admin('d1300004-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$SELECT public.dispute_case_facts(%L)$$, (SELECT id FROM de WHERE name = 'd')),
  'P0001', 'ERR_DISPUTE_NOT_FOUND', 'nor an officer for another country');
RESET ROLE;
SELECT pg_temp.as_admin('d1300002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  format($$SELECT public.dispute_party_history(%L)$$, (SELECT id FROM de WHERE name = 'd')),
  '42501', 'ERR_PERMISSION_DENIED', 'nor an officer who was on the job');
RESET ROLE;

SELECT pg_temp.as_admin('d1300002-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.dispute_evidence), 0,
  'an officer who was on the job reads none of the other side''s evidence rows either');
RESET ROLE;

-- Two earlier disputes on the same job, both closed: one the provider opened, one an officer
-- opened. They make each party's record, and a staff-opened case is neither side's doing.
INSERT INTO public.disputes (request_id, opened_by, reason_code, status, frozen_from,
                             sla_due_at, resolved_at, created_at)
SELECT r.id, v.opener::uuid, 'not_completed', 'withdrawn', 'in_progress',
       now() - interval '20 days', now() - interval '25 days', now() - interval '30 days'
FROM de r, (VALUES ('d1300002-0000-4000-8000-000000000002'),
                   ('d1300003-0000-4000-8000-000000000003')) AS v(opener)
WHERE r.name = 'r';

SELECT pg_temp.as_user('d1300001-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM jsonb_array_elements(public.my_disputes()) x
           WHERE (x ->> 'opened_by_staff')::boolean), 1,
  'the customer is told which dispute support opened');
SELECT is((SELECT count(*)::int FROM jsonb_array_elements(public.my_disputes()) x
           WHERE NOT (x ->> 'opened_by_staff')::boolean AND NOT (x ->> 'opened_by_me')::boolean), 1,
  'and which one the other side opened');
RESET ROLE;

SELECT pg_temp.as_admin('d1300006-0000-4000-8000-000000000006');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.dispute_evidence), 0,
  'a support agent in scope reads none of the evidence rows: only an officer sees both sides');
RESET ROLE;

SELECT pg_temp.as_admin('d1300003-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.dispute_evidence), 4,
  'the officer in scope reads all four rows');
SELECT results_eq(
  format($$SELECT party, kind::text, bucket FROM public.dispute_evidence_list(%L)
           WHERE storage_path IS NOT NULL ORDER BY created_at, id$$,
    (SELECT id FROM de WHERE name = 'd')),
  $$VALUES ('customer'::text, 'photo'::text, 'dispute-evidence'::text),
           ('customer', 'photo', 'dispute-evidence')$$,
  'the officer lists both files with the bucket to sign them in');
SELECT is((SELECT count(*)::int FROM public.dispute_evidence_list(
             (SELECT id FROM de WHERE name = 'd'))), 4, 'and every item, notes included');
CREATE TEMP TABLE facts AS
SELECT public.dispute_case_facts((SELECT id FROM de WHERE name = 'd')) AS f;
SELECT is((SELECT f -> 'evidence' ->> 'customer' FROM facts), '4',
  'the facts count the customer''s evidence');
SELECT is((SELECT f -> 'evidence' ->> 'provider' FROM facts), '0', 'and the provider''s');
SELECT is((SELECT f -> 'chat' ->> 'customer_messages' FROM facts), '1',
  'one message from each side');
SELECT is((SELECT f -> 'chat' ->> 'provider_messages' FROM facts), '1', 'from the provider too');
SELECT ok((SELECT (f -> 'proofs' -> 0 ->> 'distance_m_from_address')::int BETWEEN 30 AND 50
           FROM facts), 'the proof was taken about 40 m from the address');
SELECT is((SELECT (f -> 'trail' ->> 'samples')::int FROM facts), 3, 'three trail samples');
SELECT is((SELECT (f -> 'trail' ->> 'mock_location_samples')::int FROM facts), 1,
  'one of them mocked');
SELECT ok((SELECT (f -> 'trail' ->> 'closest_m_to_dropoff')::int BETWEEN 10 AND 20 FROM facts),
  'the closest honest sample was about 15 m away: the mocked one on the spot does not count');
SELECT is((SELECT f -> 'goods' ->> 'receipts' FROM facts), '0', 'no goods money, no receipts');
SELECT ok((SELECT f -> 'windows' ? 'sla_due_at' AND f -> 'job' -> 'timeline' ? 'confirmed_at'
           FROM facts), 'and the windows and the timeline are there');
CREATE TEMP TABLE hist AS
SELECT public.dispute_party_history((SELECT id FROM de WHERE name = 'd')) AS h;
SELECT is((SELECT jsonb_typeof(h -> 'customer' -> 'jobs_completed') FROM hist),
  'number', 'the record is counts');
-- opened / against / opened by staff, this dispute left out.
SELECT is((SELECT concat_ws('/', h -> 'customer' ->> 'disputes_opened',
                            h -> 'customer' ->> 'disputes_against',
                            h -> 'customer' ->> 'disputes_opened_by_staff') FROM hist),
  '0/1/1', 'against the customer: the one the provider opened, not the one an officer opened');
SELECT is((SELECT concat_ws('/', h -> 'provider' ->> 'disputes_opened',
                            h -> 'provider' ->> 'disputes_against',
                            h -> 'provider' ->> 'disputes_opened_by_staff') FROM hist),
  '1/0/1', 'and the provider opened one and had none opened against them');
RESET ROLE;

SELECT is((SELECT count(*)::int FROM audit.log
           WHERE action IN ('dispute.evidence_read', 'dispute.case_facts_read',
                            'dispute.party_history_read')), 4,
  'every officer read is in the hash-chained log');

SELECT * FROM finish();
ROLLBACK;
