# Audits

Claude Code audits all frontend and backend code after each Kimi Code integration milestone and before release (spec: `agent_claude_code.audit_responsibilities`).

Each audit is a dated file, `AUDIT-YYYY-MM-DD.md`, listing findings with severity, location, fix and status. Critical and high findings are fixed directly (backend) or filed for Kimi Code in `HANDOFF.md` (frontend). No audit is "closed" while a critical or high finding is open.

## Severity

| Severity | Meaning | Handling |
|---|---|---|
| Critical | Money can move wrongly, personal or biometric data can leak, auth can be bypassed, or safety features fail | Fix before the milestone is accepted; no exceptions |
| High | Security or correctness defect with a workaround, or a spec rule broken | Fix in the same phase |
| Medium | Performance, resilience or maintainability problem | Scheduled, tracked |
| Low | Style, docs, minor cleanup | Batched |

## Audit log

| Date | Scope | Critical | High | Status |
|---|---|---|---|---|
| [2026-09-17](AUDIT-2026-09-17.md) | Whole repository, at the user's request (Kimi Code mid-M3) | 0 | 2 — both **fixed**: M3.15 sign-in dead end (`e5c2f6f`), M3.18 frontend CI failing since M2 (`46cd262`) | Closed; Medium and Low items filed in `HANDOFF.md` |

## Incident records

RB-01's post-incident write-ups live here as `INCIDENT-YYYY-MM-DD.md`.

| Date | What | Severity | Status |
|---|---|---|---|
| [2026-11-30](INCIDENT-2026-11-30.md) | The health probe read all of pg_cron's history on every call and starved the Nano sandbox for about nine hours | SEV1 | Fix in PR #123 (`20261126120250`), merged 2026-11-30 and deployed to staging; sandbox purge and hand-apply pending (owner, follow-up 1) |
| [2026-12-17](AUDIT-2026-12-17.md) | Whole platform after the staging end-to-end run, at the owner's request: money, marketplace and security, Meet, apps | 0 | 3 — all **fixed**: P.1 refund resent after a timeout, C.1 country scope on sessions, disputes and ticket reads | Fixes in this audit's two PRs; Medium/Low items listed as open |
| [2026-12-18](AUDIT-2026-12-18-security.md) | Security pass before the public launch, at the owner's request: 34 measures across the database, Edge Functions, apps, web, CI, infrastructure and operations | — | Findings are recorded as what now holds; open items are kept private until the sandbox has the fixes. All fixes were merged into `main` on 2026-12-18 (#207–#212, #214, #215, #217, #218, #220). The database and function changes are on staging, the web and app changes ship with the next deploy and build, and none is on the sandbox until the owner applies them |
| [2026-12-19](AUDIT-2026-12-19.md) | What merged after the security pass (#223–#230): the money paths, the alarms and job alerts | 0 | 1, **fixed** (#232, merged and on staging 2026-12-19): A.1 a cancellation, a dispute decision or the payout run could move a job's money while its chargeback waited for finance (latent: no chargeback reaches the database today) | Also fixed: A.2–A.4. Answered by the owner 2026-12-19 and built (ADR-0060): A.6 (OD-78) and B.1 (OD-77). Open: A.5, A.7, B.2–B.5; the app findings B.6 and B.7 are in `HANDOFF.md` |
| [2026-12-19b](AUDIT-2026-12-19b.md) | What merged after that audit (#231–#235) and #236–#237 before they merged, plus a money run on staging from the customer's card to the provider's bank | 0 | 0 | Fixed on `fix/audit-2026-12-19b` (`20261219200000`, pgTAP 138): A.1 (Medium, latent) a tip's chargeback released part of a job's chargeback hold; A.2, A.3, A.4 and A.5 (Low). Filed: A.6 to A.9 (Low). For the owner: S.1, staging's Flutterwave webhook secret. S.2, an alarm for it, is a separate task |
| [2026-12-20](AUDIT-2026-12-20.md) | What a first production build would have shown, against the owner's decisions of 2026-12-15; then what an SOS does, from the button to the last row it writes, with two reviews of that fix | 0 | 2, **fixed**: R.15 on `fix/pre-release-review-fixes` (`20261220160000`, pgTAP `143`, ADR-0062), no provider could have been verified on the production project, because the only provider steps it knew included a face match no vendor can make yet; R.10 on `fix/safety-screens-say-what-works` (`20261220170000`, pgTAP `142`, the owner's decisions D1 to D5), the SOS screens promised help that nobody sends | Fixed on `fix/pre-release-cleanups` (`20261220140000`, pgTAP `141`), and the SOS findings with R.10. Six Medium: a job alert for a job the feed did not show, a pretend voice assistant in production, a country change from inside a business, the website's placeholders (its own pull request), no emergency number on Nigeria's SOS screen, and a Share live trip button that could only fail. Seven Low: the country question asked again on every return to the app, the Promos, Referrals, "No ads" and Passport leftovers, Ask Suskii's facts (R.7, and R.13 for safety), and one fallback left alone on purpose. The reviews' findings and what is still open (who works the desk while on an errand, a contact number on file, the age of the position sent) are in the audit |
| [2026-12-22](AUDIT-2026-12-22.md) | The whole platform before build 39, at the owner's request: accounts, an errand from both sides, money, safety, support, the staff console and Suskii Meet, in the app and on the website, and what production holds against what had been tested | 2, **fixed**: C1 no support ticket could be sent, C2 a naira amount could not be typed on the website | 16: 15 **fixed**, D3 Ask Suskii stays off until its tests run again and the owner sets a budget | 106 findings, 100 confirmed by a second reviewer, 1 refuted. Fixed in one round (`20261222120000` to `20261222150700`, ADR-0064 to ADR-0067). What was left, and why, is at the end of the report |

## Checklists

The frontend checklist and the backend self-audit checklist are defined in the spec (`audit_responsibilities.frontend_audit_checklist` and `.backend_self_audit`). Phase 0 adds these project-specific checks:

- No package from the ADR-0010 rejection list is present in any lockfile.
- No UI string calls held funds "escrow" (any language file).
- Money values are integer minor units with a currency code everywhere; UGX (exponent 0) formats correctly.
- Trusted contacts use the Android Contact Picker, not `READ_CONTACTS`.
- Play declarations exist for foreground service types, full-screen intent and precise location.
- Every PushKit VoIP push reports to CallKit before the handler returns.
- No client-side computation of price, commission, gateway fee, payout or referral amounts; all come from a server quote object.
- Deep links and referral attribution cannot be spoofed into a reward.
