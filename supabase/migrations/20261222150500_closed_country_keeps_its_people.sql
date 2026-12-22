-- A country that closes keeps the people it has.
--
-- get_bootstrap gave no country pack to an account whose own country is `disabled`, and both apps
-- cannot start without one: whoever has an account there lost their running errand, their money, the
-- way to ask for help and SOS, and could not even sign out. RB-08 has always said that closing a
-- country must not strand anybody. Such an account now gets its own country's pack, with the status
-- that says it is closed. Everything new stays refused where it was: `do_publish_request` and
-- `change_my_country` ask the country themselves, the list of countries names open ones only, and a
-- visitor or an account without a country gets no pack for a closed one.

-- Restated whole from 20261221120000, its newest definition; only the country's WHERE is new.
CREATE OR REPLACE FUNCTION public.get_bootstrap(
  p_country_code char(2) DEFAULT NULL,
  p_platform public.device_platform DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid      uuid := auth.uid();
  v_profile  public.profiles%ROWTYPE;
  v_country  public.countries%ROWTYPE;
  v_code     char(2);
  v_flags    jsonb;
  v_config   jsonb;
  v_min_ver  text;
BEGIN
  IF v_uid IS NOT NULL THEN
    SELECT * INTO v_profile FROM public.profiles p WHERE p.user_id = v_uid;
  END IF;

  v_code := coalesce(v_profile.country_code, upper(p_country_code));
  -- New: an account keeps its own country while that one is closed. A visitor still gets open ones only.
  SELECT * INTO v_country FROM public.countries c
  WHERE c.code = v_code
    AND (c.status IN ('beta', 'live') OR c.code = v_profile.country_code);

  -- Country rows override global rows for the same key.
  SELECT coalesce(jsonb_object_agg(f.key, private.flag_on_for(f.key, f.rollout_pct, v_uid) AND f.enabled), '{}'::jsonb)
  INTO v_flags
  FROM (
    SELECT DISTINCT ON (ff.key) ff.key, ff.enabled, ff.rollout_pct
    FROM public.feature_flags ff
    WHERE ff.client_visible
      AND (ff.country_code IS NULL OR ff.country_code = v_country.code)
    ORDER BY ff.key, ff.country_code NULLS LAST
  ) f;

  SELECT coalesce(jsonb_object_agg(r.key, r.value), '{}'::jsonb)
  INTO v_config
  FROM (
    SELECT DISTINCT ON (rc.key) rc.key, rc.value
    FROM public.remote_config rc
    WHERE rc.client_visible
      AND (rc.country_code IS NULL OR rc.country_code = v_country.code)
    ORDER BY rc.key, rc.country_code NULLS LAST
  ) r;

  v_min_ver := coalesce(v_config -> 'min_supported_app_version' ->> p_platform::text, '0.0.0');

  RETURN jsonb_build_object(
    'server_time', to_jsonb(now()),
    'min_supported_app_version', v_min_ver,
    'countries', (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
               'code', c.code, 'name', c.name, 'status', c.status,
               'currency', c.currency_code, 'calling_code', c.calling_code,
               'default_language', c.default_language,
               'supported_languages', to_jsonb(c.supported_languages)
             ) ORDER BY c.name), '[]'::jsonb)
      FROM public.countries c WHERE c.status IN ('beta', 'live')
    ),
    'country_pack', CASE WHEN v_country.code IS NULL THEN NULL ELSE jsonb_build_object(
      'code', v_country.code,
      'status', v_country.status,
      'currency', jsonb_build_object('code', v_country.currency_code,
                                     'exponent', private.currency_exponent(v_country.currency_code)),
      'calling_code', v_country.calling_code,
      'default_language', v_country.default_language,
      'supported_languages', to_jsonb(v_country.supported_languages),
      'commission_rate_bps', v_country.commission_rate_bps,
      'version', v_country.version,
      'client', v_country.config -> 'client'
    ) END,
    'feature_flags', v_flags,
    'remote_config', v_config - 'min_supported_app_version',
    'user', CASE WHEN v_profile.user_id IS NULL THEN NULL ELSE jsonb_build_object(
      'id', v_profile.user_id,
      'display_name', v_profile.display_name,
      'country_code', v_profile.country_code,
      'language', v_profile.language,
      'active_mode', v_profile.active_mode,
      'customer_verification', v_profile.customer_verification,
      'provider_verification', v_profile.provider_verification,
      'trust_level', v_profile.trust_level,
      -- Assurance level of this session. Whether the user has *enrolled* a factor
      -- (review 2.16, `mfa_enrolled`) reads auth.mfa_factors and is added with contracts v1.
      'session_aal', coalesce(auth.jwt() ->> 'aal', 'aal1'),
      'deletion_scheduled_for', (SELECT d.scheduled_for FROM public.account_deletion_requests d
                                 WHERE d.user_id = v_uid AND d.status = 'scheduled'),
      -- New below (20261103120000): whether the first-run role screen is still owed, what was
      -- chosen on it, and the provider side as one of the six statuses the app shows.
      'role_selected', v_profile.role_selected_at IS NOT NULL,
      'signup_role', v_profile.signup_role,
      'provider_status', private.provider_status(v_uid),
      -- New (20261221120000, OD-79): whether the account has given the number Suskii's
      -- safety desk and support reach it on. The apps ask for one while this is false.
      'has_contact_phone', v_profile.contact_phone_set_at IS NOT NULL
    ) END
  );
END $$;
