-- A selfie that gets no answer ends by itself (ADR-0072).
--
--   No answer      `meet.retention.verification_undecided_days` (30, never less than one) after it was
--                  sent, a waiting selfie is closed as `expired` and its picture is erased in the same
--                  step. Not while an open under-18 or child-safety report holds the person.
--   No picture     a waiting selfie whose picture is not in `meet-verify` (after a restore: backups
--                  leave that bucket out) can be answered by nobody, and `meet_verification_pose` goes
--                  on answering with it. It is closed a day after it was sent. An open report does not
--                  keep it, because there is no picture to keep.
--   The member     may start again at once: `expired` is no refusal, and staff do not see it counted as
--                  a try. They get one notice, unless Meet would refuse them. Everybody's selfie ends
--                  here, also the one of somebody who was suspended or turned away.
--
-- `meet_submit_verification` already refuses to send a selfie without its picture
-- (`ERR_UPLOAD_NOT_FOUND`), so nothing changes there.

UPDATE public.remote_config
SET value = '{"verification_undecided_days": 30}'::jsonb || value
WHERE key = 'meet.retention' AND country_code IS NULL;

-- Once a day. After the selfies it looks after the ticks: a tick without the approval it comes from is
-- given it, and one that does not follow the main photo is put right. Both find nothing as long as
-- every change of a photo goes through `meet_refresh_profile`.
CREATE FUNCTION private.meet_verification_daily()
RETURNS jsonb
LANGUAGE plpgsql
SET search_path = ''
AS $$
DECLARE
  v_due     record;
  v_profile uuid;
  v_old     integer := 0;
  v_gone    integer := 0;
  v_told    integer := 0;
  v_adopted integer;
  v_ticks   integer := 0;
BEGIN
  FOR v_due IN
    SELECT v.id, v.user_id, v.selfie_path, f.there
    FROM public.meet_verifications v
    CROSS JOIN LATERAL (SELECT EXISTS (SELECT 1 FROM storage.objects o
                                       WHERE o.bucket_id = 'meet-verify'
                                         AND o.name = v.selfie_path) AS there) f
    WHERE v.status = 'submitted' AND NOT v.delete_on_purge
      AND CASE WHEN f.there
               THEN v.submitted_at <= now() - make_interval(days => private.meet_retention_days(
                                                              'verification_undecided_days', 30))
                    AND NOT private.meet_verification_held(v.user_id)
               ELSE v.submitted_at <= now() - interval '1 day' END
    ORDER BY v.submitted_at, v.id
    LIMIT 500
    FOR UPDATE OF v SKIP LOCKED
  LOOP
    IF v_due.there THEN
      PERFORM private.meet_erase_selfie(v_due.selfie_path);
      v_old := v_old + 1;
    ELSE
      v_gone := v_gone + 1;
    END IF;
    UPDATE public.meet_verifications v
    SET status = 'expired', selfie_path = NULL, purged_at = now()
    WHERE v.id = v_due.id;
    IF private.meet_ask_for_selfie(v_due.user_id, 'notification.meet.verification.expired') THEN
      v_told := v_told + 1;
    END IF;
  END LOOP;

  v_adopted := private.meet_adopt_ticks();
  FOR v_profile IN
    SELECT mp.id
    FROM public.meet_profiles mp
    JOIN public.meet_verifications v ON v.id = mp.photo_verification_id
    CROSS JOIN LATERAL (SELECT private.meet_main_photo(mp.id) AS photo) main
    WHERE mp.status <> 'removed' AND main.photo IS NOT NULL
      AND (mp.photo_verified_at IS NOT NULL)
          <> coalesce(main.photo = ANY (v.compared_photo_ids), false)
    ORDER BY mp.id
  LOOP
    PERFORM private.meet_refresh_tick(v_profile);
    v_ticks := v_ticks + 1;
  END LOOP;

  RETURN jsonb_build_object('unanswered_closed', v_old, 'without_picture_closed', v_gone,
                            'told', v_told, 'ticks_adopted', v_adopted, 'ticks_corrected', v_ticks);
END $$;
REVOKE ALL ON FUNCTION private.meet_verification_daily() FROM PUBLIC, anon, authenticated, service_role;

-- By day: it writes to people, and a phone without quiet hours would ring at night.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.schedule('meet-verify-daily', '35 9 * * *',
      $cron$SELECT private.meet_verification_daily()$cron$);
  END IF;
END $$;
