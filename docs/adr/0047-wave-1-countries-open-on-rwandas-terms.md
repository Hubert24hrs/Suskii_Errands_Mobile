# ADR-0047 — Ghana, Kenya, Uganda, South Africa and Côte d'Ivoire open on Rwanda's terms, paying in the app

| | |
|---|---|
| Status | Accepted |
| Date | 2026-12-09 |
| Deciders | Owner, for the client; Claude Code |
| Extends | ADR-0029 (Rwanda opens on launch terms) to five more countries. ADR-0029 stands for Rwanda |
| Supersedes | ADR-0001's wave plan ("NG live; KE, GH, ZA, UG beta" once each pack is verified, OD-14), for these countries: they open before their packs are verified, on the owner's written risk acceptance |
| Related | ADR-0030 (Rwanda follows the global Meet rollout), ADR-0032 (English only), ADR-0033 (owner accepts counsel risk), ADR-0034 (Flutterwave in-app payments), ADR-0041 (payment methods per country); OD-14, OD-68 … OD-71; RB-08; R-36; `docs/research/country-packs/{GH,KE,UG,ZA,CI}.yaml` |

## Context

On 2026-12-09 the owner decided to open Suskii Errands to Ghana (GH), Kenya (KE), Uganda (UG) and
South Africa (ZA), first on staging and then on the live app, and later the same day added Côte
d'Ivoire (CI). The owner accepted the data-protection and regulatory risk in writing, as for Rwanda
(ADR-0029) and Meet (ADR-0033).

The four had existed since 2026-10-24 (`20261024150000`) as `disabled` packs with one city each and
the go-live check reporting six gaps: payment methods, payment, payout and SMS providers, terms and
privacy. Côte d'Ivoire did not exist at all, and XOF was not in `public.currencies`. Rwanda had
opened on direct payment and was moved to in-app payment by configuration later (ADR-0034); the
owner asked for these five to open taking payment in the app through Flutterwave from the start
(owner, 2026-12-09: payments and payouts go through Flutterwave in every country added later).

## Decision

Migration `20261209130000_wave1_country_packs`, in Rwanda's shape:

1. **Disabled on arrival.** `beta` and `live` remain the admins' four-eyes approval (RB-08), exactly
   as for Rwanda. The migration leaves `country_pack_gaps` empty for all five, so that approval is
   all that is left.
2. **In-app payment through Flutterwave**: `payment_mode` `in_app`, `payment_providers` and
   `payout_providers` `["flutterwave"]`. **Email and Google sign-in**: no SMS vendor is contracted in
   any of them.
3. **Payment methods are only what Flutterwave documents without contradiction** (developer.flutterwave.com,
   read 2026-12-09):

   | | Methods | `payment_options` | Why not more |
   |---|---|---|---|
   | KE | M-Pesa, card | `mpesa,card` [V] | No KES bank transfer collection |
   | UG | MTN and Airtel mobile money, card | `mobilemoneyuganda,card` [V] | — |
   | GH | card | `card` [V] | Mobile money exists [V] but the page spells its checkout value two ways (OD-71) |
   | ZA | card | `card` [V] | `account` and `1voucher` need enabling on the account; bank-account refunds unsupported [V] |
   | CI | card | `card` [V] | `mobilemoneyxof` / `mobilemoneyxaf` swapped between the page's own tables (OD-71) |

4. **Payouts**: Flutterwave transfers support all five currencies [V]. Only Kenya's mobile money code
   is documented (`MPS`, M-Pesa), so Kenya is the one country with a mobile money operator, and
   `add_payout_account` normalises a Kenyan local number (07…/01…) to 254… as it does Rwanda's.
   Elsewhere a mobile money rail is refused until the codes are settled. Bank payouts are configured
   everywhere, but **Ghana and Uganda need a branch code and South Africa a `meta` block (email,
   address, mobile) that the payments worker does not send yet**, and Kenyan M-Pesa transfers may
   need sender details in `meta`. Those are payments-worker work after a test-mode transfer per
   country (OD-71, RB-04), not configuration.
5. **Withdrawal limits per country** [A]: the research packs' own figures for GH, KE, UG and ZA, and
   Nigeria's converted for CI (OD-63's method).
6. **The same terms, privacy, Meet guidelines and child-safety pages as Nigeria and Rwanda** (OD-68).
7. **SOS numbers** from official sources where one was readable, and secondary ones only when more
   than one agreed; every number and its source is in the country's yaml. Nothing single-sourced is
   in the pack.
8. **Meet follows the global rollout**, as Rwanda's does (ADR-0030): no `meet.v5` country row, the
   two Meet pages, and `meet.photos.auto_approve`, which together are what
   `private.meet_country_ready` asks before the global row admits a country. Their being in
   `meet_launch_countries` follows from going `live`, as for any country; Nigeria and Rwanda are
   named there only because the owner named them on 2026-12-01.
9. **Côte d'Ivoire**: XOF (exponent 0 [V]), calling code 225 with ten-digit national numbers that
   keep their leading 0 [V], ten cities in `Africa/Abidjan`, national ID and passport [A], commission
   at the owner's 10%. **English only** (ADR-0032), though French is the official language: French is
   OD-69, not a locale added here.

The clients learn the same in the same change: the app and the website detect Côte d'Ivoire
(network, SIM, `Africa/Abidjan`, region); the maps open on each country rather than in Nigeria; the
app and the website accept a Kenyan M-Pesa number in local form; the admin console's money display
reads the shared exponent table, which knows XOF (its own copy did not, the RWF bug's twin); the
concierge's amount filter and redaction know CFA francs and +225 numbers. No new SOS label was
needed: every number uses one of the six the apps already translate.

## Consequences

- **The legal position is the owner's risk, knowingly taken**, and the registrations are the
  owner's to file in parallel (OD-70): Ghana's Data Protection Commission (Act 843), Kenya's ODPC
  (Data Protection Act 2019), Uganda's PDPO (annual registration, applies offshore), South Africa's
  Information Regulator (Information Officer registration; prior authorisation for criminal-behaviour
  information) plus PASA TPPP registration for holding funds (OD-12), and Côte d'Ivoire's **ARTCI**
  under **Law 2013-450** (prior declaration, and prior authorisation for biometric data and transfers
  abroad). The database is in London (OD-15) and the pages speak of Nigeria (OD-68). R-36.
- Going `beta` before the Play listing reaches a country still matters (OD-57's lesson): a phone in
  a country the server does not serve is placed in Nigeria for good.
- Payment can be taken in all five as soon as a country is `beta`. Paying providers out is expected to
  work only to Kenyan M-Pesa and Ivorian bank accounts, both untested, until the payments worker sends
  the per-country fields; Kenyan bank transfers also need Flutterwave to enable them. A payout the
  gateway refuses is handled by RB-04. **Do not take a country `live` before one test-mode payout
  there has succeeded.**
- Ask Suskii still says Suskii is open in Nigeria and Rwanda, which stays true until an approval
  lands. Its knowledge base needs these countries the day one goes `beta`.
- Price guardrails exist only in the dev seed (OD-23).
