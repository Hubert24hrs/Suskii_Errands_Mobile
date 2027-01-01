-- What one answer of Ask Suskii may use (20261223190000). Two look-ups and the answer are three rounds
-- of about 4,300 tokens each; below that the person reads "isn't available right now" instead.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SET LOCAL search_path = extensions, public;
SELECT plan(3);

SELECT is((private.ai_limits() ->> 'max_input_tokens_per_turn')::integer, 20000,
  'one answer has room for two look-ups and a second try');
SELECT is((private.ai_limits() - 'max_input_tokens_per_turn'),
  '{"max_input_tokens_per_call": 5000, "max_output_tokens_per_turn": 800, "cooldown_seconds": 3}'::jsonb,
  'one round has room for the instructions and more than the last few messages');
SELECT ok((SELECT (value ->> 'daily_micros')::bigint = 2000000 AND (value ->> 'monthly_micros')::bigint = 25000000
           FROM public.remote_config WHERE key = 'ai.budget' AND country_code IS NULL),
  'the money for everybody together is as it was: 2 dollars a day, 25 a month');

SELECT * FROM finish();
ROLLBACK;
