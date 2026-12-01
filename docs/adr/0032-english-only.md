# ADR-0032: English only, Nigerian Pidgin removed

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-01 |
| Deciders | Owner, for the client ("please remove pidgin (Nigeria English), i want only English for now in the platform"); Claude Code (how it is removed) |
| Supersedes | The "English + Nigerian Pidgin" launch-language condition in ADR-0001 and ADR-0016's bilingual copy requirement, for every country. OD-17 and OD-20 become moot |
| Related | ADR-0001, ADR-0016, ADR-0029 (Rwanda already English only), OD-17, OD-20, OD-50, migration `20261203120000_english_only`, pgTAP 95 |

## Context

Since Phase 0 the platform has shipped in two languages: English and Nigerian Pidgin (`pcm`). The
app had a language picker on the welcome screen and in Profile, the website had a language
switcher and `/pcm/...` URLs, Nigeria's country row listed `['en', 'pcm']`, and the concierge
answered in whichever of the two the customer used. The Pidgin copy was never reviewed by a native
speaker (OD-20 was never answered), and every copy change had to be written twice.

On 2026-12-01 the owner asked for English only, "for now".

## Decision

1. **Clients.** The app ships `app_en.arb` alone; the language choice is gone from the welcome
   screen and Profile. A `pcm` choice stored by an older build reads as no choice, so English shows
   without a prompt. The websites serve `/en` only; `/pcm` and `/pcm/<path>` redirect permanently
   (308) to `/en/<path>`, query kept, and hreflang lists `en` and `x-default` only.
2. **Data.** Migration `20261203120000_english_only` moves every `pcm` profile to `en`, then removes
   `pcm` from every country's `supported_languages` (NG was the only one; RW was already
   `['en']`), then removes `pcm` from `remote_config.voice_languages`. From then on
   `profiles_validate_language` refuses `pcm`, and a sign-up or `set_initial_country` asking for it
   gets the country's default, English.
3. **Ask Suskii.** Both prompt versions say "always reply in plain English", fixed replies (SOS,
   unavailable, limits) are English only, and the function records every turn as `en` whatever the
   model or an older client says.
4. **Kept, on purpose.** What reads people's own words stays bilingual: the Pidgin distress phrases
   in the concierge and the Pidgin number words in the Meet contact filter, because people in
   Nigeria will keep typing Pidgin and a safety rule must still catch it. The Pidgin rows of
   `meet_game_prompts` and the Pidgin names in `service_categories` stay as data nobody is served,
   and the `ai_*.language` CHECKs still accept `pcm` so an older build's turn is answered rather than
   refused. Applied migrations are not edited.

## Consequences

- One copy to write and review. The dash rule (`check_copy_dashes.py`) now covers one ARB file.
- Users who chose Pidgin see English on the next app or site version. Nobody is asked anything.
- Older app builds (1.4.x) still show their own Pidgin strings if the person chose Pidgin on the
  device, because those strings are inside the build; the server no longer stores or serves
  Pidgin for them. That ends when they update.
- **Bringing Pidgin back** is a new ADR: a reviewed `app_pcm.arb` and web dictionaries (OD-20's
  native-speaker review first), `pcm` added back to the country row through a config change, and
  the language picker restored. The kept data above shortens that work.
