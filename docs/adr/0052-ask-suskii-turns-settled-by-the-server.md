# ADR-0052: Ask Suskii turns are settled by the server, never by the caller

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-18 |
| Deciders | Owner (security pass of 2026-12-18: "per-user usage limits on any feature that calls a paid AI model … enforce the cap on the server"); Claude Code for the design |
| Supersedes | ADR-0024's clause "**Every database call is made as the customer**", for the two calls that settle a turn. Everything else in ADR-0024 stands, and so do ADR-0006 and ADR-0012 |
| Related | `20261103120200_ai_usage` (allowance, budget, settlement), `20261218120000_concierge_settle_server_only`, ai-design §4.2, RB-11 |

## Context

A concierge turn has three database steps:

1. `concierge_begin_turn` reserves the turn against the person's allowance and the platform's AI budget.
2. The model answers.
3. The turn is settled. Either `concierge_record_turn` stores the reply together with the tokens the model reported, or `concierge_release_turn` gives the reservation back when the turn failed.

ADR-0024 made every one of those calls as the customer. Its reason was that RLS and the function grants then apply exactly as they do to the app.

That holds for reading and for reserving. It does not hold for settling. The settling calls take the token counts as arguments, and the counts are what the allowance, the cost and the platform budget are computed from. A call any signed-in session may make is a call whose arguments the session chooses. So the counts the whole spend control rests on were figures a caller could state for themselves.

## Decision

1. **The function settles turns, not the caller.**
   - Recording and releasing are `gateway_concierge_record_turn` and `gateway_concierge_release_turn`. Each takes the person as its first argument, `p_user_id`.
   - Only `service_role` may call them. They are revoked from `PUBLIC`, `anon` and `authenticated`, which is the pattern `consume_geocode_quota` already uses.
   - The old client-callable `concierge_record_turn` and `concierge_release_turn` are dropped.
2. **Identity comes from the verified session.**
   - The concierge Edge Function makes these two calls through its service-role client, with `p_user_id` set to `ctx.userClaims.id`.
   - The binding adds the identity, not the handler, so nothing in a request body can name the person.
   - Each function still checks that the conversation belongs to that person.
3. **Everything else stays as the customer.**
   - `concierge_start`, `concierge_begin_turn` and every tool run on the customer's own client, under RLS.
   - A model that is talked into calling a tool still reaches only what the customer could reach.
   - Moving begin to the server too would gain nothing. Calling it directly can only spend the caller's own allowance, and once nobody but the server can settle or release, every limit it applies holds.
4. **The settlement trusts no figure.**
   - `private.ai_settle` clamps each count it is given well above anything one real turn can use. One turn is at most six model calls of at most 600 output tokens each. The clamps are 1,000,000 input and 100,000 output and thinking.
   - It clamps a row's running totals too.
   - New `NOT VALID` CHECKs on `ai_usage` bound the totals. The clamps make them unreachable from a settlement, because a CHECK firing there would roll back a reply the model had already been paid for.

## Consequences

- The allowance, the per-minute and per-conversation limits, and the platform budget now count only what the server observed.
- Contracts: two client-callable functions are removed. That is MAJOR, even though no app or website ever called them directly; only the Edge Function did.
- **Deploy order.** `_deploy-supabase` applies migrations before it deploys functions. For the minute between the two steps, the deployed function answers a turn with `ERR_INTERNAL`, and the app offers the form. A sandbox upgrade applies the migration and deploys `concierge` back to back.
- **Tests.**
  - The pgTAP suites stand in for the function with a `SECURITY DEFINER` helper that settles for the acting person.
  - `70_ai_usage_test` asserts that a signed-in session is refused (42501), that the service role must name a person who owns the conversation, and that absurd counts settle at the ceilings.
  - The Deno suite fails if a settling call ever goes through the customer's client.
