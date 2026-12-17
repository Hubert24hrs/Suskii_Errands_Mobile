# ADR-0037: Meet tier perks, built as the safer versions

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-06 |
| Deciders | Owner, in writing (2026-12-06): OD-64 "use safer version"; OD-65 "use your recommendation (or use inmessage numbers)"; ads and paid-event fees will exist |
| Related | ADR-0036 (tiers), ADR-0026 (D6, D14, D20, D21), OD-64, OD-65, RB-20 |
| Implemented by | Migration `20261206160000_meet_perks`, pgTAP `101_meet_perks_test` |

## Decision

Every perk is asked through `private.meet_has_perk`, so moving one between tiers is a `meet.tiers` edit.

| Perk | Tier | How it is built |
|---|---|---|
| More chats | Premium 50 / Gold 100 a day (member 20) | `meet.limits.new_conversations_per_day` becomes a tier object read by `meet_allowance` |
| Profile visitors | Premium | **Supersedes D14 in part.** A visit is recorded only while the viewer does not browse privately (free, D6), kept `meet.visitors.retention_days` (30) and purged nightly, listed only while each may still see the other |
| Direct requests | Premium | Design §5.13 without Cowries: a screened note (the contact filter; a hold is refused, as the note is unsolicited); 10 a day; 7-day expiry; a decline reads "not accepted" and stops requests to that person for 30 days; recipients can turn requests off for free |
| See who liked you | Gold | `meet_likes_received`; a like back is an ordinary swipe from source `likes` |
| Rewind | Gold | Undo the latest pass within 24 hours |
| Weekly boost | Gold | 30 minutes as a spotlight card (at most two a viewer a day) and first in Nearby within its band; one free a week |
| Extra tabs | Gold | Active today (never "online now", D20), Verified, Popular (no counts shown), New here |
| Area map | Gold | Counts per city at the city's public centre, below 3 suppressed; never a person's position (D21) |
| VIP badge | VIP | On every card; its owner can hide it |
| Chat themes | VIP | Lapse to `classic` with the tier; the choice is kept |
| Read receipts | VIP | The toggle stays free (D6); *seeing* the other person's read marker needs the perk |
| Shown to more people | VIP | Ranks after "not shown recently" in the daily set and after band and boost in Nearby. It never overrides the pool's safety rules |
| Ad-free, event-fee waiver | Premium, Gold | Nothing to waive yet: ads and paid events ask `meet_has_perk` when they exist |

Errors added: `ERR_MEET_PERK_REQUIRED` (DETAIL names the perk), `ERR_MEET_NOTHING_TO_REWIND`, `ERR_MEET_BOOST_UNAVAILABLE`, `ERR_MEET_REACH_NOT_FOUND`.

## Consequences

- Paid one-off boosts (more than the weekly free one) are not built. They would be a store consumable through RevenueCat, which needs Play products first.
- The visitor list is a new record of who looked at whom. Retention and browse-privately limit it, and the DPIA row for Meet must name it before public launch.

## Notes

- **2026-12-17, audit 2026-12-14 M.3.** The area map's "below 3 suppressed" rule now also governs
  Explore's area headers (`meet_explore`'s `areas`), through one helper both call,
  `private.meet_area_counts` (`20261215120300`). Both now count only people the viewer could be
  shown as a card, so an area above the threshold no longer reveals hidden members as count minus
  visible cards. The decision above is unchanged. Branch `fix/audit-open-findings`, not yet merged.
