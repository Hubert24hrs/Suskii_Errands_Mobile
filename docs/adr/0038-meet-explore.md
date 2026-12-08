# ADR-0038: Meet Explore, presence and distance in km

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-06 |
| Deciders | Owner, in writing (2026-12-06), with reference screenshots and answers to the four risk questions |
| Supersedes | ADR-0026 D20 ("never online now") and D21's bands for cards, both at the owner's choice after the stalking risk was explained |
| Related | ADR-0036, ADR-0037, RB-20 |
| Implemented by | Migration `20261206170000_meet_explore`, pgTAP `102_meet_explore_test` |

## Decision

1. **Explore** (`meet_explore(tab, offset, limit)`): the spotlight of everyone boosted in the caller's pool (swiped left and right), then a grid ordered **VIP, Gold, Premium, then everyone else**, each nearest first. Tabs: `nearby`, `online`, `popular`, `new_here`, `same_goal`, plus `areas` counts for the section headers. Everything shown joins today's Nearby list, so swipes stay ordinary. Members see `meet.nearby.max_per_day` new people a day; Gold (`extra_tabs`) lifts the cap.
2. **Online:** `meet_presence.last_seen_at`, written at most once a minute by the access check. A member is online within `meet.presence.online_minutes` (5), and the Online tab lists anyone seen within `recent_minutes` (60).
3. **Distance in whole km**, measured between ~1 km cells (geohash-6 centres). The raw position is never stored, and the distance is never shown as less than 1 km.
4. **Basics** (height, kids, smoking, drinking, work, education, ethnicity, star sign) and **languages** through `meet_set_basics`. Ethnicity needs the `meet_sensitive_data` consent (D5).
5. **Moods** last 24 hours (`meet_set_mood`, catalogue `meet.moods`).
6. **Featured** row on Chats (`meet_featured`) and the **Activity** counts (`meet_activity_counts`), which are free. Listing likers and visitors stays with their perks.
7. Not built, by the owner's choice: "connect outside the app" (WhatsApp). The contact filter stands.

The star-sign card in the app shows Love / Fun / Friendship. The owner dropped "Sex" to stay within Play policy.

## Consequences

- "Online" plus km lets someone check whether a person is around and roughly where. The ~1 km cell and the 1 km floor limit this, but they do not remove it. The DPIA must record this before public launch.
- Paid one-off boosts (30/45/60 minutes) still need Play consumables and the RevenueCat purchase path.
