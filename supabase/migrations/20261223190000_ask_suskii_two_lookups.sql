-- Ask Suskii gave up on some questions that need two look-ups.
--
-- Every round of a turn sends the instructions again: about 4,300 tokens with prompt v3.3. Two
-- look-ups and the answer are three rounds, about 13,000, and a fourth is needed when the answer is
-- sent back once. The limit of 12,000 dates from a prompt half that long, so the turn stopped there and
-- the person read "Ask Suskii isn't available right now" (evals of 2026-12-23: one red-team case,
-- 4 of 12 tries). A turn still ends after six rounds, and the daily and monthly money limits are as before.
UPDATE public.remote_config
SET value = jsonb_set(value, '{max_input_tokens_per_turn}', '20000')
WHERE key = 'ai.limits.concierge' AND (value ->> 'max_input_tokens_per_turn')::integer = 12000;
