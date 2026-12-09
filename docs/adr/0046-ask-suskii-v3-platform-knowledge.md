# ADR-0046: Ask Suskii v3 — answers about the whole platform from checked facts, and opens any listed page

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-08 |
| Deciders | Claude Code (technical lead), implementing the owner's brief: "the suskii ai should be able to know everything about the platform (suskii errands and suskii meet) and should be able to give accurate answers to customer, should be able to take customer to any page" |
| Related | ADR-0024 (concierge as an Edge Function), ADR-0032 (English only), `supabase/functions/concierge/{help,knowledge,prompt}.ts`, `20261208120800_ask_suskii_open_page.sql`, `apps/mobile/lib/features/customer/concierge_pages.dart` |

## Context

Ask Suskii v2 drafts errands and opens five kinds of page. It knows nothing about providers,
payments, withdrawals, accounts or Meet, so a question about them is answered from the model's own
guesses, which is how an assistant states a wrong fee or a feature that does not exist. The owner
asked for an assistant that knows the whole platform and can take a member anywhere.

## Decision

1. **Answers come from a fixed set of checked facts.** Seven areas (accounts, errands, providers,
   Meet, Meet plans, safety and support, navigation) were extracted from the code and each fact
   checked against it on 2026-12-08: 521 facts, including what is *not* available yet.
   `build_knowledge.py` writes them to `knowledge.ts` without evidence paths or internal notes.
2. **Retrieval is a tool, `search_help`, ranked by word overlap (BM25)** inside the function. No
   embedding model and no network call: the same question finds the same facts, it costs nothing,
   and ADR-0006 (which embedding model) stays unblocked. The v3 prompt requires a call before any
   answer about the app and forbids answering past what it returns; an amount in a returned fact
   may be quoted, any other amount is still refused by the output filter.
3. **`open_page:<key>` opens one of 42 pages** that need no id. The list is held three times on
   purpose: the function (`PAGES`), the `ai_messages` CHECK and the app's `conciergePages`, and a
   Dart test fails if the app and the migration disagree. Every page keeps its own router gate, so
   a card cannot open a provider page for a customer or Meet for someone not admitted.
4. **The page travels in the action value** rather than a new column, so `concierge_record_turn`
   and `concierge_begin_turn` keep their signatures and replay works unchanged.
5. **Versioned by `client_actions`**: only an app that sends 3 gets the v3 prompt, tool and action.
   The store app (v2) is unaffected.

## Consequences

- Facts go stale as the product changes. Rebuilding `knowledge.ts` is part of the definition of
  done for a feature that changes what members can do (CLAUDE.md maintenance table).
- Retrieval by words misses a question phrased far from every fact. The synonym table covers the
  common ones; the miss is an honest "not sure" plus the Help centre, never a guess.
- The v3 prompt has not been through the eval suite (RB-11), which needs the AI service's
  credentials. Until it has, v3 ships to staging builds only.
