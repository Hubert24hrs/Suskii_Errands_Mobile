-- Version 2 of the terms of service and the privacy policy, for Nigeria and Rwanda (owner,
-- 2026-12-21). The pages at the same two URLs are rewritten for what is built: payment in the app
-- through Flutterwave with the money held until the job is done (ADR-0034), the customer's 5%
-- service charge (ADR-0040, ADR-0054) and the provider's 10% commission, the mobile number every
-- account gives at sign-up (OD-79), providers verified by an identity document an officer checks
-- (ADR-0063), an SOS that reaches Suskii's staff only, and the controller named. Version 1 is
-- 20261121120100 (NG) and 20261201120000 (RW).
--
-- Version 2 takes effect on the day it goes up on the website (OD-80): payment in the app starts
-- when version 1.6.0 is published, and every account on this backend is created new and agrees to
-- these pages at sign-up. So the rows are published here, when this migration reaches a database,
-- in the same deploy that brings OD-79 and ADR-0063, and the website deploy follows it.
--
-- Version 1 stays readable on the website at /en/legal/terms/2026-11-21 and
-- /en/legal/privacy/2026-12-01, the texts the site showed until now; an account created before
-- version 1.6.0 keeps them until it stops working. Its rows are pointed there. That takes every
-- version 1 row, the wave-1 packs' (20261210130000) included: they point at the same two pages,
-- and their text is version 1. A wave-1 country that opens needs version 2 rows of its own and
-- terms that name it, because version 2 names Nigeria and Rwanda only.
--
-- Nothing picks "the current version" today (no app reads the table, and `record_consent` takes
-- any document id); a reader that does should take the highest version with
-- `published_at <= now()`. `private.country_pack_gaps` needs one published row of each type, which
-- both versions satisfy.
--
-- The same upsert as version 1: a row is only ever touched while its URL is a `.invalid`
-- placeholder, and an existing `published_at` is never cleared, so a replay, or an environment
-- where version 2 was already added by hand, keeps what it has.

INSERT INTO public.legal_documents (country_code, type, version, locale, url, published_at) VALUES
  ('NG', 'terms',   2, 'en', 'https://suskiierrand.com/en/legal/terms',   now()),
  ('NG', 'privacy', 2, 'en', 'https://suskiierrand.com/en/legal/privacy', now()),
  ('RW', 'terms',   2, 'en', 'https://suskiierrand.com/en/legal/terms',   now()),
  ('RW', 'privacy', 2, 'en', 'https://suskiierrand.com/en/legal/privacy', now())
ON CONFLICT (country_code, type, version, locale) DO UPDATE
  SET url = EXCLUDED.url,
      published_at = coalesce(public.legal_documents.published_at, EXCLUDED.published_at)
  WHERE public.legal_documents.url LIKE '%.invalid%';

UPDATE public.legal_documents
SET url = CASE type WHEN 'terms' THEN 'https://suskiierrand.com/en/legal/terms/2026-11-21'
                    ELSE 'https://suskiierrand.com/en/legal/privacy/2026-12-01' END
WHERE type IN ('terms', 'privacy') AND version = 1 AND locale = 'en'
  AND url IN ('https://suskiierrand.com/en/legal/terms',
              'https://suskiierrand.com/en/legal/privacy');
