-- English only (owner, 2026-12-01: "please remove pidgin (Nigeria English), i want only English for
-- now in the platform"; ADR-0032). Nigerian Pidgin (`pcm`) leaves every country's supported
-- languages, so it is no longer something a profile can hold, a sign-up can ask for or a client
-- can be offered.
--
-- Order matters: `private.profiles_validate_language` checks a profile's language against its
-- country's list on every UPDATE OF language, so the profiles move to English while `pcm` is still
-- listed, and only then does the list shrink. Nothing re-validates existing profiles when a
-- country's list changes, which is why the profiles go first rather than relying on a check.
--
-- Kept on purpose:
--   * The Pidgin rows of `meet_game_prompts` and the Pidgin names in `service_categories`: data
--     nobody is served once no profile reads `pcm`, and the way back if the owner reverses this.
--   * The Pidgin number words in the Meet contact filter and the Pidgin distress phrases in the
--     concierge: they read what people type, and people in Nigeria will keep typing Pidgin.
--   * `ai_conversations.language` / `ai_messages.language` history and their CHECKs: old app
--     builds still send `pcm`, and refusing it would fail their turn rather than answer it.

UPDATE public.profiles SET language = 'en' WHERE language = 'pcm';

UPDATE public.countries
SET supported_languages = array_remove(supported_languages, 'pcm')
WHERE 'pcm' = ANY (supported_languages);

-- Voice availability served on the bootstrap: English only.
UPDATE public.remote_config
SET value = value - 'pcm'
WHERE key = 'voice_languages' AND value ? 'pcm';
