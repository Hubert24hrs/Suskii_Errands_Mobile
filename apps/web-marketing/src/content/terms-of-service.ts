/**
 * The published terms of service, version 2. They replace the terms of 21 November 2026, which
 * were written for direct payment (ADR-0025). What changed: every job is paid in the app through
 * Flutterwave and Suskii holds the money until the job is done (ADR-0034); the customer pays a 5%
 * service charge (ADR-0040), kept when the customer cancels and refunded when the provider cancels
 * or a dispute finds the provider or Suskii at fault (ADR-0054); the provider pays a 10% commission;
 * a paid job with no progress for 48 hours goes to support (ADR-0056); chargebacks (ADR-0055) and
 * dispute evidence (ADR-0058); until the apps can cancel a paid job, the customer asks for it in a
 * dispute or through support and an officer decides it as a cancellation (ADR-0054), and a provider
 * on an ordinary job, who has no dispute button, goes through support; providers are verified by
 * an identity document a person checks; SOS reaches Suskii's staff only; referrals pay nothing;
 * Nigeria and Rwanda. Published on the same basis as version 1 (OD-34).
 *
 * Two dates, both the day the page goes up (owner, 2026-12-21, OD-80). TERMS_EFFECTIVE_DATE is when
 * these terms apply and TERMS_PUBLISHED_DATE is the page's "Last updated" date. Payment in the app
 * starts when version 1.6.0 is published; every account on it is created new and agrees to these
 * terms at sign-up, and an account created earlier keeps the terms of 21 November 2026 until it
 * stops working, readable at /en/legal/terms/2026-11-21 (terms-of-service-2026-11-21.ts). The
 * legal_documents rows for this version are published by 20261221140000_legal_documents_v2.sql,
 * which also points the version 1 rows at that page. English only, like the whole site.
 * No dashes as punctuation in the copy.
 *
 * 23 December 2026, for version 1.6.0 and before Meet opens to everyone: the sentences the owner
 * approved for it (OD-91), and both dates are that day. 20.6 names "Report or block", 22.2 says Meet
 * is open wherever Suskii is, and 22.4 says photos are checked before anybody else sees them
 * (ADR-0065).
 */

import type { PolicySection } from './privacy-policy';

/** The date these terms take effect: the day they went up on the website (OD-80). */
export const TERMS_EFFECTIVE_DATE = '23 December 2026';

/** The day this text went up on the website, shown as "Last updated". Set it when you deploy. */
export const TERMS_PUBLISHED_DATE = '23 December 2026';

