-- Fix round 2026-12-22, item 7: the Referrals page is on in every country.
--
-- The switch shipped off (20261220140000) because the page offered a code to share while no app
-- could take a friend's. The app and the website now both take one, at sign-up and later on the
-- Referrals page, so the page is shown.
--
-- No reward comes with it. Every country's referral rate stays 0 (20261218190000, ADR-0054) and
-- there is no campaign, so nothing is accrued, posted to the books, announced or withdrawable:
-- 155_referrals_on_test takes a referred customer and a referred provider through payment,
-- settlement and a chargeback to hold that. Paying a reward is still its own decision, a
-- two-signature change of the rate or a campaign, and never follows from this switch.
--
-- A country's own row overrides the global one in the bootstrap, so any there is goes on too.
INSERT INTO public.feature_flags (key, country_code, enabled, rollout_pct, client_visible)
VALUES ('referrals', NULL, true, 100, true)
ON CONFLICT (key, country_code) DO NOTHING;

UPDATE public.feature_flags
SET enabled = true, rollout_pct = 100, client_visible = true
WHERE key = 'referrals';
