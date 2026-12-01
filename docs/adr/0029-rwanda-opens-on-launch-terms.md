# ADR-0029 — Rwanda opens on Nigeria's launch terms, in English

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-01 |
| Deciders | Owner, for the client; Claude Code |
| Supersedes | ADR-0001's "Rwanda … need[s] a language before [it is] credible", **for Rwanda only**. ADR-0001 otherwise stands |
| Related | ADR-0025 (direct payment), OD-54 … OD-59, RB-08, `docs/research/country-packs/RW.yaml` |

## Context

On 2026-12-01 the owner asked for Suskii Errands to be "available for the people of Rwanda", after
being told the three things in the way: Law 058/2021 requires registration with NCSA before
processing Rwandans' data and NCSA's certificate to store it outside Rwanda; the database had no
Rwanda at all, so the apps placed every Rwandan in Nigeria for good; and RWF was missing from the
web's money input and the admin console's money display. The owner files the NCSA registration in
parallel and asked for the build now.

ADR-0001 had put Rwanda in the next wave, needing a language first. 21% of Rwandan adults read
English, 41% in Kigali (2022 census) [S], so an English-only app reaches a minority, and the owner
accepted that.

## Decision

Rwanda (`RW`) gets a country pack on Nigeria's launch terms, built as migration
`20261201120000_rwanda_country_pack`:

- **Direct payment** (ADR-0025) and **email and Google sign-in**: no gateway and no SMS vendor serve
  Rwanda, and neither is needed for these terms.
- **RWF, exponent 0** [V], added to `public.currencies`.
- **English only.** Kinyarwanda waits for a later decision.
- **The 30 districts as service areas**, as Nigeria's states are, all in `Africa/Kigali`.
- **The same terms and privacy pages as Nigeria** (owner), which makes the pack complete. Their
  text is still written for Nigeria; OD-54 tracks a Rwanda-aware version.
- **Meet v5 held off in Rwanda** by a `meet.v5` country flag row, whatever the global rollout
  does, until counsel clears it (OD-58). That row gates only the v5 social layer. **Today's group
  meet-ups are not gated by country**: the home screen's Suskii Meet button and `create_meetup` /
  `join_meetup` serve any signed-in person within their own country, so Rwandan accounts can see,
  create and join Rwandan meet-ups from the first sign-up. Holding those off too needs a new
  per-country gate in the meetup RPCs and the app, which is an owner decision (OD-58).
- **Disabled on arrival.** `beta` and `live` remain the admins' four-eyes approval (RB-08). The
  migration's job is to leave `country_pack_gaps('RW')` empty so that the approval is all that
  is left.

The clients learn Rwanda in the same change: the app and the website detect it (network, SIM,
`Africa/Kigali`, region), the app normalises `07…` numbers to `+2507…`, the website's money input
and the admin console's money display know RWF has no minor unit, and the SOS sheet shows
Rwanda's emergency numbers from the pack. App 1.4.1 carries this to phones.

## Consequences

- A Rwandan phone or browser is placed in Rwanda **once RW is `beta` or `live`**. Until then the
  server ignores a sign-up country that is not open, and the clients fall back to Nigeria, as they
  always have for an unserved country. So the order in the owner's steps matters: Rwanda goes
  `beta` **before** the Play listing reaches Rwanda (OD-57).
- People in Rwanda who already signed up are Nigerian accounts, and nothing can move a profile's
  country (OD-57).
- The legal position is the owner's risk, knowingly taken: data stored in London (OD-15) without
  NCSA's certificate (OD-55), and pages that speak of naira and Nigerian law (OD-54).
- Price guardrails exist only in the dev seed, as Nigeria's do (OD-23).
