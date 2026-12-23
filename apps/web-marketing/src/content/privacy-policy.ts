/**
 * The published privacy policy, version 2. It replaces the policy of 1 December 2026 and covers:
 * the controller by name (Faberon Group Technologies Limited, RC 10021233); payment in the app
 * through Flutterwave, with payment notices kept minimised (ADR-0053); the mobile number every
 * account gives at sign-up (OD-79), stored encrypted and seen only by safety and support staff;
 * providers verified by an identity document a person checks, with no identity vendor; an SOS that
 * reaches Suskii's staff only, with one position; Meet Explore (basics, ethnicity under explicit
 * consent, distance in whole kilometres, the Online label) and Meet's paid plans through Google
 * Play and RevenueCat (ADR-0045); dispute evidence and its 180 days (ADR-0058, OD-76); retention
 * stated as built, with "no fixed period yet" where nothing deletes the data; and the rights and
 * regulators of Nigeria and Rwanda. Removed because nothing does them: emergency
 * partners, alerts to trusted contacts, app integrity checks, a dispute hold on the location trail
 * and an identity vendor. Counsel still has to confirm, as before: the "show me", gender and
 * ethnicity basis (OD-38), the age check (OD-37), evidence kept when an authority asks (OD-42),
 * webhook retention (OD-73) and the 180 days (OD-76). Published on the same basis as version 1
 * (OD-34); the legal_documents rows are in 20261221140000_legal_documents_v2.sql.
 *
 * Two dates, as in the terms, both the day the page goes up (OD-80). PRIVACY_EFFECTIVE_DATE is when
 * this policy applies and PRIVACY_PUBLISHED_DATE is the page's "Last updated" date. An account
 * created before version 1.6.0 keeps the policy of 1 December 2026, the text the website showed
 * until this one (deployed 2026-12-01), readable at /en/legal/privacy/2026-12-01
 * (privacy-policy-2026-12-01.ts). English only, like the whole site. No dashes as punctuation.
 *
 * 23 December 2026, for version 1.6.0 and before Meet opens to everyone: the sentences the owner
 * approved for it (OD-91, OD-93), and both dates are that day. Meet photos are checked by
 * Google Cloud Vision before anybody else sees them (ADR-0065): the page names no place for that
 * check, because Google's own promise about where it works covers another feature only. An under-18
 * date closes the account for 30 days and no longer the phone (ADR-0064).
 */

export type PolicyBlock =
  | { kind: 'p'; text: string }
  | { kind: 'list'; ordered?: boolean; items: string[] }
  | { kind: 'table'; head: string[]; rows: string[][] };

export type PolicySection = { heading: string; blocks: PolicyBlock[] };

/** The date this policy takes effect, the same day as the terms (OD-80). */
export const PRIVACY_EFFECTIVE_DATE = '23 December 2026';

/** The day this text went up on the website, shown as "Last updated". Set it when you deploy. */
export const PRIVACY_PUBLISHED_DATE = '23 December 2026';

