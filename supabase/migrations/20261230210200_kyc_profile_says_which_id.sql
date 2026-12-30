-- The provider's ID in one form (ADR-0070), part 3: a person's own profile says which ID is on
-- file.
--
-- Somebody who sent the number before there was one form may still owe the photo. The statuses
-- already say which half is missing: a number that waits for its photo reads `in_progress`
-- (20261230120000), and a half that was never sent reads `not_started`. What they did not say is
-- which document the photo has to show. `id_type` does, in the country pack's own word, on the
-- `government_id` row and nowhere else. The number itself is never answered.
--
-- One more column at the end: an app that does not know it reads the rest as before.

-- Dropped, because a function cannot be given another column in place. Otherwise the
-- 20261230120000 definition.
DROP FUNCTION public.get_my_kyc_profile(public.user_mode);

CREATE FUNCTION public.get_my_kyc_profile(p_mode public.user_mode DEFAULT NULL)
RETURNS TABLE (
  kind                    public.kyc_step_kind,
  status                  public.kyc_step_status,
  rejection_reason_key    text,
  attempt_count           smallint,
  expires_at              timestamptz,
  required                boolean,
  submitted_at            timestamptz,
  reviewed_at             timestamptz,
  overall_status          public.verification_status,
  submitted_for_review_at timestamptz,
  id_type                 text
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid       uuid := private.require_user();
  v_country   char(2);
  v_mode      public.user_mode;
  v_required  public.kyc_step_kind[];
  v_overall   public.verification_status;
  v_submitted timestamptz;
  v_id_type   text;
BEGIN
  SELECT p.country_code, coalesce(p_mode, p.active_mode, 'customer'),
         CASE WHEN coalesce(p_mode, p.active_mode) = 'provider' THEN p.provider_verification
              ELSE p.customer_verification END
  INTO v_country, v_mode, v_overall
  FROM public.profiles p WHERE p.user_id = v_uid;
  v_required := private.required_kyc_steps(v_country, coalesce(v_mode, 'customer'));
  SELECT r.submitted_at INTO v_submitted FROM kyc.kyc_reviews r WHERE r.user_id = v_uid;
  -- The one an officer is shown (`get_kyc_step_payload`): the newest, for an account that sent
  -- several before there was one row for each.
  SELECT d.id_type INTO v_id_type FROM kyc.identity_documents d
  WHERE d.user_id = v_uid
  ORDER BY d.created_at DESC, d.id
  LIMIT 1;

  RETURN QUERY
  SELECT r.kind,
         CASE WHEN v_mode = 'provider' AND s.kind = 'government_id' AND s.status = 'in_review'
                   AND private.id_number_lacks_photo(v_uid)
              THEN 'in_progress'::public.kyc_step_status
              ELSE coalesce(s.status, 'not_started'::public.kyc_step_status) END,
         s.rejection_reason_key,
         coalesce(s.attempt_count, 0::smallint),
         s.expires_at,
         true,
         s.submitted_at,
         s.reviewed_at,
         v_overall,
         v_submitted,
         CASE WHEN r.kind = 'government_id' THEN v_id_type END
  FROM unnest(v_required) AS r(kind)
  LEFT JOIN kyc.kyc_steps s ON s.user_id = v_uid AND s.kind = r.kind
  UNION ALL
  SELECT s.kind, s.status, s.rejection_reason_key, s.attempt_count, s.expires_at, false,
         s.submitted_at, s.reviewed_at, v_overall, v_submitted,
         CASE WHEN s.kind = 'government_id' THEN v_id_type END
  FROM kyc.kyc_steps s
  WHERE s.user_id = v_uid AND NOT (s.kind = ANY (v_required));
END $$;
REVOKE ALL ON FUNCTION public.get_my_kyc_profile(public.user_mode) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_my_kyc_profile(public.user_mode) TO authenticated;
