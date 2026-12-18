-- Security pass 2026-12-18: the remaining row and column reads from the RLS review (data brief
-- item 7). Each one is narrower than before; no client reads any of these rows (checked against
-- every app and web-admin before changing them).

-- `referrals`: `my_referrals()` already hides a blocked referral from both people, because the
-- reason names the check that fired. The table read now hides it too. Staff keep the row.
DROP POLICY referrals_read_own ON public.referrals;
CREATE POLICY referrals_read_own ON public.referrals FOR SELECT TO authenticated
  USING ((blocked_at IS NULL
          AND (referrer_id = (SELECT auth.uid()) OR referee_id = (SELECT auth.uid())))
         OR (SELECT private.admin_may_read_country(referrals.country_code,
               ARRAY['support_agent', 'finance_officer']::public.admin_role[])));

-- `promo_codes`: customers reach a code through `preview_promo` and staff through
-- `admin_promo_codes`, both SECURITY DEFINER. A list of every live code is not a feature.
DROP POLICY promo_codes_read ON public.promo_codes;
REVOKE SELECT ON public.promo_codes FROM authenticated;

-- `sos_partners`: the matrix gives support the name and the phone. The integration and the
-- secret reference are operations' business.
REVOKE SELECT ON public.sos_partners FROM authenticated;
GRANT SELECT (id, country_code, city_id, name, escalation_phone, active, created_at)
  ON public.sos_partners TO authenticated;

-- `favorites`: the matrix gives support no access to a customer's favourites.
DROP POLICY favorites_read_own ON public.favorites;
CREATE POLICY favorites_read_own ON public.favorites FOR SELECT TO authenticated
  USING (customer_id = (SELECT auth.uid())
         OR (SELECT private.has_admin_role(ARRAY['super_admin']::public.admin_role[])));

-- `prohibited_items`: which rules exist stays readable; the terms they match do not, because a
-- filter whose terms can be read teaches the way around it (the choice Meet made, 20261126120300).
-- Moderation itself runs inside SECURITY DEFINER functions and is unaffected.
REVOKE SELECT ON public.prohibited_items FROM authenticated;
GRANT SELECT (id, country_code, key, kind, action, active, created_at)
  ON public.prohibited_items TO authenticated;

-- Storage helpers: SECURITY DEFINER, so the storage policies below see the rows they ask about
-- whatever the caller may read.
CREATE FUNCTION private.request_media_in_use(p_name text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.request_media rm WHERE rm.storage_path = p_name);
$$;

CREATE FUNCTION private.may_upload_job_proof(p_name text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.jobs j
    JOIN public.requests r ON r.id = j.request_id
    WHERE j.request_id = private.path_request_id(p_name)
      AND (j.provider_id = (SELECT auth.uid()) OR j.worker_id = (SELECT auth.uid()))
      AND j.assigned_at IS NOT NULL
      AND r.status IN ('in_progress', 'completed_by_provider'));
$$;
REVOKE ALL ON FUNCTION private.request_media_in_use(text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION private.may_upload_job_proof(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.request_media_in_use(text) TO authenticated;
GRANT EXECUTE ON FUNCTION private.may_upload_job_proof(text) TO authenticated;

-- request-media: a photo attached to a request stays while the request needs it; the customer
-- can still delete anything in their folder that no request uses.
DROP POLICY request_media_own_folder_delete ON storage.objects;
CREATE POLICY request_media_own_folder_delete ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'request-media'
         AND (string_to_array(name, '/'))[1] = (SELECT auth.uid())::text
         AND NOT (SELECT private.request_media_in_use(objects.name)));

-- job-proofs: an upload is accepted only while `submit_proof` would accept the proof, so the
-- bucket holds nothing that cannot be filed.
DROP POLICY job_proofs_provider_insert ON storage.objects;
CREATE POLICY job_proofs_provider_insert ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'job-proofs'
              AND (SELECT private.may_upload_job_proof(objects.name)));