export const privacyPolicy: { updated: string; sections: PolicySection[] } = {
  updated: PRIVACY_PUBLISHED_DATE,
  sections: [
    {
      heading: '1. Who we are',
      blocks: [
        {
          kind: 'p',
          text: `This policy takes effect on ${PRIVACY_EFFECTIVE_DATE}. It applies to every account created in version 1.6.0 of the app or later, and to every account created on the web app from the day that version is published. For an account created before then, our privacy policy of 1 December 2026 applies until the account stops working; you can read it at suskiierrand.com/en/legal/privacy/2026-12-01.`,
        },
        {
          kind: 'p',
          text: 'Suskii : Errands & Meet ("Suskii") is an app and website where people ask for errands, shopping, deliveries and similar tasks, independent providers offer to do them, and adults can meet new people through Suskii Meet. This policy covers the Suskii : Errands & Meet app for Android, our website at suskiierrand.com and the Suskii web app at app.suskiierrand.com.',
        },
        {
          kind: 'p',
          text: 'Faberon Group Technologies Limited ("Faberon", "we", "us"), a company registered in Nigeria with registration number RC 10021233, runs Suskii. We are the data controller for the personal data described in this policy, which means we decide why and how it is used.',
        },
        {
          kind: 'p',
          text: 'You can reach our data protection officer at privacy@suskiierrand.com. For anything else, write to support@suskiierrand.com. We do not offer support by telephone.',
        },
        {
          kind: 'p',
          text: 'This policy applies to everyone who uses Suskii in Nigeria or Rwanda: customers, providers (individuals, businesses and the people who work for them), Suskii Meet members, and visitors to our websites.',
        },
        {
          kind: 'p',
          text: 'Some companies you deal with through Suskii also use your data for their own purposes, under their own privacy policies: Flutterwave when you enter payment details on its checkout page, Google when you buy a Suskii Meet plan or boost on Google Play, and Google when you choose Sign in with Google.',
        },
      ],
    },
    {
      heading: '2. The short version',
      blocks: [
        {
          kind: 'list',
          items: [
            "We collect what you give us (your account, including the mobile number you sign up with, your profile, errands, messages, provider documents and Suskii Meet profile), what the app records while you use it (how a job progresses, a provider's position during a job, details of your device), and a little from the services you sign in and pay with.",
            'We use precise location only while the app is open, for the features that need it. We never track your location in the background.',
            "Errands are paid in the app through Flutterwave. You type your card, bank or mobile money details on Flutterwave's page, and we never receive your full card number.",
            'In-app calls are never recorded. Ask Suskii removes phone numbers, email addresses and ID, card and account numbers from your messages before it stores them, deletes the messages after 90 days, and deletes the conversation, including the request you drafted, after a year.',
            'Suskii Meet is for adults only. Your gender, who you want to see and your ethnicity are optional; we ask for your explicit consent before using them, and you can remove them at any time.',
            'We do not sell personal data, and Suskii shows no advertising.',
            'Our main servers are in London, United Kingdom, and some of the companies that help us run Suskii are in other countries, including the United States.',
            'You can ask for a copy of your data and delete your account in the app. After you ask to delete your account, you have 30 days to change your mind.',
          ],
        },
      ],
    },
    {
      heading: '3. What we collect',
      blocks: [
        {
          kind: 'p',
          text: "We collect what you give us, what the app records while you use it, and a little from the services you sign in or pay with. We do not read your phone's contacts, calendar, SMS, call logs, installed apps, browsing history, health data or advertising ID, and we never collect your location in the background.",
        },
        {
          kind: 'p',
          text: 'The app asks for these phone permissions, each only when a feature needs it: location while you are using the app; notifications; the microphone, for calls; and nearby devices (Bluetooth), so a headset works during a call. You can refuse any of them and still use the rest of Suskii.',
        },
        {
          kind: 'table',
          head: ['Category', 'What', 'When'],
          rows: [
            ['Account', 'Email address and password (we keep only a scrambled, one-way form of the password), your mobile number, a unique account ID and the country your account is created in. You give the mobile number when you sign up: it is stored encrypted, only our safety and support staff can see it (for example to reach you after an SOS alert), and you never sign in with it. We do not check it by text message at the moment. Also any other contact phone number you give us, for example when our staff open your account for you or when you register a business', 'When you sign up, or when you give us a phone number'],
            ['Sign in with Google', 'The email address, name and profile picture link that Google shares with us', 'When you choose that option'],
            ['Codes and sessions', 'Codes we email you to confirm your address or reset your password, and your signed-in sessions: when each started and was last used, the type of device or browser, and its IP address', 'When you ask for a code, and each time you sign in'],
            ['Profile', 'Your display name, an optional profile photo, whether you use Suskii as a customer, a provider or both, your language and your time zone (used for quiet hours). For providers: a short bio, whether you work alone or for a business, your vehicle type, whether you are online, and the ratings, completion rate and cancellation rate we work out from your jobs', 'When you fill in your profile, and from your jobs'],
            ['Saved places', 'Places you save, including your home: a name, a point on the map, landmark notes and an optional access note such as a gate code, which is stored encrypted', 'When you save a place'],
            ['Errands', "Your request (the service, a description, photos, how urgent it is, pickup and destination, when you want it done, the price you would like to pay and any goods budget), an access note for the job (stored encrypted), offers, counter-offers and the agreed price, each change in the job's status, cancellation reasons, the handover PINs (kept only in scrambled form), proof photos with the time and position the provider's phone recorded, and photos of shop receipts", 'When you post, accept or carry out an errand'],
            ['Business orders', 'For an order placed for a business: the purchase order number, cost centre, the name and phone number of the person who meets the provider, and whether an invoice is needed', 'When a business member places the order'],
            ['Location', 'See section 5', 'Only while you use certain features'],
            ['Messages and calls', 'Chat with the other person on a job: text, photos, a location you share, offers and automatic status messages. For in-app calls: who called whom, for which job, when the call rang, was answered and ended, how long it lasted, and figures on connection quality. Calls are never recorded, and our systems have no place to store a recording', 'When you chat or call'],
            ['Notifications and emails', 'The notifications we send you, kept in the notification list in the app, and emails about your account. A push notification on your lock screen shows only "Suskii : Errands & Meet" and a general line, never a name, an amount or a message', 'When something happens on your account'],
            ['Provider checks', "Your government identity document: its type and number (stored encrypted) and a photo of it, with a keyed fingerprint of the number so that one person can hold only one provider account. If you use a vehicle: its type, plate number (stored encrypted and shown masked) and the status and expiry of its documents. The verification officer's decisions and notes, reminders before a document expires, and the date your verification lapses if a document expires", 'When you set up as a provider, and while you are one'],
            ['Business accounts', "The business's name, type, registration or tax number (stored encrypted), industry, address, contact email and phone number, the people who work for it, and the email address of somebody the business invites, of which we keep only a scrambled and a masked form", 'When a business registers'],
            ['Payments', "The job price, the service charge, goods money, tips and promo discounts, the currency, the type of payment method, status, dates and references, refunds and chargebacks. You enter your card, bank or mobile money details on Flutterwave's page, and we never receive your full card number or card security code", 'When you pay or are refunded'],
            ['Payment notices', 'The notices Flutterwave sends us when a payment, refund or payout changes status. We keep only the type of notice, its references, status, amount, currency and fees', 'When a payment changes status'],
            ['Payouts and wallet', "Providers' payout accounts: a bank or mobile money account number (stored encrypted and shown masked, except to the member of our finance staff who pays you or checks the account), the bank or operator, and for Nigerian banks the account name the bank confirms. Money held for you and paid out, withdrawal requests, and the approvals our finance staff give for large withdrawals", 'When a provider adds a payout account, and when money moves'],
            ['Promo codes and referrals', 'Promo codes you use and, if you use a referral code, the code and who referred whom. Referrals earn no money', 'When you use them'],
            ['Safety', 'SOS alerts: the time, one position, the job if there is one, and how our team handled the alert. Up to five trusted contacts: their names, phone numbers (stored encrypted) and relationship to you, which only you can see. Please tell people before you add them', 'When you use the safety features'],
            ['Disputes', 'What is claimed, the photos and statements each side adds as evidence, and the decision', 'If you open or answer a dispute'],
            ['Ratings, reports and blocks', 'Ratings and reviews you give and receive, providers you mark as favourites, people you block, and reports you make or that are made about you, with what our team decided', 'When you send them, or when someone reports you'],
            ['Suskii Meet', 'Your date of birth, Meet profile and the optional basics you add, photos, approximate area, whether you are online, likes, matches, chats, statuses, and any Meet plans or boosts you buy. See section 7', 'When you use Suskii Meet'],
            ['Meet-ups', 'The meet-ups you host (title, description, topic, venue and its point on the map, times and capacity) and those you join. Other members see the host and the people going by their Suskii Meet name, or by their first name if they have no Meet profile. If you have not given Suskii Meet your date of birth, we ask for it before you host or join one (section 7)', 'When you use meet-ups'],
            ['Ask Suskii', 'If you use Ask Suskii: what you type and its replies, stored with phone numbers, email addresses and ID, card and account numbers replaced by placeholders; the draft request you build together; safety labels; which AI model answered, and technical figures such as length and timing. If you ask about your earlier requests, short summaries of up to five of them, with the same numbers removed', 'When you use Ask Suskii'],
            ['Support and data requests', 'Support tickets: the topic, your messages, any job you link, and notes our staff add. Your requests for a copy of your data or to delete your account', 'When you contact us or make a request'],
            ['Device and technical data', 'A device record: the platform (Android), a random identifier the app creates when it is installed (not a hardware identifier, and we keep only a scrambled form of it), the app version, the push notification token, and when the device was first and last seen. Crash and error reports, with your identity, the content of requests, screenshots and network activity removed. Technical records, such as IP addresses and the times of requests, kept by the companies that host Suskii', 'When you sign in, and as you use the app'],
            ['Consents', 'A record of each consent you give or withdraw, for example location for Suskii Meet, the Suskii Meet terms or sensitive Suskii Meet details, with the date and the device', 'When you agree or withdraw'],
          ],
        },
        {
          kind: 'p',
          text: 'We do not offer sign-in with a phone number. Customers are not asked to prove their identity.',
        },
        {
          kind: 'p',
          text: "Errands are paid only in the app. When you pay, the app opens Flutterwave's checkout page and you enter your card, bank or mobile money details there, not with us. To start the payment we send Flutterwave a payment reference, the amount and currency, our own payment number, and your account email address (if your account has none, an address made from your Suskii account number, which does not contain your name or email address). We never receive your full card number or card security code. The money you pay is held by Suskii until the job is done, and then paid out to the provider.",
        },
        {
          kind: 'p',
          text: 'To pay a provider, we send Flutterwave the account number, the bank or operator code, the amount and the account name, through a relay server we run in Google Cloud. When a payout cannot go through Flutterwave, a member of our finance staff sends it by bank transfer or mobile money, and the bank or operator that carries it receives the same details. For Nigerian bank accounts we first check the name on the account.',
        },
        {
          kind: 'p',
          text: "When you press SOS, our safety team is alerted with the job, if there is one, and one position, if you allow the app to use your location. If nobody on the team picks the alert up within a few minutes, our on-call staff are emailed that an alert is waiting, without its details. Our safety team can see the mobile number on your account so that they can call you back. Nothing is sent to your trusted contacts, and the other person on the job is not told. The emergency numbers shown in the app open your phone's dialler; those calls do not go through Suskii.",
        },
        {
          kind: 'p',
          text: 'Ask Suskii, when the app offers it, helps you fill in a request, find your earlier requests and open the right screen in the app. It cannot publish a request, accept an offer, pay or decide anything for you: you confirm every step. It works by text only.',
        },
        {
          kind: 'p',
          text: "suskiierrand.com uses no analytics, advertising or tracking cookies. The web app at app.suskiierrand.com keeps your sign-in session, your display preferences and a few short-lived notes in your browser's storage: a payment or a withdrawal in progress and, while you sign in or sign up, the errand you were writing, the page you were on, the country you chose and a friend's referral code. The notes stay in that tab. It shows maps from Google Maps, which receives your IP address and the map area you are looking at. Both sites are delivered by Cloudflare, which handles your IP address and the pages you request in order to deliver and protect them.",
        },
      ],
    },
    {
      heading: '4. Why we use your data, and our legal grounds',
      blocks: [
        {
          kind: 'p',
          text: 'We use personal data only when the law gives us a ground to. The grounds below are those of the Nigeria Data Protection Act 2023: section 25, and section 30 for sensitive personal data. Where we rely on our legitimate interests, we do so only when they are not overridden by your rights and you would reasonably expect the use.',
        },
        {
          kind: 'table',
          head: ['Purpose', 'Lawful basis'],
          rows: [
            ['Creating your account, signing you in and keeping it secure', 'Contract; legitimate interests in security'],
            ['Posting requests, matching them with nearby providers, offers, carrying out jobs, chat and calls', 'Contract'],
            ["A provider's position during a job, and the location trail afterwards, to settle disputes and look into safety reports", 'Contract; legitimate interests in resolving disputes and protecting people'],
            ['Payments, refunds, payouts, your wallet, tips and promo codes, and keeping financial records', 'Contract; legal obligation to keep financial records'],
            ['Checking providers and businesses: identity document, vehicle and payout account', 'Legitimate interests in the safety of customers and in preventing fraud; legal obligation where one applies'],
            ['Safety features: SOS and trusted contacts', 'Contract; vital interests in an emergency'],
            ['Support, disputes and complaints', 'Contract; legitimate interests'],
            ['Ask Suskii', 'Contract, because it is a feature you choose to use'],
            ['Suskii Meet: your profile, discovery, chat, statuses and games', 'Contract (the Suskii Meet terms you accept)'],
            ['Suskii Meet: plans and boosts you buy', 'Contract'],
            ['Suskii Meet: checking you are 18 or older, and keeping under-18s out', 'Legitimate interests in protecting children, and our contract with you (Meet is for adults only)'],
            ['Suskii Meet: your optional gender, ethnicity and "show me" preference', 'Explicit consent, which you can withdraw by clearing them'],
            ['Suskii Meet: the optional verification selfie', 'Explicit consent, which we record when you submit the selfie'],
            ['Meet-ups', 'Contract'],
            ['Keeping Suskii safe: checks on messages and photos, reports, holds and moderation', 'Legitimate interests in protecting users; legal obligation for child sexual abuse material'],
            ['Preventing fraud and misuse', 'Legitimate interests'],
            ['Service messages and notifications about your errands and account', 'Contract'],
            ['Marketing messages, if we ever send any', 'Consent, which you can withdraw at any time'],
            ['Business statistics: counts and totals that name nobody', 'Legitimate interests'],
            ['Fixing crashes and errors', 'Legitimate interests'],
            ['Meeting legal duties, answering authorities and courts, and defending legal claims', 'Legal obligation; legitimate interests'],
          ],
        },
        {
          kind: 'p',
          text: 'Where we rely on your consent, you can withdraw it at any time, and it is as easy to withdraw as it was to give: remove the detail in the app, switch the setting off, or write to us. Withdrawing does not affect what we did before.',
        },
      ],
    },
    {
      heading: '5. Location',
      blocks: [
        {
          kind: 'p',
          text: "We use precise location only while the app is open, and only for the features below. We never track your location in the background: the app asks for location only while you are using it. You can turn location off in your phone's settings and still use Suskii by setting places on the map by hand.",
        },
        {
          kind: 'p',
          text: "The web app at app.suskiierrand.com asks your browser for your location for the same features, and only while the page is open. You can refuse or withdraw that permission in your browser's settings.",
        },
        {
          kind: 'table',
          head: ['When', 'What we use', 'Who sees it', 'How long we keep it'],
          rows: [
            ['You ask the app to fill in an address, for example your home or a pickup', "Your current position, the place where you put the pin on the map, or the address you type goes through our server to Google's address lookup, which returns an address or its place on the map for you to confirm or correct. We do not store what you looked up", 'Only you, until you use the address', 'The address you save is kept with your saved places or your request'],
            ['You place a pickup or destination', 'The point, the address and your landmark notes', 'Before you pay: providers matched to your request see only an approximate point (to about 1 km) and the city. After you pay: the provider doing the job sees the exact point, address and notes', "With the job's records"],
            ['A provider is online', 'Their position, about every 45 seconds while the app is open, to find nearby requests and send job alerts', 'No other user', 'Replaced at every update. The last one is kept until the provider goes offline in the app'],
            ['A provider is on a job', 'Their live position, at most every 5 seconds, with its accuracy, speed and direction, and whether the phone reports a simulated location', 'The customer, live during the job, and anyone the customer gives a trip link to. Afterwards: the provider; the customer once the job is complete; a dispute officer only if a dispute names that job; our senior administrators', '90 days, deleted one calendar month at a time, so up to about 120 days'],
            ['You share your live trip', "The status of the errand, where it is going and the provider's position while they are on the way, have arrived or are working. No names, numbers or amounts", 'Anyone you give the trip link to', 'A link works for four hours at most, and stops when the job ends or when you stop sharing'],
            ['A provider takes a proof photo', 'The time and position the phone recorded', 'The customer on the job, and dispute officers', 'With the photo'],
            ['You press SOS', 'One position: where your phone is, or its last known position if that is no more than 5 minutes old. Only if you allow the app to use your location', 'Our safety team', 'With the SOS record'],
            ['You share a location in a job chat', 'Where your phone is when you share it', 'The other person on the job', 'With the chat'],
            ['You set your Suskii Meet area', 'Your approximate area only: your position is turned into a cell about 1 km across, a square about 5 km across and the nearest city, and the exact point is thrown away', 'Other Meet members see a distance in whole kilometres, worked out between those cells and never shown as less than 1 km, and an area name, never your position', 'Until you change it (at most every 6 hours) or delete your Meet profile'],
            ['You browse meet-ups', 'Your position, to sort meet-ups by distance', 'Nobody', 'Not stored'],
            ['You open the app for the first time', 'Your country only, worked out on your phone from the mobile network, SIM, time zone or region setting, without location permission', 'Not shown to other users', 'With your account'],
          ],
        },
        {
          kind: 'p',
          text: 'Support staff never see location history.',
        },
      ],
    },
    {
      heading: '6. Automatic checks and decisions',
      blocks: [
        {
          kind: 'p',
          text: 'Some things on Suskii happen automatically. In errands, none of them bans you, suspends you, keeps your money or refuses you a job by itself. In Suskii Meet, a few safety measures do take effect automatically and at once, before a person has looked: they are described below, they are temporary or last until a person reviews them, and a person makes the final decision.',
        },
        {
          kind: 'list',
          items: [
            "Matching and offers. We show your request to providers nearby who offer that service. When you compare offers, we can rank them by price and by each provider's ratings, and show you why. You choose.",
            'Price guidance. We show typical price ranges, worked out from completed jobs in your area, or from our own rules where there are too few jobs.',
            'Checks on content. Requests, chats and reviews are checked against rules. A message or request that breaks a blocking rule (for example a prohibited item) is not delivered or published, and the app tells you why. Others are delivered and sent to a person to look at.',
            'Suskii Meet contact filter. Meet messages that contain a phone number, an email address, a link, a social media handle, a bank account number or a request for money are not delivered. We record which rule was triggered, never the message. Three blocked messages in a day automatically stop you sending Meet messages and starting new Meet conversations for 24 hours, without a person deciding; five in a week open a case for a person to review.',
            'Suskii Meet holds. If three different members in good standing report you within 30 days, if anyone reports you as under 18 or for a child safety reason, or if your bio or one of your answers says that you are under 18, you are held automatically and at once, before a person has looked. While you are held, other members cannot find you, like you, match with you or chat with you, and nobody else can see your photos. The hold applies to the phone as well as the account, so a new account created on the same phone also starts held. It lasts until a moderator has reviewed everything behind it, and a person decides what happens next. We do not notify you when you are held, but you can ask us at any time whether a decision has been made about your account and have it reviewed.',
            'Under-18 refusal. If the date of birth you give Suskii Meet shows you are under 18, Suskii Meet refuses your account automatically. The account can try again after 30 days. Other accounts on the same phone are not affected.',
            'Photo checks in Suskii Meet. See section 7.',
            'Fraud and misuse. Rules look for signs of fraud, such as several accounts on one phone, a phone reporting a simulated location, unusual numbers of jobs or cancellations, or the same two accounts repeatedly working together. A match raises a flag for a person to review. You will not see the flags themselves, because that would help people get around them, but you can ask us to explain and review any decision about your account.',
          ],
        },
        {
          kind: 'p',
          text: 'You can ask for a person to review any decision about you that was made automatically, give your side, and challenge it (section 13).',
        },
      ],
    },
    {
      heading: '7. Suskii Meet',
      blocks: [
        {
          kind: 'p',
          text: 'Suskii Meet is the part of Suskii for meeting new people nearby, in Nigeria and Rwanda. It is for adults only, and you choose whether to use it. Nothing in this section is collected until you open Suskii Meet, or host or join a meet-up.',
        },
        {
          kind: 'table',
          head: ['What', 'Why', 'Who sees it'],
          rows: [
            ['Your date of birth, asked once', 'To check you are 18 or older. Your age is worked out on our server', 'Others see your age, never the date. If it shows you are under 18 we do not keep the date, only a note that this account was refused and when, so that it can try again after 30 days'],
            ['Your Meet name (a first name, separate from your errands name), bio, prompts, interests and what you are looking for', 'Your profile', 'Other Meet members'],
            ['Basics you choose to add: height, children, smoking, drinking, work, education, star sign, languages and mood', 'Your profile', 'Other Meet members'],
            ['Ethnicity, optional, only if you agree to share sensitive details', 'Your profile', 'Other Meet members. Clear it at any time'],
            ['Your photos and statuses', 'Your profile and statuses', 'Other Meet members your settings allow. Photos are shown only inside the app, with no download or share button, and on Android the screens that show Meet profiles, chats and statuses block screenshots and screen recording'],
            ['Gender, optional', 'Your profile, and choosing whose profiles you see', 'Only you, unless you choose to show it'],
            ['Who you want to see ("show me"), optional', 'Choosing whose profiles you see', "Only you. It is never shown to anyone, and never appears in our staff tools, our statistics or a copy of anyone else's data"],
            ['Your approximate area', 'Showing people nearby', 'A distance in whole kilometres and an area name. See section 5'],
            ['When you last used Meet', 'Showing who is online', 'Other Meet members see "Online" if you used Meet in the last few minutes, never the time'],
            ['Likes, passes, matches, chats, reactions, winks, pokes and game answers', 'Matching and chatting', 'The people involved'],
            ['Profile visits', 'Letting members see who visited them', 'The member you visited, if their plan includes it, unless you browse privately. Kept 30 days'],
            ['A selfie, if you ask for a verified badge', 'Checking your photos are of you', 'Our verification staff only. Deleted 30 days after the decision, unless a report that you are under 18 or a child safety report about you is still open: then it is kept until that report is closed, even if you delete your account'],
            ['Reports, blocks and safety records', 'Keeping Meet safe', 'Our safety team only. The person you report or block is never told'],
            ['Plans and boosts you buy', 'Giving you what you paid for', 'Only you. Google Play takes the payment, and RevenueCat records it against a random reference, never your name, email address or phone number'],
          ],
        },
        {
          kind: 'p',
          text: 'Ethnicity. Ethnicity is sensitive information, and adding it is entirely optional. If you add it, it appears on your Meet profile, where other members can see it. We do not use it to decide who sees you or whom you see, and it is not used in our statistics. Before you add it, the app asks for your explicit consent. You can remove it at any time in Meet, under Me and then Basics.',
        },
        {
          kind: 'p',
          text: 'Gender and who you want to see. Both are optional. Taken together, they may say something about your sexual orientation, so we ask for your explicit consent before we use them, and you can withdraw it at any time by clearing them.',
        },
        {
          kind: 'p',
          text: 'Photos. Photos are checked before anyone else sees them. When you upload a photo, our systems check that it is a real image of a supported size, remove hidden data such as the place it was taken, compare it with photos on other profiles to catch exact copies, and send it to Google Cloud Vision, which looks for nudity and violence. Google processes the photo in memory, does not keep it and does not use it to train its systems. A photo that passes appears at once. If the check finds a possible problem, or cannot run, a member of our staff looks at the photo before anyone else sees it. Anyone can report a photo, and we act on reports.',
        },
        {
          kind: 'p',
          text: 'Messages. Messages that contain a phone number, an email address, a link, a social media handle, a bank account number or a request for money are not delivered. We keep a record that the rule was triggered, never the message itself.',
        },
        {
          kind: 'p',
          text: 'Reports. When you report something, we keep a copy of it, and for a message the ten messages before it, so the evidence survives if the other person deletes their account. That copy is kept for 90 days after the report is closed, longer if the law or an authority requires it, and only our safety team can open it.',
        },
        {
          kind: 'p',
          text: "The other person's copy. When you delete your Meet profile or your account, your chats close for both of you. We keep a copy for 30 days, so that what was said can still be reported, and then delete it for both of you. Your copy of your data contains what you sent and received, never anyone else's settings.",
        },
        {
          kind: 'p',
          text: 'Errand contacts and blocks. Unless you change it, your Meet profile is not shown to people you have done errands with. A block in Suskii Meet hides you from each other everywhere in Suskii, errands included.',
        },
        {
          kind: 'p',
          text: "Plans and boosts. If you buy a Premium, Gold or VIP plan or a boost, you pay Google Play under Google's own terms and privacy policy, and we never see your payment card. RevenueCat keeps track of these purchases for us. It knows you only by a random reference we create for this purpose, never by your name, email address, phone number or Suskii account ID. It receives the details of your purchases from Google Play (the product, price, dates and transaction numbers) and technical details of the app and device. RevenueCat tells our server when a purchase starts, renews, ends or is refunded. We store those notices after removing any profile details they carry, so they identify you only by the random reference. We keep your plan, its status and renewal date, and the boosts you bought.",
        },
        {
          kind: 'p',
          text: 'Deleting your Meet profile. You can delete your Meet profile at any time inside Meet and keep your Suskii account. That erases your profile, photos, prompts, preferences, likes, matches, statuses and game answers. A suspension or ban, the phones it covers, and reports about you are kept without your name, so that deleting a profile cannot be used to escape a ban.',
        },
      ],
    },
    {
      heading: '8. Who we share your data with',
      blocks: [
        {
          kind: 'p',
          text: 'We share personal data only with the people and companies below, and only what each needs.',
        },
        {
          kind: 'p',
          text: 'People you deal with on Suskii:',
        },
        {
          kind: 'table',
          head: ['Who', 'What they see'],
          rows: [
            ['Providers matched to your request, before you pay', 'The service, description, photos (once you have picked a provider to negotiate with, only that provider, while the pick stands), urgency, city, an approximate pickup and destination (to about 1 km), the distance, the timing, the price you would like and any goods budget. Not your name or exact address'],
            ['The provider doing your errand, once you have paid', 'Your display name, the exact addresses and landmark notes, your access note while they are on the way, have arrived or are at work (we record each time they open it), and your messages and calls with them'],
            ['The customer, if you are the provider', 'Your provider card (name, photo, trust level, verified badge, rating, jobs completed, vehicle type, business name and the date you joined), your live position during the job (anyone they give a trip link to sees it too), and your messages and calls with them'],
            ['Anyone you give a trip link to', "The status of the errand, where it is going and the provider's position while they are on the way, have arrived or are working. No names, numbers or amounts. A link works for four hours at most, and stops when the job ends or when you stop sharing"],
            ['Suskii Meet members', 'Your Meet profile (Meet name, age, photos, bio, prompts, interests, the basics you add, your area name, a distance in whole kilometres and whether you are online), your statuses, and the messages you send them. See section 7'],
            ['People at a meet-up', 'Your Meet name, or your first name, if you host or join'],
            ['A business you work for or order for', 'The jobs, orders and vehicle assignments made through that business'],
          ],
        },
        {
          kind: 'p',
          text: 'Other people on Suskii never see the mobile number on your account, and nothing is sent to your trusted contacts.',
        },
        {
          kind: 'p',
          text: 'Our staff see only what their role needs, and usually only for their own country:',
        },
        {
          kind: 'table',
          head: ['Role', 'What they can see'],
          rows: [
            ['Support agents', 'Your account and profile, your support tickets, the chat of a job your ticket names, reports about an errand or a meet-up with what they are about, SOS alerts in their countries, and the mobile number on your account while an SOS alert you raised is open, or while a paid errand of yours has stopped moving or its payment is being disputed at the bank. They can also find your account by the number you give them. Never your location history or trusted contacts'],
            ['Verification officers', 'Provider and business documents in their countries, through links that expire within 5 minutes. Every view is logged first, and nobody can check their own documents'],
            ['Dispute officers', 'The records of a job under dispute, including its location trail and the evidence both sides added, when they had no part in the job'],
            ['Finance officers', 'Payments, payouts and withdrawals, and your full payout account number while they pay you by hand or check the account'],
            ['Meet moderators', 'Reported Meet content and the evidence copied with each report, photos and texts that wait for a check, and verification selfies'],
            ['Country administrators', 'Verification, support and SOS work for their countries, and adding people and businesses there'],
            ['Super administrators', 'What is needed to run the whole platform'],
          ],
        },
        {
          kind: 'p',
          text: 'Staff sign in with a second step (two-factor authentication), and what they do is recorded in a log that cannot be edited or deleted.',
        },
        {
          kind: 'p',
          text: 'Companies that help us run Suskii process data for us under contract and may use it only to provide their service to us, except where they also act under their own privacy policy as described in section 1:',
        },
        {
          kind: 'table',
          head: ['Company', 'What it does for us', 'What it receives'],
          rows: [
            ['Supabase', 'Hosts our database, sign-in, file storage, real-time messaging and server functions', 'Everything described in this policy'],
            ['Google Cloud', 'Runs the Ask Suskii model (Vertex AI), our payout relay and our backup jobs; keeps our backups and a protected backup copy of our encryption keys; checks that Suskii and the SOS alarm are working, with alerts that carry no personal data; looks up addresses; and checks Suskii Meet photos for nudity and violence (Google Cloud Vision)', 'Ask Suskii messages after numbers are removed, the request so far, and short descriptions of your recent requests when you ask about them; payout instructions; database backups; the position or the address you look up; and the photos you upload to Suskii Meet, without their hidden data, your name or your account number'],
            ['Google Maps Platform', 'Shows maps in the app and the web app', 'Your IP address and the map area you view'],
            ['Firebase Cloud Messaging (Google)', 'Delivers push notifications', 'Your push token and a notification that names nothing: our name, a general line and internal reference numbers'],
            ['Flutterwave', 'Card, bank and mobile money payments, refunds, payouts and bank account name checks', "The amount, references and your email address (or one made from your Suskii account number), what you enter on its page, and providers' payout details"],
            ['The bank or mobile money operator that carries a payout we send by hand', 'Pays the provider', "The provider's account number, bank or operator, account name and the amount"],
            ['Google Play', 'Distributes the app, and takes payment for Suskii Meet plans and boosts', "Google's own data about your download and purchases"],
            ['RevenueCat', 'Keeps track of Suskii Meet subscriptions and boosts', 'A random customer reference and the Meet plans and boosts you buy through Google Play, with technical details of the app and device. Never your name, email address or phone number'],
            ['LiveKit', 'Connects in-app calls', 'The sound of a call while it happens (never recorded), your Suskii account ID for the call, and your IP address'],
            ['Resend', 'Sends account emails', 'Your email address and the email, such as a code'],
            ['Sentry', 'Collects crash and error reports', 'Reports without your name, account ID, messages or request content'],
            ['Cloudflare', 'Delivers and protects our websites', 'Your IP address and the pages you request'],
          ],
        },
        {
          kind: 'p',
          text: "We share data with law enforcement agencies, regulators, courts or other authorities when the law requires it, and with emergency services when someone's life or safety is at risk. We report child sexual abuse material to the authorities. We may share data with our professional advisers, such as lawyers and auditors, who must keep it confidential.",
        },
        {
          kind: 'p',
          text: 'If Faberon or Suskii is sold or merged, your data may pass to the new owner under this policy, and we will tell you first.',
        },
        {
          kind: 'p',
          text: 'We do not sell personal data, and we do not share it with advertisers.',
        },
      ],
    },
    {
      heading: '9. Where your data is stored, and transfers abroad',
      blocks: [
        {
          kind: 'p',
          text: "Our database, files and backups are stored in London, United Kingdom, in Supabase's eu-west-2 region and Google Cloud's europe-west2 region. Our server functions may first run in a data centre near you before your data reaches London. Our websites are served from Cloudflare's network, which answers each visitor from a data centre near them. Ask Suskii's requests go to Google's Vertex AI in London, or to Google's global service when London is unavailable, which may process them in another country. Google may also process the check of your Suskii Meet photos in another country. In-app calls pass through LiveKit's servers while they happen and are not stored. Some of the companies in section 8 are based in the United States and may access data from there.",
        },
        {
          kind: 'p',
          text: 'People in Nigeria. Storing and using your data outside Nigeria is a transfer of personal data out of Nigeria. We make such transfers only on a basis the Nigeria Data Protection Act allows: where the recipient is subject to a law, binding corporate rules, contractual clauses, a code of conduct or a certification that gives adequate protection; or where another condition in the Act applies, such as your consent after being told the risks, or the transfer being necessary for our contract with you. We keep a record of the basis for each transfer.',
        },
        {
          kind: 'p',
          text: 'People in Rwanda. Rwandan law requires personal data to be stored in Rwanda unless the National Cyber Security Authority has issued a certificate allowing it to be stored outside Rwanda. We are preparing our registration with the Authority and our request for that certificate.',
        },
        {
          kind: 'p',
          text: 'You can ask us for a copy of the safeguards we rely on (section 17).',
        },
      ],
    },
    {
      heading: '10. How long we keep your data',
      blocks: [
        {
          kind: 'p',
          text: 'We keep personal data only as long as we need it for the reason we collected it, or as long as the law requires. The table lists the periods we apply today. Where it says no fixed period is set yet, nothing deletes that data automatically today: we keep it for the reasons in section 4 and for our legal duties, and we will publish a period here once one is set.',
        },
        {
          kind: 'table',
          head: ['Data', 'How long', 'Counted from'],
          rows: [
            ['Your account and profile', 'Until you delete your account, then 30 days. Longer while a job in progress, an open dispute or money in your wallet is in the way', 'Your request to delete your account'],
            ['Job location trail', '90 days, deleted one calendar month at a time, so up to about 120 days', 'Each position'],
            ["A provider's last position while online", 'Replaced at every update, and deleted when the provider goes offline in the app', 'The update'],
            ['Access notes on a job', 'Until the job is finished or cancelled', 'The job'],
            ['Dispute evidence: the photos and statements each side adds', '180 days, even if you delete your account sooner. The dispute itself (the reason, the outcome and the amounts) is kept with the payment records', 'The dispute being resolved or withdrawn'],
            ['Ask Suskii messages', '90 days', 'The message'],
            ['Ask Suskii conversations, including the draft request', '1 year', 'The start of the conversation'],
            ['Ask Suskii usage counts, with no message text', '400 days', 'The message'],
            ['Suskii Meet chats', '30 days', 'The chat closing: an unmatch, a block, or either person deleting their Meet profile'],
            ['Evidence copied with a Suskii Meet report, and the words of a bio or an answer that says its author is under 18', '90 days, or longer when the law or an authority requires it', 'The report or the review being closed'],
            ['Suskii Meet verification selfie', '30 days, or until an open under-18 or child safety report about you is closed, if that is later', 'The verification decision'],
            ['Suskii Meet safety records (blocked messages and warnings) and messaging pauses', '3 months', 'The event, or the end of the pause'],
            ['A note that Suskii Meet refused an account because of an under-18 date of birth, and when, never the date itself', 'Until the account gives a date of birth again, which it can do after 30 days. If it never does, no fixed period yet', 'The refusal'],
            ['The phones of an account our staff found to belong to someone under 18: a scrambled record, never the date of birth', '1 year', "Our staff's decision"],
            ['Suskii Meet daily suggestions and daily question answers', '7 days', 'The day'],
            ['Suskii Meet profile visits, view counts, winks and pokes', '30 days', 'The day, or the visit'],
            ['Suskii Meet statuses', 'Until they expire or you remove them, then deleted a day later, unless a report about them is still open', 'The status ending'],
            ['Payment, refund, payout, wallet and accounting records', 'No fixed period yet. Kept while needed for the job, refunds, disputes and chargebacks, and for as long as tax and accounting laws require', 'The transaction'],
            ['Payment notices from Flutterwave and RevenueCat, reduced as sections 3 and 7 describe', 'No fixed period yet', 'The notice'],
            ['Provider identity documents and other verification records', 'No fixed period yet. Kept while you are a provider, and afterwards while we need them to show who did a job, prevent fraud or meet a legal duty', 'The account closing'],
            ['Job records: requests, offers, chat messages and photos, call records, proof photos, shop receipts and ratings', 'No fixed period yet. Kept while needed for the job, disputes, safety reports and our legal duties', 'The job closing'],
            ['Disputes, support tickets, reports and fraud flags', 'No fixed period yet', 'The case closing'],
            ['Device records, consent records and the notification list', 'No fixed period yet', 'The record'],
            ['Staff action log', 'No fixed period yet. Nobody can edit or delete it', 'The event'],
            ['Backups', 'Daily backups are kept for 7 days. Any longer-kept backup copy is deleted after at most 120 days', 'The backup'],
          ],
        },
      ],
    },
    {
      heading: '11. How we protect your data',
      blocks: [
        {
          kind: 'p',
          text: 'We protect your data with encryption, strict access rules and logging. No system is perfectly secure, but these measures limit who can see what.',
        },
        {
          kind: 'list',
          items: [
            'All traffic between the app, the websites and our servers is encrypted in transit.',
            'The database lets each person read only their own data and what an errand they are part of needs.',
            "ID numbers, payout account numbers, the mobile number you sign up with, trusted contacts' phone numbers, access notes, business tax numbers and vehicle plates are encrypted inside the database. The keys are held separately, with a protected backup copy.",
            'Provider documents sit in private storage that apps cannot read. Staff open them only through links that expire within 5 minutes, and every view is logged before the link is created.',
            'Staff tools need two-factor sign-in, and staff see only what their role and country need. What staff do is recorded in a log that cannot be edited or deleted.',
            'Push notifications never show a name, an amount or a message, and crash reports are stripped of your identity before they leave the app.',
            "On Android, screens that show your wallet, your payout accounts, or other people's Suskii Meet photos and messages block screenshots and screen recording.",
            'We check that payment notices really come from Flutterwave before acting on them. Payouts through Flutterwave are sent only from one fixed server, and one we send by hand is recorded with who sent it.',
          ],
        },
      ],
    },
    {
      heading: '12. If there is a data breach',
      blocks: [
        {
          kind: 'p',
          text: 'If a breach of personal data is likely to put your rights at risk:',
        },
        {
          kind: 'list',
          items: [
            'in Nigeria, we tell the Nigeria Data Protection Commission within 72 hours of becoming aware of it, and if it is likely to put you at high risk, we tell you straight away, in plain language, with advice on how to protect yourself;',
            'in Rwanda, we tell the National Cyber Security Authority within 48 hours of becoming aware of it, followed by a written report within 72 hours, and we tell you when the law requires it.',
          ],
        },
        {
          kind: 'p',
          text: 'We keep a record of every breach and what we did about it.',
        },
      ],
    },
    {
      heading: '13. Your rights',
      blocks: [
        {
          kind: 'p',
          text: 'You have rights over your personal data. In Nigeria, under the Nigeria Data Protection Act, you can:',
        },
        {
          kind: 'list',
          items: [
            'be told how we use your data, which is what this policy does;',
            'get a copy of your data in a commonly used electronic format;',
            'have data that is wrong, out of date, incomplete or misleading corrected, or deleted if correcting it is not possible;',
            'have your data deleted, subject to the records the law makes us keep;',
            'have its use restricted while a request, an objection or a legal claim is being dealt with;',
            'receive your data in a structured, machine-readable format and have it passed to another organisation;',
            'object to our use of your data, including at any time to direct marketing;',
            'withdraw your consent at any time;',
            'not be subject to a decision based solely on automatic processing that has legal or similarly significant effects on you, and ask for a person to review it, give your side and challenge it; and',
            'complain to the Nigeria Data Protection Commission.',
          ],
        },
        {
          kind: 'p',
          text: 'In Rwanda, under Law N° 058/2021, you can also: get your data and information about how it is used; object; receive your data in a portable format; not be subject to a decision based solely on automatic processing; restrict processing; have your data erased or corrected; name an heir who may exercise rights over your data after your death; and be represented by someone else in exercising your rights. You can complain to the National Cyber Security Authority.',
        },
        {
          kind: 'p',
          text: 'How to use your rights:',
        },
        {
          kind: 'list',
          items: [
            "In the app: edit your profile; remove optional Suskii Meet details; switch off notifications in Settings and location in your phone's settings; delete your Meet profile; or delete your account.",
            'A copy of your data: ask in the app (Profile, then Settings, then Export my data; you get a reference starting EXP) or by email. Our support team prepares the copy and sends it to you.',
            'By email: write to privacy@suskiierrand.com or support@suskiierrand.com.',
          ],
        },
        {
          kind: 'p',
          text: 'We reply without undue delay and within 30 days. We may ask you to prove who you are first, usually by writing from the email address on your account. Using your rights is free.',
        },
      ],
    },
    {
      heading: '14. Deleting your account',
      blocks: [
        {
          kind: 'p',
          text: 'You can delete your account at any time, free of charge, in the app (Profile, then Settings, then Delete account) or in the web app. Full steps are at suskiierrand.com/en/delete-account.',
        },
        {
          kind: 'list',
          ordered: true,
          items: [
            'You are signed out on every device straight away. The meet-ups you host that have not ended yet are cancelled at once and the people going are told. They stay cancelled if you keep your account.',
            'For 30 days you can change your mind by signing in again and choosing Keep my account.',
            'After 30 days we erase your name, profile photo, email address, mobile number and other contact details, your password and Google sign-in, your sessions, trusted contacts, saved places and access notes, favourites, your Ask Suskii history, and the meet-ups you hosted and those you joined. Your Suskii Meet profile is erased as section 7 describes. The account can never be signed in to again.',
            'Some records stay, without your contact details, for the periods in section 10: records of jobs you took part in (requests, payments, refunds, payouts, messages, call records, proofs and ratings), provider verification records, your provider profile, your vehicles, your payout accounts (stored encrypted), the last position recorded while you were online as a provider, disputes and support tickets, referral records, device and consent records, and Suskii Meet safety records. Dispute evidence is erased 180 days after the dispute ends, even if your account is deleted sooner. The location trail of your jobs is deleted on its usual schedule.',
            'Copies in our backups disappear as the backups expire.',
          ],
        },
        {
          kind: 'p',
          text: 'We accept your request straight away and sign you out, even if something is still open. But we cannot erase your account while you have a job in progress, a dispute that is open, or money in your wallet or earnings (including money you owe). In that case the erasure waits until the matter is settled. Write to support@suskiierrand.com if you want to know whether something is in the way.',
        },
      ],
    },
    {
      heading: '15. Children',
      blocks: [
        {
          kind: 'p',
          text: 'Suskii is for adults: you must be 18 or older to use it, as a customer, a provider or a Suskii Meet member. We do not knowingly collect personal data from anyone under 18. If our staff learn that an account belongs to someone under 18, we close it and delete its data. A date of birth typed into Suskii Meet that shows under 18 only closes Suskii Meet for that account for 30 days.',
        },
        {
          kind: 'p',
          text: "If you are worried about a child's safety on Suskii, report it in the app or write to childsafety@suskiierrand.com. Our child safety standards are at suskiierrand.com/en/legal/child-safety.",
        },
      ],
    },
    {
      heading: '16. Changes to this policy',
      blocks: [
        {
          kind: 'p',
          text: 'We will post any change here with a new date at the top. If a change affects how we use your data in a significant way, we will tell you in the app or by email before it takes effect.',
        },
      ],
    },
    {
      heading: '17. Contact and complaints',
      blocks: [
        {
          kind: 'p',
          text: 'Write to us first, at privacy@suskiierrand.com about your personal data or at support@suskiierrand.com about anything else, and we will try to put it right. If you are not satisfied, you can complain:',
        },
        {
          kind: 'list',
          items: [
            'in Nigeria, to the Nigeria Data Protection Commission (NDPC);',
            'in Rwanda, to the National Cyber Security Authority (NCSA); or',
            'to the data protection authority where you live.',
          ],
        },
      ],
    },
  ],
};
