# ADR-0033: The owner accepts the counsel risk on OD-37, OD-38 and OD-42 for Meet

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-03 |
| Deciders | Owner, for the client, in writing (quoted below) |
| Supersedes | Nothing. OD-37, OD-38 and OD-42 move from `Open` to `Resolved (owner risk acceptance)`; their defaults ship unchanged |
| Related | ADR-0026 (D5, D23), ADR-0031, OD-37, OD-38, OD-42, RB-17, readiness item `counsel_od37_od38_od42` |

## Context

Meet's m1 readiness (ADR-0026 D23) holds `meet.v5` at testers-only until every m1 item is
ticked. One of them, `counsel_od37_od38_od42`, waits for counsel on three questions:

- **OD-37**, age assurance: a self-declared date of birth plus Play's Restrict Minor Access,
  device integrity, a 365-day device bar for a refused minor and immediate discovery holds on
  underage reports. A self-declared date alone may be judged "easily circumvented".
- **OD-38**, whether Nigeria may store the optional "show me" (orientation-revealing)
  preference at all, given the Same Sex Marriage (Prohibition) Act 2013 `[S]`.
- **OD-42**, the child-safety escalation route (which authority), the CSAE contact and the
  evidence-retention law.

No counsel has been engaged. The owner was told on 2026-12-02 that the item stays open until
counsel answers or the owner accepts the risk in writing.

## Decision

The owner wrote on 2026-12-03: "for the lawyer review, accept the risk in writing".

1. The three defaults ship as built: OD-37's layered age assurance, OD-38's optional,
   consented, never-displayed "show me" stored apart from the profile, and OD-42's
   `childsafety@suskiierrand.com` contact with RB-17's preserve, ban and same-day escalation
   to the owner.
2. `counsel_od37_od38_od42` is ticked with the note "Owner risk acceptance, ADR-0033" rather
   than a counsel reference, so the record shows what answered it.
3. The risk is the owner's, not counsel's sign-off. Engaging counsel later is still advised,
   and any answer that differs supersedes this ADR.

## Consequences

- OD-38 carries the highest exposure: if Nigerian counsel later says the preference may not be
  stored, `seeking` is dropped and discovery runs on intent and age (one hidden control in the
  app and a data purge), as OD-38 already describes. Claude Code recommended asking counsel on
  OD-38 first.
- OD-42's reporting route stays "escalate to the owner the same day" (RB-17) until an authority
  is confirmed; the CSAE contact is real once the mailbox routes.
- Nothing in the code changes. Only the register, this ADR and the readiness tick change.
