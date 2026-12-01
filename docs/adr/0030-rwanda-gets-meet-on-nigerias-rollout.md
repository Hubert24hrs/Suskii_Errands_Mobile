# ADR-0030: Rwanda gets Meet on Nigeria's rollout

- **Status:** Accepted (2026-12-01)
- **Supersedes:** the "Meet v5 held off in Rwanda" bullet of [ADR-0029](0029-rwanda-opens-on-launch-terms.md)
- **Decided by:** owner, 2026-12-01: "I want Rwanda to access the meet too and all features too"

## Decision

Rwanda has every feature Nigeria has, Meet included:
- **Meet v5** follows the global `meet.v5` rollout in Rwanda exactly as in Nigeria. Migration `20261201120100_rwanda_meet_follows_global` removes the Rwanda override row that `20261201120000` wrote. Rwandan testers see Meet when testers do, and everyone sees it when it goes general.
- **Today's group meet-ups** stay open in Rwanda. They never had a country gate.

OD-58 is decided on this.

## Consequences

- Meet's adult and child-safety obligations apply in Rwanda from the moment Meet reaches Rwandan users: 18+ check-in, guidelines, the CSAE page and moderation. They are the same controls as in Nigeria. [A] Whether Rwandan law adds anything for an 18+ social feature is a counsel question, carried on OD-55 with the NCSA registration.
- Moderation must cover Kinyarwanda. The contact filter and the text rules are English and Pidgin only (OD-50), so Kinyarwanda text passes the automated checks and reaches people only through reports. Meet moderators need a Kinyarwanda reader before Meet goes general in Rwanda. [A]
- `meet_guidelines` and `child_safety` legal-document rows for RW are needed alongside NG's. M1-PR13 inserts NG's; RW's follow the same URLs.