export const termsOfService: { updated: string; sections: PolicySection[] } = {
  updated: TERMS_PUBLISHED_DATE,
  sections: [
    {
      heading: '1. About these terms',
      blocks: [
        {
          kind: 'p',
          text: `These terms take effect on ${TERMS_EFFECTIVE_DATE}. They apply to every account created in version 1.6.0 of the app or later, and to every account created on the web app from the day that version is published. An account created before then keeps the terms of 21 November 2026 until it stops working; you can read them at suskiierrand.com/en/legal/terms/2026-11-21.`,
        },
        {
          kind: 'p',
          text: '1.1 These terms are the agreement between you and Faberon Group Technologies Limited, which runs Suskii ("Suskii", "we", "us"). They cover the Suskii : Errands & Meet app, the website at suskiierrand.com and the web app at app.suskiierrand.com.',
        },
        {
          kind: 'p',
          text: '1.2 By creating an account or using Suskii, you agree to these terms. If you do not agree, do not use Suskii.',
        },
        {
          kind: 'p',
          text: '1.3 These documents are also part of the agreement:',
        },
        {
          kind: 'list',
          items: [
            'the privacy policy, at suskiierrand.com/en/legal/privacy, which explains how we handle your personal data;',
            'the Suskii Meet community guidelines, at suskiierrand.com/en/legal/meet-guidelines, if you use Meet;',
            'our child safety standards, at suskiierrand.com/en/legal/child-safety.',
          ],
        },
        {
          kind: 'p',
          text: 'If one of them conflicts with these terms about money, these terms apply.',
        },
        {
          kind: 'p',
          text: '1.4 Some clauses apply only in one country. A clause that starts "In Nigeria" or "In Rwanda" applies only to accounts in that country.',
        },
        {
          kind: 'p',
          text: '1.5 These terms are in English.',
        },
      ],
    },
    {
      heading: '2. Who we are',
      blocks: [
        {
          kind: 'p',
          text: '2.1 Suskii is run by Faberon Group Technologies Limited, a company registered in Nigeria with registration number RC 10021233. "Suskii" and "Suskii Errands" are our trading names.',
        },
        {
          kind: 'p',
          text: "2.2 When you pay for a job in the app, you pay us, as the provider's payment collection agent (section 5.4).",
        },
        {
          kind: 'p',
          text: '2.3 We are the data controller for the personal data we handle in Suskii. The privacy policy explains what we collect, why, and your rights.',
        },
      ],
    },
    {
      heading: '3. Words we use',
      blocks: [
        {
          kind: 'list',
          items: [
            'Customer: someone who posts a request for a job.',
            'Provider: an independent person or business that offers to do jobs and that we have verified.',
            'Job (also "errand"): the work a customer and a provider agree in the app.',
            'Agreed price: the price on the offer the customer accepts. It is the price for the job.',
            "Service charge: the customer's fee for using Suskii, 5% of the agreed price.",
            'Commission: our fee from the provider, 10% of the agreed price.',
            'Goods money: money a customer pays in advance for goods the provider buys for them on a shopping job.',
            'Held: money paid in the app that we keep, and do not pay out, until the job is finished and the hold period in section 7 has passed.',
            'Balance: money we owe a provider that has been released and not yet paid out.',
            'Suskii Meet ("Meet"): the part of the app for meeting new people. Section 22 applies to it.',
          ],
        },
      ],
    },
    {
      heading: '4. Who can use Suskii',
      blocks: [
        {
          kind: 'p',
          text: '4.1 You must be 18 or older to use any part of Suskii, as a customer, a provider or a Meet member.',
        },
        {
          kind: 'p',
          text: '4.2 One account per person. Keep your password, your sign-in codes and your device secure. You are responsible for what happens on your account, unless it was used without your permission and you were not at fault.',
        },
        {
          kind: 'p',
          text: '4.3 Give true information about yourself, including the mobile number you give when you sign up. We verify providers before they can take jobs (section 16). We do not ask customers to prove their identity.',
        },
        {
          kind: 'p',
          text: '4.4 Your account country. Your account belongs to one country, Nigeria or Rwanda. It decides your currency (naira or Rwandan francs), how you can pay, the rules that apply and the emergency numbers the app shows. You can change your country in the app, but not while you have an open request (including one still waiting for offers), a job that has not yet been confirmed, or an offer waiting for an answer. A member of a business account can move only to the country of the business.',
        },
        {
          kind: 'p',
          text: '4.5 Business accounts. A business can register to order jobs, to provide them, or both. The person who registers it must be authorised to act for it. The business is responsible for its members and vehicles and for what they do on Suskii. We verify a business before it can make offers.',
        },
        {
          kind: 'p',
          text: '4.6 Suskii is available only in Nigeria and Rwanda. If you use it from anywhere else, you do so at your own risk.',
        },
      ],
    },
    {
      heading: '5. How Suskii works',
      blocks: [
        {
          kind: 'p',
          text: '5.1 Suskii is a marketplace. Customers post requests. Independent providers nearby send offers, and the customer and a provider can negotiate the price. When the customer accepts an offer and pays for it, the job is agreed at that price.',
        },
        {
          kind: 'p',
          text: '5.2 The contract for the job is between the customer and the provider. We are not a party to it, we do not employ providers, and we are not the seller of goods a provider buys for you.',
        },
        {
          kind: 'p',
          text: '5.3 What we do: we run the app; we take payment from the customer and hold it; we pay the provider when the job is done; we handle cancellations, refunds and disputes as these terms describe; and we provide support and safety tools.',
        },
        {
          kind: 'p',
          text: '5.4 Paying us counts as paying the provider. When you pay for a job in the app, you have paid the provider for it, even if something later goes wrong between us and the provider. We collect and hold the money for the provider as their limited payment collection agent, and pay it to them under these terms.',
        },
        {
          kind: 'p',
          text: "5.5 Keep the job in the app. Agree the price, pay, chat and call in the app. Do not arrange or pay for a job found on Suskii outside the app (section 21). The app's record of the job (price, messages, photos, receipts, handover PINs and status) is what we use if something goes wrong.",
        },
        {
          kind: 'p',
          text: '5.6 Describe requests honestly, including anything fragile, heavy, valuable or restricted. A provider may decline a request, or cancel a job that is very different from its description (section 12 explains how a paid job is cancelled and what happens to the money).',
        },
      ],
    },
    {
      heading: '6. Prices, offers and limits',
      blocks: [
        {
          kind: 'p',
          text: '6.1 Prices are agreed in the app. The price on the accepted offer is the price for the job. Neither of you may ask for more, inside or outside the app.',
        },
        {
          kind: 'p',
          text: '6.2 We set a maximum price for each kind of job in each country, to protect customers and providers. The app does not accept an offer or counter-offer above it. There is no minimum price.',
        },
        {
          kind: 'p',
          text: '6.3 Prices are in the currency of your account country: Nigerian naira (₦) in Nigeria and Rwandan francs (RWF) in Rwanda. Amounts are rounded to the nearest kobo in Nigeria and to the nearest franc in Rwanda.',
        },
        {
          kind: 'p',
          text: '6.4 Before you pay, the app shows the full amount: the agreed price, the service charge, any goods money and any promo discount. A provider can see in the app the commission on a job and what they will receive.',
        },
      ],
    },
    {
      heading: '7. Paying for a job',
      blocks: [
        {
          kind: 'p',
          text: '7.1 Every job is paid in the app. Cash, and transfers made directly to a provider, are not accepted for jobs on Suskii.',
        },
        {
          kind: 'p',
          text: '7.2 What you pay:',
        },
        {
          kind: 'table',
          head: ['Item', 'What it is'],
          rows: [
            ['Agreed price', 'The price on the offer you accepted'],
            ['Minus any promo discount', 'Section 10'],
            ['Plus the service charge', '5% of the agreed price, worked out before any promo discount'],
            ['Plus goods money', 'Only on shopping jobs (section 8)'],
          ],
        },
        {
          kind: 'p',
          text: 'Example in Nigeria: for an agreed price of ₦5,500 you pay ₦5,775 (₦5,500 plus a ₦275 service charge). When the job is finished, the provider receives ₦4,950 (₦5,500 minus our ₦550 commission). Example in Rwanda: for an agreed price of RWF 10,000 you pay RWF 10,500, and the provider receives RWF 9,000.',
        },
        {
          kind: 'p',
          text: '7.3 How you pay. Payment is taken by our payment processor, Flutterwave, on its own secure page.',
        },
        {
          kind: 'list',
          items: [
            'In Nigeria: card, bank transfer or USSD.',
            'In Rwanda: mobile money (MTN MoMo or Airtel Money) or card.',
          ],
        },
        {
          kind: 'p',
          text: "We never receive or store your full card number. Card details go to Flutterwave, which must protect them under the card industry's security rules.",
        },
        {
          kind: 'p',
          text: '7.4 Complete the payment within 30 minutes of starting it. If you do not, the payment expires and you can start it again. If a payment goes through after it has expired, we refund all of it, including the service charge. Until your payment succeeds, the provider is not committed to the job and cannot see your exact address.',
        },
        {
          kind: 'p',
          text: '7.5 When your payment succeeds, we hold the money. The provider is told the job is paid for, and can then see your exact address, and your access notes once they are on the way.',
        },
        {
          kind: 'p',
          text: "7.6 Fees from others. Suskii does not add a card or processing fee: we pay Flutterwave's fees and the transfer fees ourselves. Your bank, card issuer or mobile money provider may charge you its own fees (for example a transfer fee or a stamp duty). Those are between you and them.",
        },
        {
          kind: 'p',
          text: '7.7 When the provider is paid:',
        },
        {
          kind: 'list',
          ordered: true,
          items: [
            'The provider marks the job done in the app.',
            'You confirm the job in the app, or open a dispute if something is wrong (section 14).',
            'If you do neither within 24 hours of the provider marking it done, the job is confirmed automatically.',
            'After the job is confirmed, we keep holding the money for 24 more hours. You can still open a dispute during that time.',
            "The provider's earnings are then released: the agreed price minus our 10% commission. We send them to the provider's payout account, usually within one working day, or add them to the provider's balance if the payout cannot be made (section 16). On a shopping job, the earnings are released only after the goods receipt is approved (section 8).",
            'If a paid job makes no progress for 48 hours (for example, the provider never sets off, or never marks the job done), our support team is alerted and contacts you both. If the job is going ahead after all, it carries on. If it is not, support opens a review, and a member of our team who had no part in the job decides it as a dispute: the money is refunded to you or released to the provider, depending on what happened. Until then, you can open a dispute from the job in the app, and the provider can contact our support team.',
          ],
        },
        {
          kind: 'p',
          text: '7.8 Doing the job on time. The provider does the job at the time agreed in the app. If the provider does not come or cannot do the job, open a dispute from the job in the app (section 14), or ask our support team to help you cancel it (section 12.2).',
        },
      ],
    },
    {
      heading: '8. Goods money on shopping jobs',
      blocks: [
        {
          kind: 'p',
          text: '8.1 When a job includes buying goods for you, you set a goods budget when you post the request: the most the provider may spend. The goods budget cannot be more than the maximum we set for your country. You pay the goods budget together with the job, and we hold it.',
        },
        {
          kind: 'p',
          text: '8.2 There is no service charge or commission on goods money.',
        },
        {
          kind: 'p',
          text: '8.3 The provider pays for the goods and records what they cost in the app, with a photo of the receipt. If they bought nothing, they record zero, and no photo is needed. The app does not accept a receipt above the goods budget. The provider cannot mark the job done until they have recorded the receipt or asked you for a top-up (8.5).',
        },
        {
          kind: 'p',
          text: '8.4 You approve the receipt in the app. If you do not respond, the receipt is approved automatically 24 hours after the provider marks the job done, or 24 hours after the receipt is recorded if that is later. Once the receipt is approved, we repay the provider exactly what the receipt shows and refund any unspent goods money to the way you paid. If the provider never records a receipt, the job cannot be marked done, and section 7.7(6) applies.',
        },
        {
          kind: 'p',
          text: '8.5 If the goods cost more than the budget, the provider can ask you once, in the app, for a top-up. A top-up can be at most the size of the original goods budget again. Nothing is charged unless you approve it and pay it within 24 hours. If you decline or do not answer, the provider is repaid the goods budget, and either of you can open a dispute about the rest. We never charge a top-up automatically.',
        },
        {
          kind: 'p',
          text: '8.6 Once the provider has recorded a receipt for goods they bought, or asked you for a top-up (even one you then decline or do not answer), a shopping job can no longer be cancelled: use a dispute instead. Until then, if the job is cancelled, the goods money is refunded to you in full.',
        },
        {
          kind: 'p',
          text: '8.7 The goods are yours once they are paid for.',
        },
        {
          kind: 'p',
          text: '8.8 Goods money may not be used for anything in section 21.',
        },
      ],
    },
    {
      heading: '9. Tips',
      blocks: [
        {
          kind: 'p',
          text: "9.1 You can add a tip in the app from when the provider marks a job done until 7 days after the job is confirmed. Tips are optional. You can add one tip to each job, and it can be at most the job's agreed price; we may set a lower maximum. If a tip payment fails or runs out of time, you can try again.",
        },
        {
          kind: 'p',
          text: '9.2 A tip is a separate payment. The provider receives the whole tip: we take no commission and no service charge on it, and we pay the processing fee.',
        },
        {
          kind: 'p',
          text: "9.3 A tip is added to the provider's balance as soon as your payment succeeds. It is not held.",
        },
        {
          kind: 'p',
          text: "9.4 Tips are not refundable. If your bank reverses a tip, we take the same amount back from the provider's balance.",
        },
      ],
    },
    {
      heading: '10. Promo codes',
      blocks: [
        {
          kind: 'p',
          text: '10.1 We sometimes offer promo codes. You enter a code at checkout.',
        },
        {
          kind: 'p',
          text: '10.2 Each code has its own conditions, which the app shows when you use it: the country and currency it works in; a fixed amount, or a percentage with a maximum discount; the dates it is valid; how many times it can be used in total and by each person (usually once); and a total budget, after which it stops working.',
        },
        {
          kind: 'p',
          text: '10.3 A discount reduces the price you pay. It does not reduce the service charge, which is always 5% of the agreed price before the discount. A discount can never cover the whole price.',
        },
        {
          kind: 'p',
          text: '10.4 We pay for the discount. The provider still receives the agreed price minus commission.',
        },
        {
          kind: 'p',
          text: '10.5 Promo codes have no cash value. They cannot be sold, transferred or exchanged for money. If a payment fails or expires, you can use the code again. A code used on a job that is later cancelled or refunded counts as used.',
        },
        {
          kind: 'p',
          text: '10.6 We may cancel a code, or refuse a discount, if it was obtained or used unfairly, for example through several accounts, automated sign-ups, or sharing a code against its conditions.',
        },
      ],
    },
    {
      heading: '11. The service charge',
      blocks: [
        {
          kind: 'p',
          text: '11.1 The service charge pays for using Suskii: matching, taking and holding payment, support and safety. It is earned when your payment succeeds.',
        },
        {
          kind: 'p',
          text: "11.2 If you cancel a paid job, we keep the service charge. We refund it in full if the provider cancels the job, or if a dispute, or our team's review of a job that stopped moving (7.7(6)), finds that the provider or Suskii was at fault. If a dispute or review gives any of the price back to you without deciding who was at fault, we refund the service charge too. In every other case it is not refunded, for example when a dispute or review finds that you, or nobody, was at fault.",
        },
        {
          kind: 'p',
          text: '11.3 If your bank or card issuer reverses a payment (a "chargeback"), the reversal may take back the whole amount, including the service charge. That is your bank\'s process, not a refund by us (section 15).',
        },
      ],
    },
    {
      heading: '12. Cancelling',
      blocks: [
        {
          kind: 'p',
          text: '12.1 Before you pay, you can walk away for free. You can cancel your request at any time before payment, except while a payment is being completed (up to 30 minutes, section 7.4). A provider can withdraw an offer until the customer accepts it.',
        },
        {
          kind: 'p',
          text: '12.2 After you pay, you can have the job cancelled until the provider marks it done, but there is no cancel button for a paid job in the app yet. To cancel a paid job, open a dispute from the job in the app and say that you want to cancel, or ask our support team to help you do it, from Support in the app or at support@suskiierrand.com. A provider who needs to cancel a paid job contacts support. Either way, a member of our team who had no part in the job decides, and the money is dealt with as the table in 12.3 shows. Once the job is marked done, if something is wrong, open a dispute (section 14). On a shopping job, cancelling stops earlier, once the provider records buying goods or asks you for a top-up (section 8.6).',
        },
        {
          kind: 'p',
          text: '12.3 What happens to the money:',
        },
        {
          kind: 'table',
          head: ['Who cancels, and when', 'Refund to the customer', 'Cancellation fee', 'Service charge'],
          rows: [
            ['The customer, before the provider sets off', 'Everything paid for the job, and any goods money', 'None', 'Not refunded'],
            ['The customer, after the provider has set off (on the way, arrived, or working)', 'Everything paid for the job minus the cancellation fee, and all goods money. No processing fee is deducted (7.6)', '10% of the price you paid for the job, after any promo discount. It goes to the provider, less our commission', 'Not refunded'],
            ['The provider, at any point', 'Everything paid for the job, and any goods money', 'None', 'Refunded in full'],
          ],
        },
        {
          kind: 'p',
          text: '12.4 The cancellation fee pays the provider for the trip they made. It is never charged on goods money.',
        },
        {
          kind: 'p',
          text: '12.5 If you want to cancel because the provider did not come, was very late, or was not the person shown in the app, say so when you open the dispute or contact support, so that we can look at it and waive the fee.',
        },
        {
          kind: 'p',
          text: '12.6 Cancellations are recorded on the account that makes them. Repeated cancellations after payment can lead to limits or a suspension (section 25).',
        },
      ],
    },
    {
      heading: '13. Refunds',
      blocks: [
        {
          kind: 'p',
          text: '13.1 Refunds go back to the way you paid (card, bank account or mobile money wallet), through Flutterwave.',
        },
        {
          kind: 'p',
          text: '13.2 How long a refund takes to reach you depends on your bank or mobile money provider. In Rwanda, a refund to a mobile money wallet usually takes 1 to 7 days.',
        },
        {
          kind: 'p',
          text: '13.3 If a refund fails, we still owe you the money. We try again or contact you, and we do not treat the money as ours.',
        },
        {
          kind: 'p',
          text: '13.4 The service charge is refunded only in the cases in sections 7.4 and 11.2. A promo discount is not paid out as money.',
        },
        {
          kind: 'p',
          text: '13.5 Refunds of Meet plans and boosts are handled by Google Play (section 22.9).',
        },
      ],
    },
    {
      heading: '14. Disputes',
      blocks: [
        {
          kind: 'p',
          text: '14.1 If something goes wrong with a paid job, the customer can open a dispute from the job in the app while we still hold the money: from payment until 24 hours after the job is confirmed. A provider can open one in the app about a top-up that was not paid on a shopping job (section 8.5). For anything else, a provider contacts our support team, who will look into it.',
        },
        {
          kind: 'p',
          text: '14.2 Opening a dispute stops the money from being paid out until the dispute is decided. Both of you are told. Each of you can add evidence, such as photos and a written statement, for 48 hours after the dispute is opened, and for another 24 hours if our team asks you for more. Each of you sees your own evidence and how many items the other has added, and the member of our team who decides sees both.',
        },
        {
          kind: 'p',
          text: '14.3 Whoever opened a dispute can withdraw it. The job then carries on from where it was.',
        },
        {
          kind: 'p',
          text: '14.4 A member of our team who had no part in the job decides the dispute, records the reasons, and tells you both. We aim to decide within 72 hours. That is a target, not a promise.',
        },
        {
          kind: 'p',
          text: '14.5 The decision can release the money to the provider, refund the customer in full or in part, or split it. We take commission only on what the provider keeps. The service charge is refunded in full if the decision finds that the provider or Suskii was at fault, or if it gives any of the price back to the customer without deciding who was at fault; otherwise it is not refunded.',
        },
        {
          kind: 'p',
          text: '14.6 Once the money has been paid out, a dispute can no longer be opened in the app. Write to support@suskiierrand.com and we will look at what happened, but we may not be able to recover money already paid.',
        },
        {
          kind: 'p',
          text: '14.7 Our decision settles what happens to the money we hold. It does not stop you from using any legal remedy you have, or from complaining to a regulator (section 28.3).',
        },
      ],
    },
    {
      heading: '15. Chargebacks and reversed payments',
      blocks: [
        {
          kind: 'p',
          text: '15.1 Please contact us before you ask your bank or card issuer to reverse a payment. Most problems can be solved through a dispute while we still hold the money.',
        },
        {
          kind: 'p',
          text: '15.2 If your bank reverses a payment, the reversal may include the whole amount, including the service charge.',
        },
        {
          kind: 'p',
          text: '15.3 If a payment is reversed for a job that was done as agreed, we may challenge the reversal with the job record, and we may limit your account, but only after a member of our team has reviewed it. A reversed payment is always checked for fraud. No account is ever closed automatically because of one.',
        },
        {
          kind: 'p',
          text: '15.4 For providers: if a payment is reversed after your earnings for that job were released, we may take those earnings back from your balance or from future earnings (section 16.7). If the reversal happens while we still hold the money, the job ends and you are not paid for it from that payment. If we challenge the reversal and the money is returned to us, we will review what you are owed for the job.',
        },
        {
          kind: 'p',
          text: "15.5 If a tip is reversed, the tip is taken back from the provider's balance.",
        },
      ],
    },
    {
      heading: '16. For providers',
      blocks: [
        {
          kind: 'p',
          text: '16.1 You are independent. You choose which requests to make offers on, set your own prices within the limits in section 6, and decide when you are online. You are not our employee, worker or agent, and nothing in these terms makes you one.',
        },
        {
          kind: 'p',
          text: '16.2 Verification. Before your first job, a member of our verification team checks your identity by hand. You give:',
        },
        {
          kind: 'list',
          items: [
            'the type and number of a valid government identity document that the app accepts for your country, such as a national ID card or a passport;',
            'a photo of that document.',
          ],
        },
        {
          kind: 'p',
          text: "We may ask for more for some kinds of work or vehicles. Verification checks documents at one point in time. It is not a guarantee of anyone's skill, character or conduct. Keep your documents up to date: if one expires, we may ask you to renew it and pause new jobs until you do.",
        },
        {
          kind: 'p',
          text: "16.3 Doing the job. Do what you offered, at the price you offered. Use the handover PIN where the app asks for one: it shows that the job started and was delivered, and the app does not let a job start, or be marked delivered where a delivery PIN is needed, without it. Upload receipts and proof of delivery when the app asks. Use customers' addresses, contact details and access notes only for the job, and keep them private.",
        },
        {
          kind: 'p',
          text: '16.4 Your earnings. For each job you receive the agreed price minus our 10% commission, after the hold in section 7.7. You also receive the cancellation fee (minus commission) when a customer cancels after you set off, the whole of any tip, and repayment of what you spent on goods, as your approved receipt shows. You do not pay processing or transfer fees (section 7.6).',
        },
        {
          kind: 'p',
          text: '16.5 Payout accounts. You must be paid into an account in your own name.',
        },
        {
          kind: 'list',
          items: [
            'In Nigeria: a bank account, including the digital banks listed in the app. The name on the account is checked before we use it.',
            'In Rwanda: a mobile money wallet or a bank account, of a kind the app offers. No name check is available, so check the number carefully. Money sent to a wrong number you gave us may not be recoverable.',
          ],
        },
        {
          kind: 'p',
          text: '16.6 Payouts and withdrawals. When your earnings from a job are released, we send them to your payout account, usually within one working day. Everything else is added to your balance: tips, cancellation fees, repayments for goods you bought on shopping jobs, and earnings that could not be sent to your account. You withdraw your balance in the app.',
        },
        {
          kind: 'table',
          head: ['Withdrawals', 'Nigeria', 'Rwanda'],
          rows: [
            ['Smallest withdrawal', '₦1,000', 'RWF 1,000'],
            ['Checked by one member of our team first', '₦500,000 or more', 'RWF 500,000 or more'],
            ['Checked by two members of our team first', '₦2,000,000 or more', 'RWF 2,000,000 or more'],
          ],
        },
        {
          kind: 'p',
          text: 'Smaller withdrawals are usually paid within one working day, and larger ones within one working day of being approved. We may delay or refuse a payout while we check for fraud, a dispute, a chargeback, a mistake or a legal requirement. Your balance is not a bank account and earns no interest.',
        },
        {
          kind: 'p',
          text: '16.7 Money you owe us. If you owe us money, for example earnings released on a payment that was later reversed, or a payout made by mistake, we may deduct it from your balance or future earnings.',
        },
        {
          kind: 'p',
          text: '16.8 Taxes. You are responsible for declaring and paying tax on your earnings. We may have to report payments to tax authorities, or deduct tax, where the law requires.',
        },
        {
          kind: 'p',
          text: '16.9 Businesses. A business provider is responsible for the members and vehicles it adds, for checking that they may legally do the work, and for their conduct.',
        },
        {
          kind: 'p',
          text: "16.10 Licences and insurance. You are responsible for any licence, permit or insurance your work or vehicle needs, such as a driver's licence, vehicle papers or a state motorcycle permit.",
        },
      ],
    },
    {
      heading: '17. Referrals',
      blocks: [
        {
          kind: 'p',
          text: "17.1 You can share your referral code and use a friend's. A code only shows who invited you. It earns no money. If we start to pay rewards, we will publish the terms first.",
        },
      ],
    },
    {
      heading: '18. Ratings and reviews',
      blocks: [
        {
          kind: 'p',
          text: '18.1 After a job is confirmed, the customer and the provider can rate each other within 7 days, from 1 to 5 stars, with optional tags and a comment.',
        },
        {
          kind: 'p',
          text: '18.2 A rating stays hidden until you have both rated, or until the 7 days end, so neither of you can reply in kind to the other.',
        },
        {
          kind: 'p',
          text: '18.3 Ratings must be honest and about the job. No threats, insults, discrimination or personal details, and no ratings given or asked for in return for money or a discount. We may remove a rating that breaks these rules.',
        },
        {
          kind: 'p',
          text: "18.4 Ratings affect a provider's standing, and may affect how providers and offers are shown in the app.",
        },
      ],
    },
    {
      heading: '19. Chat, calls and location',
      blocks: [
        {
          kind: 'p',
          text: '19.1 Chat. You can message the other person on a job in the app. Chat stays open until 24 hours after the job is confirmed.',
        },
        {
          kind: 'p',
          text: '19.2 Screening. We check messages, request descriptions and reviews automatically against the rules in section 21. Content that clearly breaks a rule is blocked. Other content that may break one is delivered and passed to a person to look at.',
        },
        {
          kind: 'p',
          text: "19.3 Who can read your job chat: the people on the job (the customer, the provider and, on a business's job, the worker the business assigned). Our support and dispute staff can read a job's chat only when a support ticket or a dispute is about that job. A small number of senior administrators have wider access.",
        },
        {
          kind: 'p',
          text: "19.4 Calls. You can call the other person on a job from the app, over the internet, without either of you seeing the other's phone number. An unanswered call rings for about a minute and then ends. We keep a record of who called whom, when, and for how long. We never record calls. In-app calling works on Android.",
        },
        {
          kind: 'p',
          text: "19.5 Location. The app uses your location only while you are using it. During an active job, the customer can follow the provider on a map, and we keep the provider's route for safety and to settle disputes for about 90 days, and never more than four months, after it is recorded. The privacy policy has the details.",
        },
      ],
    },
    {
      heading: '20. Safety and SOS',
      blocks: [
        {
          kind: 'p',
          text: "20.1 Suskii is not an emergency service. If you are in danger, call the emergency services first. In Nigeria, call 112. In Rwanda, call 112 (ambulance 912, fire 111, gender-based violence 3512, child helpline 116). The app shows your country's numbers, and you can tap one to call it.",
        },
        {
          kind: 'p',
          text: '20.2 SOS. On a job, as the customer or the provider, you can press SOS in the app. It alerts our safety team with one position: where your phone is, or its last known position if that is no more than 5 minutes old, and only if you allow the app to use your location. Our team can call you back on the mobile number on your account. If nobody on our team picks the alert up within a few minutes, our on-call staff are alerted by email. The other person on the job is not told about your alert.',
        },
        {
          kind: 'p',
          text: '20.3 What we can and cannot do. Our team will try to reach you and, where they can, contact the emergency services. We cannot promise a response time, and we cannot send help ourselves. We do not work with a security or rescue company.',
        },
        {
          kind: 'p',
          text: '20.4 Trusted contacts. You can save up to five trusted contacts in the app. They are not alerted when you press SOS: nothing is sent to them.',
        },
        {
          kind: 'p',
          text: '20.5 Use SOS honestly. A deliberate false alarm can lead to a suspension.',
        },
        {
          kind: 'p',
          text: '20.6 To report unsafe behaviour, use "Report or block" on the errand, in the app or on the website, or write to support@suskiierrand.com. We review every report. Child safety concerns go to childsafety@suskiierrand.com.',
        },
        {
          kind: 'p',
          text: '20.7 Meet has its own safety advice and reporting tools, and lists emergency numbers, but has no SOS button (section 22).',
        },
      ],
    },
    {
      heading: '21. What is not allowed',
      blocks: [
        {
          kind: 'p',
          text: '21.1 Items. You may not use Suskii to buy, carry, deliver or ask for:',
        },
        {
          kind: 'list',
          items: [
            'firearms, ammunition or explosives;',
            'illegal drugs, or prescription medicine without a valid prescription;',
            'alcohol, tobacco or other age-restricted goods for anyone under 18;',
            'counterfeit or stolen goods;',
            'cash or foreign currency;',
            'hazardous chemicals;',
            'human remains;',
            'ivory, rhino horn, pangolin or other protected wildlife products, live wild animals, or bushmeat;',
            "identity numbers or identity documents for sale (such as a NIN, BVN or national ID), or anyone else's government ID;",
            'in Nigeria, pre-registered SIM cards.',
          ],
        },
        {
          kind: 'p',
          text: '21.2 Services. You may not use Suskii to arrange: debt collection by force or threats; sex work or sexual services; acting as a betting or gambling agent; sitting an exam or test for someone else; forging documents; unlicensed medical procedures; or armed escorts or armed security.',
        },
        {
          kind: 'p',
          text: '21.3 Conduct. On Suskii you must not:',
        },
        {
          kind: 'list',
          items: [
            'harass, threaten, abuse or discriminate against anyone;',
            "share someone's contact details, address or location outside the job;",
            'pay, ask for or accept payment outside the app for a job found on Suskii, including cash, or ask for more than the agreed price;',
            'refuse to pay for work done as agreed, or reverse a payment for it;',
            'post false ratings, or ratings given in return for something;',
            "open more than one account, use someone else's account, or get round a suspension;",
            'defraud anyone, misuse promo codes, fake your location or device, or interfere with the app (for example by scraping it or automating it);',
            'use Suskii for anything illegal.',
          ],
        },
        {
          kind: 'p',
          text: '21.4 How we enforce this. We check requests and messages automatically. Clear cases are blocked. Unclear cases are passed to a person to review. Taking content down does not by itself close your account. Breaking these rules can lead to the steps in section 25.',
        },
        {
          kind: 'p',
          text: '21.5 Activity limits. To prevent abuse, we limit how many requests, offers, chat messages, support tickets, reports, calls and uploads one person can make in a given time. If you reach a limit, try again later.',
        },
      ],
    },
    {
      heading: '22. Suskii Meet',
      blocks: [
        {
          kind: 'p',
          text: '22.1 What Meet is. Meet is the part of the Suskii app for meeting new people nearby. It is for adults only: you must be 18 or older. We ask for your date of birth, and we may ask you to prove your age.',
        },
        {
          kind: 'p',
          text: '22.2 Where. Meet is open to adults in every country where Suskii is open.',
        },
        {
          kind: 'p',
          text: '22.3 Guidelines. The Meet community guidelines and our child safety standards (section 1.3) are part of these terms. You must accept the current guidelines before using Meet. One Meet profile per person, using your real first name and recent photos of yourself.',
        },
        {
          kind: 'p',
          text: '22.4 Photos. Photos are checked automatically before anyone else sees them. A photo that passes goes live at once. If the check finds a possible problem, or cannot run, a person looks at the photo first. We remove photos and other content that break the guidelines, and anyone can report a photo.',
        },
        {
          kind: 'p',
          text: '22.5 Keeping contact in the app. Meet does not deliver a message that contains a phone number, an email address, a link or a social media handle, or that asks for money. Repeated attempts pause your messages for 24 hours.',
        },
        {
          kind: 'p',
          text: '22.6 Reports, blocks and holds. You can report a profile, photo, status or message in the app, and a meet-up in the app or on the website, and you can block anyone. A report that someone may be under 18, a child safety report, or a profile that says its owner is under 18 takes that profile out of discovery straight away. If three different members, each with an account at least 7 days old, report the same person within 30 days, that person is held out of discovery until our safety team has reviewed the reports. A hold is not a suspension. We never tell anyone who reported them. We report child sexual abuse material to the authorities.',
        },
        {
          kind: 'p',
          text: "22.7 Meeting in person is your choice. We do not check members' backgrounds. Follow the safety advice in the guidelines.",
        },
        {
          kind: 'p',
          text: '22.8 Paid plans. Meet has three optional paid plans: Premium, Gold and VIP. Gold includes everything in Premium. VIP is an add-on that you can hold with either of them. The app shows what each plan includes before you buy. Features described as "unlimited" have a fair-use limit.',
        },
        {
          kind: 'list',
          items: [
            'You buy plans through Google Play. Google Play shows the price in your local currency before you buy, and Google Play takes the payment.',
            'Every plan renews automatically at the end of each period (week, month or year), at the price shown at the time, until you cancel it.',
            'You can cancel at any time in Google Play: open the Play Store, then Payments and subscriptions, then Subscriptions. You keep the plan until the end of the period you have paid for. Uninstalling the app does not cancel a subscription. Closing your Suskii account does not cancel it either, because Google Play manages it.',
            'On Google Play, buying Gold while you have Premium replaces Premium. To move down from Gold to Premium, change it in Google Play.',
          ],
        },
        {
          kind: 'p',
          text: '22.9 Refunds of plans and boosts. Google Play handles these payments under its own refund policies. As a rule, cancelling a plan does not refund the current period. You can ask Google Play for a refund, and you can ask us. If a purchase is refunded, the plan or boost ends. Nothing here takes away rights you have under consumer law.',
        },
        {
          kind: 'p',
          text: '22.10 Boosts. A boost shows your profile to more people nearby for 30, 45 or 60 minutes. It is a one-off purchase. It starts when you buy it, or straight after a boost that is already running. If you have no Meet profile when your purchase reaches us (for example, because you deleted it after paying), the boost starts once you have a profile that is shown in Meet again. Gold includes one free boost each week. If a boost is refunded, any unused time is removed.',
        },
        {
          kind: 'p',
          text: "22.11 Meet purchases have no money value. They cannot be exchanged, transferred, sold or paid out. We may change Meet's features, but we will not take away a feature you have paid for during the period you paid for.",
        },
        {
          kind: 'p',
          text: '22.12 If you break the guidelines, we may remove content, limit what you can do on Meet, or suspend or ban you from Meet (section 25). A suspension or ban for breaking the guidelines does not entitle you to a refund.',
        },
        {
          kind: 'p',
          text: '22.13 Meet-ups. Group meet-ups in the app follow these terms and the Meet guidelines, and everyone who hosts or joins one must be 18 or older (section 4.1).',
        },
      ],
    },
    {
      heading: '23. Ask Suskii, the in-app assistant',
      blocks: [
        {
          kind: 'p',
          text: '23.1 Ask Suskii, when the app offers it, is an assistant that uses artificial intelligence to help you write a request, understand prices and find your way around Suskii. Its answers can be wrong: check prices, times and anything important before you rely on them.',
        },
        {
          kind: 'p',
          text: '23.2 Ask Suskii cannot pay, change a price, raise an SOS or make decisions about your account. You need a Suskii account to use it. How much you can use it is limited over any 24 hours and any 30 days, with a lower limit while an account is new.',
        },
      ],
    },
    {
      heading: '24. Your content and our app',
      blocks: [
        {
          kind: 'p',
          text: '24.1 You keep ownership of what you post: photos, descriptions, messages and ratings. You give us a non-exclusive, royalty-free licence to store, show and use it to run Suskii, keep people safe, settle disputes and meet our legal obligations, for as long as we need it for those purposes.',
        },
        {
          kind: 'p',
          text: '24.2 You must have the right to post what you post. Do not post anything illegal or anything these terms forbid.',
        },
        {
          kind: 'p',
          text: '24.3 The app, its software, our name and our logos belong to us or to those who license them to us. We give you a personal right, which you cannot transfer, to use the app for its intended purpose. Do not copy, resell, reverse engineer or scrape it.',
        },
      ],
    },
    {
      heading: '25. Suspension and closing accounts',
      blocks: [
        {
          kind: 'p',
          text: '25.1 We may limit, suspend or close an account that breaks these terms, puts people at risk, or is being investigated for fraud. A suspension has an end date and is decided by a person. We tell you why, unless the law or a safety reason prevents it.',
        },
        {
          kind: 'p',
          text: '25.2 Some safety measures are automatic and temporary. A Meet profile is held out of discovery after an under-18 or child safety report, when its own words say that its owner is under 18, or after reports from three different members, until a person reviews it. Automatic fraud checks never suspend or close an account on their own.',
        },
        {
          kind: 'p',
          text: '25.3 For serious or repeated breaches we may close the account. We may ban a person from Meet permanently for a child safety breach, for being under 18, or for getting round an earlier suspension or ban. A permanent ban from Meet is decided by two members of our team. Other Meet suspensions have an end date.',
        },
        {
          kind: 'p',
          text: '25.4 While a provider is suspended, they cannot take new jobs. Money already earned for work done as agreed is still paid, unless it is part of a dispute, a chargeback, a fraud investigation or a legal requirement.',
        },
        {
          kind: 'p',
          text: '25.5 Closing your account. You can close your account in Settings in the app, or at suskiierrand.com/en/delete-account. We wait 30 days before deleting it, so that you can change your mind. We cannot finish deleting it while you have a job in progress, an open dispute or an outstanding balance, so withdraw your balance first. Closing your account does not cancel a Meet subscription: cancel it in Google Play first. After deletion we keep some records, without your contact details, as the privacy policy explains.',
        },
        {
          kind: 'p',
          text: '25.6 If you think we got a decision wrong, write to support@suskiierrand.com from the email address on your account. A person will look at it again.',
        },
      ],
    },
    {
      heading: '26. Our responsibility to you',
      blocks: [
        {
          kind: 'p',
          text: '26.1 What we are responsible for: running Suskii with reasonable care and skill; handling money paid through the app as these terms describe (holding it, paying it out and refunding it); keeping an accurate record of each job; handling reports and disputes fairly; and protecting your personal data as the privacy policy describes.',
        },
        {
          kind: 'p',
          text: '26.2 What others are responsible for: providers, for the jobs they do and the goods they buy; customers, for what they ask for, the information they give and paying for work done as agreed; Meet members, for how they behave online and in person.',
        },
        {
          kind: 'p',
          text: '26.3 Limits. As far as the law allows, we are not responsible for:',
        },
        {
          kind: 'list',
          items: [
            'losses that were not foreseeable;',
            'indirect losses, such as lost profit or lost opportunity;',
            'what providers, customers or Meet members do or fail to do;',
            'loss of or damage to goods during a job;',
            'events outside our reasonable control, such as network, power or payment-system failures.',
          ],
        },
        {
          kind: 'p',
          text: '26.4 Nothing in these terms limits or excludes our liability for death or personal injury caused by our negligence, for fraud, or for anything else the law does not allow us to limit. Nothing in these terms takes away rights you have as a consumer that the law does not let you give up.',
        },
        {
          kind: 'p',
          text: '26.5 The app as it is. We work to keep Suskii available and accurate, but we cannot promise it will always be free of errors or interruptions, especially where networks are unreliable.',
        },
      ],
    },
    {
      heading: '27. Indemnity',
      blocks: [
        {
          kind: 'p',
          text: '27.1 If you are a provider or a business account, you agree to make good any loss we suffer from a claim by someone else that arises from your breach of these terms, or of the law, in doing a job, except to the extent that we caused the loss.',
        },
      ],
    },
    {
      heading: '28. Governing law and resolving disagreements',
      blocks: [
        {
          kind: 'p',
          text: '28.1 Talk to us first. Write to support@suskiierrand.com or use Support in the app. We aim to reply within one business day and to resolve complaints within 14 days.',
        },
        {
          kind: 'p',
          text: '28.2 These terms are governed by the laws of the Federal Republic of Nigeria, and the Nigerian courts decide disputes about them. If you live in Rwanda, this does not take away any protection that Rwandan law gives you as a consumer.',
        },
        {
          kind: 'p',
          text: '28.3 Nothing in this section stops you from complaining to a regulator, such as a consumer protection authority, or, about personal data, the Nigeria Data Protection Commission in Nigeria or the National Cyber Security Authority in Rwanda.',
        },
      ],
    },
    {
      heading: '29. Changes to these terms',
      blocks: [
        {
          kind: 'p',
          text: '29.1 We may change these terms when Suskii, the law or the way we work changes. When a change matters to you, we tell you in the app or by email at least 14 days before it takes effect, unless it has to happen sooner for legal or safety reasons.',
        },
        {
          kind: 'p',
          text: '29.2 If you keep using Suskii after the change takes effect, the new terms apply. If you do not accept them, you can close your account (section 25) and cancel any Meet plan in Google Play.',
        },
        {
          kind: 'p',
          text: '29.3 A change to the service charge, the commission or the cancellation fee never applies to a job you have already paid for.',
        },
        {
          kind: 'p',
          text: "29.4 Meet plan prices change through Google Play, under Google Play's own rules for telling you before a higher price applies.",
        },
      ],
    },
    {
      heading: '30. General',
      blocks: [
        {
          kind: 'p',
          text: '30.1 These terms and the documents in section 1.3 are the whole agreement between you and us about Suskii.',
        },
        {
          kind: 'p',
          text: '30.2 If a court decides that part of these terms cannot be enforced, the rest still applies.',
        },
        {
          kind: 'p',
          text: '30.3 If we do not enforce a right straight away, we can still enforce it later.',
        },
        {
          kind: 'p',
          text: '30.4 We may transfer our rights and duties under these terms to a company that takes over Suskii, and we will tell you if we do. You may not transfer yours.',
        },
        {
          kind: 'p',
          text: '30.5 We send notices in the app, by push notification or by email. You can send us notices at support@suskiierrand.com.',
        },
      ],
    },
    {
      heading: '31. Contact',
      blocks: [
        {
          kind: 'list',
          items: [
            'Help with the app, jobs, payments, disputes and these terms: support@suskiierrand.com, or Support in the app.',
            'Your personal data: privacy@suskiierrand.com.',
            'Child safety: childsafety@suskiierrand.com.',
            'We do not offer telephone support.',
          ],
        },
      ],
    },
  ],
};
