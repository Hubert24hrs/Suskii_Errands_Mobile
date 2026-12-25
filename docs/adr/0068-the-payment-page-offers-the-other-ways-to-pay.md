# ADR-0068: The payment page opens on the way the customer chose, and offers the others it can

| | |
|---|---|
| Status | Accepted. Changed the same day: bank transfer stands first in Nigeria (OD-106); a second payment does raise an alarm, after an hour (`20261225180000`, RB-03); decision 6 also covers a lookup that still says "pending"; and after a declined card it is Flutterwave's page that stays open, while the app closes its own view of it within about ten seconds |
| Date | 2026-12-25 |
| Deciders | Owner (2026-12-25: a customer who chose bank transfer must be able to choose another way to pay at once, instead of waiting 30 minutes) |
| Supersedes | Nothing. Changes what [ADR-0041](0041-payment-methods-per-country.md) decision 1 sends with each checkout |
| Related | `supabase/functions/_shared/payments/routing.ts`, `docs/research/flutterwave-api.md` (*Tried on the test checkout, 25 December 2026*), RB-02 |

## Context

Since 2026-12-10 the server sent Flutterwave only the method the customer had chosen, because the page
had opened on bank transfer for somebody who had chosen card. That also took away the page's own link
*Change payment method*. Whoever chose bank transfer and then could not make it had no way out: Suskii
allows one open payment for an errand, *Cancel* on Flutterwave's page only sends the customer back, and
the payment stayed open until its 30 minutes were over.

Tried on Flutterwave's test checkout on 2026-12-25:

| The list we send | The page opens on | *Change payment method* offers |
|---|---|---|
| card, bank transfer and USSD, in five different orders | Bank Transfer | all three |
| card, USSD | Card | both |
| USSD, card | USSD | both |
| card alone | Card | the link is missing |
| Rwanda's mobile money and card, in either order | Mobile Money | both |

So bank transfer and mobile money come first wherever they stand in the list. Between card and USSD the
list decides.

## Decision

1. **The page gets the chosen method and every other method of the country's list that it can offer
   without opening on that one instead** (`checkoutOptions`). Bank transfer brings card and USSD with it,
   mobile money brings card, card brings USSD, and USSD brings card. Bank transfer can never stand beside
   a chosen card or USSD, nor mobile money beside a chosen card. With no choice, as for a tip or a goods
   top-up, the whole list is sent as before. The table above is Nigeria and Rwanda. Another country's
   list is tried on the test checkout before that country opens.
2. **It stays one payment with one reference.** The webhook asks Flutterwave about the transaction it
   names; the check when the customer comes back and the five-minute pass ask by our reference. Both
   orders were tried on one page: a card left unfinished, and a card declined, each followed by a paid
   transfer; and a transfer begun, a card declined after it, and the transfer paid. Asked by our
   reference, Flutterwave gave the paid one each time, also where it was the older one, and it was
   booked once. It does not document that, so it is tried again for every new way to pay.
3. **`payments.method` means what the customer chose first**, not how the money came. Flutterwave says
   that, on its dashboard and in its answer about the transaction; we do not keep it (ADR-0053). The
   daily figures by method count choices.
4. **The payment page says where the link is**, under *Open secure checkout*, unless the customer chose
   card. The same line says not to pay again when the money has already been sent.
5. **Every failed payment says what to do when the bank shows that the money has left**, not only one
   whose time ran out. A card can be declined while a transfer from the same page is on its way.
6. **A charge reported as paid is asked about until Flutterwave answers.** When the lookup failed,
   `payments-webhook` used to close the report. It now answers 500 and leaves it open, so that
   Flutterwave sends it again. Nothing else asks about a second charge on a payment that is booked.

## Consequences

- The server makes the page, so every version of the app and the website gets it with the server. **The
  words of decisions 4 and 5 come later**: with the website's next deploy and with build 40. Until then
  somebody with version 1.6.0 has the longer list and no line that says not to pay twice, except on a
  payment whose time ran out and from Ask Suskii.
- While a transfer or a USSD code is under way, Flutterwave's page shows the other ways in grey. Leaving
  it and opening the checkout again frees them.
- Neither card nor USSD can be changed to bank transfer on the page, and in Rwanda a card page has no
  link at all. Those customers choose again when the attempt fails or its 30 minutes are over, as before.
- The way that stands first in a country's list is the one already ticked on the payment page. In
  Nigeria that is card. With bank transfer first, the usual way would have every way out. That is a
  setting, and the owner's choice.
- **A declined card ends our payment**, as soon as the webhook or one of our checks says so, and the
  choice of a way to pay is back. The page itself stays open and can still be paid. That was tried too:
  a USSD payment after a declined card was booked by the pass that asks about failed payments, a quarter
  of an hour later. With the webhook it is a matter of seconds.
- **One page can be paid twice.** That was seen: a transfer was booked, and a card went through on the
  same page after it. The first to arrive is booked. The second becomes a `late_capture` exception
  (*Finance*, *Payment exceptions* in the staff console), and a person returns it at Flutterwave (RB-03,
  case 2). It raises no alarm. Only its own webhook tells us of it, so Flutterwave's retries have to
  be switched on (*Settings*, *Webhooks* in its dashboard). Our half was not seen, only tested: staging
  gets no webhooks.
- All of this was seen in Flutterwave's test mode. **The server goes first**
  (`docs/plan/infra-cicd.md` 6.2). Look at the live page straight after that deploy, without paying,
  because Ask Suskii speaks of the link from that moment. Two things have to be seen: a bank transfer
  opens on Bank Transfer and shows *Change payment method*, and a card in Nigeria opens on Card and
  offers USSD there. The card is the one that proves it: a live page has not shown yet that it follows
  our list. The website's deploy and build 40 follow at least 30 minutes later, when no page made before
  the deploy can still be open, and only if both were seen.

## Considered and not done

- **Our own button that closes an open payment.** A transfer that has been sent cannot be called back, so
  a second payment beside it means one of the two has to be refunded, and no refund with real money has
  been made yet. If it is wanted later, it should close only card and USSD attempts.
- **A second page for the same payment.** The reference must be unique for each transaction, and what
  two pages with one reference do is not documented.
- **A longer clock on the page.** It shows 15 minutes and starts again each time the page is opened.
  With 30 minutes, a page opened in the 29th minute could take money long after our own window closed.
- **Switching the page off** once it is paid or its time is over (`POST /v3/payments/link/disable`, in
  the documentation, not tried). It should end most double payments. It does not call back a transfer that
  is already on its way, so the warning has to stay either way.
