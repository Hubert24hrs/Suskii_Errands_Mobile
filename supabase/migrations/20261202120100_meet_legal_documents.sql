-- The Meet guidelines and the child sexual abuse and exploitation (CSAE) standards page, for
-- Nigeria and Rwanda (Meet v5 design §8.10, §8.11, §9 M1-PR13). Both pages ship with the
-- web-marketing change of the same pull request and must be deployed before this migration
-- reaches a database people use, because the app links to whatever URL a row holds.
--
--   meet_guidelines  `private.meet_guidelines_document` resolves the page a person accepts at
--                    `meet.guidelines_version` (1), so from here a `meet_terms` consent links to
--                    the version it was given against instead of to nothing.
--   child_safety     The page Google Play's Child Safety Standards declaration names. Nothing in
--                    the database reads it yet; the row records which version is published where.
--
-- Rwanda follows the global Meet rollout (ADR-0030), so it gets the same pages on the same day.
-- English only, like the privacy policy and the terms: the pcm locale shows the same text.
--
-- Same replay rule as 20261121120100: a row already holding a real URL is never touched, so a
-- later correction made by hand is not undone; only a placeholder `.invalid` URL is replaced.
-- From 20261202120000 (ADR-0031) the readiness items `csae_page_live` and
-- `meet_guidelines_page_live` are answered from these rows, so a row here *is* the claim that the
-- page is live: deploy the website first. The pages also describe ADR-0031's automatic photo
-- approval, so they and this migration follow that one, never precede it.

INSERT INTO public.legal_documents (country_code, type, version, locale, url, published_at) VALUES
  ('NG', 'meet_guidelines', 1, 'en', 'https://suskiierrand.com/en/legal/meet-guidelines', now()),
  ('NG', 'child_safety',    1, 'en', 'https://suskiierrand.com/en/legal/child-safety',    now()),
  ('RW', 'meet_guidelines', 1, 'en', 'https://suskiierrand.com/en/legal/meet-guidelines', now()),
  ('RW', 'child_safety',    1, 'en', 'https://suskiierrand.com/en/legal/child-safety',    now())
ON CONFLICT (country_code, type, version, locale) DO UPDATE
  SET url = EXCLUDED.url,
      published_at = coalesce(public.legal_documents.published_at, EXCLUDED.published_at)
  WHERE public.legal_documents.url LIKE '%.invalid%';
