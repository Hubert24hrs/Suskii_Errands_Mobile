-- Rwanda gets Meet on the same terms as Nigeria (owner, 2026-12-01: "I want Rwanda to access
-- the meet too and all features too"; OD-58 decided, ADR-0030).
--
-- 20261201120000 held Meet v5 off in Rwanda with a `meet.v5` country row, which overrides the
-- global row in `private.meet_flag_on`. Nigeria has no country row, so it follows the global
-- rollout (testers only today). Removing Rwanda's row puts Rwanda on the same switch: Meet v5
-- reaches Rwandan testers when the global row reaches testers, and everyone when it goes general.
--
-- Only the placeholder row that migration wrote is removed. A row an admin has since changed
-- through the config approval flow (any other enabled/rollout/payload) is a decision and stays.
DELETE FROM public.feature_flags
WHERE key = 'meet.v5' AND country_code = 'RW'
  AND enabled = false AND rollout_pct = 0 AND payload = '{"testers_only": true}'::jsonb;
