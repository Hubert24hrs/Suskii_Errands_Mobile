import errorPageEn from './errorPage.en';

// Where Suskii is open, as this site says it (OD-90). The apps take their list from the server
// (`countries.status`), so the day a country opens or closes this line changes with it (RB-08).
const openIn = 'Nigeria and Rwanda';

const en = {
  meta: {
    title: `Suskii : Errands & Meet | errands and services in ${openIn}`,
    description:
      `Post an errand, get price offers from verified providers near you, agree a price and pay in the app. Suskii : Errands & Meet is open in ${openIn}.`,
  },
  nav: {
    home: 'Home',
    howItWorks: 'How it works',
    services: 'Services',
    becomeProvider: 'Become a provider',
    businesses: 'For businesses',
    safety: 'Safety',
    meet: 'Suskii Meet',
    faq: 'FAQ',
    contact: 'Contact',
    getTheApp: 'Get the app',
  },
  footer: {
    tagline: 'Tell us what you need. Set your price. Negotiate. Get it done.',
    exploreTitle: 'Explore',
    companyTitle: 'Company',
    legalTitle: 'Legal',
    privacy: 'Privacy policy',
    terms: 'Terms of service',
    meetGuidelines: 'Suskii Meet guidelines',
    childSafety: 'Child safety standards',
    deleteAccount: 'Delete your account',
    cities: 'Cities',
    rights: 'Suskii : Errands & Meet. All rights reserved.',
  },
  common: {
    downloadApp: 'Get the app',
    googlePlay: 'Get the app on Google Play',
  },
  home: {
    heroTitle: 'Post an errand. Agree a price. Get it done.',
    heroSubtitle:
      `Tell verified providers near you what you need. They send price offers, you pick one, and you pay in the app. Open in ${openIn}.`,
    heroPrimaryCta: 'Get the app',
    heroSecondaryCta: 'How it works',
    howTitle: 'How it works',
    howTeaser: [
      {
        title: 'Say what you need',
        body: 'Pick a service, describe the job and give a pickup address.',
      },
      {
        title: 'Agree a price',
        body: 'Verified providers near you send price offers. Accept one, or counter with your own price.',
      },
      {
        title: 'Pay and track',
        body: "Pay in the app. Suskii holds the payment while the job is done. You can see the provider's position only after they set off, and only while they keep the job open on their screen.",
      },
    ],
    servicesTitle: 'Errands, deliveries and skilled work',
    servicesBody:
      'Shopping, deliveries, cleaning, repairs, tutoring and more. If what you need is not listed, choose Something else and describe it.',
    servicesCta: 'See the services',
    safetyTitle: 'Safety on your errand',
    safetyBody:
      "Only verified providers can send you offers. Each job has a handover PIN, and an SOS button for you and for the provider. You can see the provider's position only after they set off, and only while they keep the job open on their screen.",
    safetyCta: 'How safety works',
    meetTitle: 'Suskii Meet',
    meetBody:
      'The social side of Suskii, for adults aged 18 and over. See people near you, match, chat privately and find local events and meet-ups.',
    meetCta: 'About Suskii Meet',
    providerTitle: 'Earn as a provider',
    providerBody:
      'Get verified and send your own price on requests near you. Your earnings are paid to your payout account.',
    providerCta: 'Become a provider',
  },
  howItWorks: {
    title: 'How Suskii works',
    subtitle:
      'You post a request and providers send offers. You agree a price, pay in the app and confirm when the job is done. A job you do not confirm is confirmed automatically 24 hours after the provider marks it done.',
    forCustomersTitle: 'For customers',
    customerSteps: [
      {
        title: 'Post your request',
        body: 'Pick a service, describe the job and give a pickup address. You can add a destination and the price you would like to pay.',
      },
      {
        title: 'Compare offers',
        body: 'Verified providers near you send price offers. Accept one, decline it, or counter with your own price.',
      },
      {
        title: 'Pay in the app',
        body: 'You pay the agreed price plus a service charge. The payment screen shows every line and the total before you pay. Suskii holds the payment while the job is done.',
      },
      {
        title: 'Track and confirm',
        body: "You can see the provider's position only after they set off, and only while they keep the job open on their screen. Chat or call in the app, and hand over with a PIN. When the job is done you confirm it. If you do not, it is confirmed automatically 24 hours after the provider marks it done. The payment is released to the provider about 24 hours after the job is confirmed, so if something is wrong, open a dispute before then. A dispute cannot be opened after the payment is released.",
      },
    ],
    forProvidersTitle: 'For providers',
    providerSteps: [
      {
        title: 'Sign up and get verified',
        body: 'Choose Service Provider in the app, pick your services and the area you serve, and send your verification documents. Provider mode opens once Suskii approves them.',
      },
      {
        title: 'Send your price',
        body: 'Open requests for your services near you appear in your feed. Open one and send an offer with your price.',
      },
      {
        title: 'Do the job',
        body: "Enter the customer's pickup PIN to start. Some services ask for a photo or a receipt as proof before you mark the job done.",
      },
      {
        title: 'Get paid',
        body: 'Your earnings are held until the job is confirmed, and for about 24 hours after that so a dispute can still be opened. The customer confirms the job, or it is confirmed automatically 24 hours after you mark it done. On a job with goods money, your earnings also wait until the receipt is approved. They are then sent to your payout account.',
      },
    ],
  },
  services: {
    title: 'Services',
    subtitle:
      'The service list in the app starts with these. Suskii can add services or switch them off, so the app has the current list.',
    // Names and descriptions as the catalogue stores them
    // (supabase/migrations/20261103120100_service_catalogue.sql).
    categories: [
      {
        name: 'Errands & delivery',
        blurb: 'Pick up, drop off or run an errand across town.',
      },
      {
        name: 'Shopping',
        blurb: 'Groceries, market runs and store purchases, bought and brought to you.',
      },
      {
        name: 'Cleaning & laundry',
        blurb: 'Home cleaning, washing and ironing.',
      },
      {
        name: 'Moving',
        blurb: 'Help moving house, furniture or heavy loads.',
      },
      {
        name: 'Plumbing, electrical & repairs',
        blurb: 'General fixes around the home or office.',
      },
      {
        name: 'Personal assistance',
        blurb: 'An extra pair of hands for queues, appointments and everyday tasks.',
      },
      {
        name: 'Document delivery',
        blurb: 'Documents picked up and delivered, signed for on arrival.',
      },
      {
        name: 'Food pickup',
        blurb: 'Collect a food order from a restaurant or vendor.',
      },
      {
        name: 'Transportation assistance',
        blurb: 'Getting people or things from one place to another.',
      },
      {
        name: 'Technical & business services',
        blurb: 'Device setup, printing, registrations and office support.',
      },
      {
        name: 'Event assistance',
        blurb: 'Setup, serving and running around on the day of an event.',
      },
      {
        name: 'Mechanics',
        blurb: 'Vehicle checks and repairs.',
      },
      {
        name: 'Fashion design',
        blurb: 'Tailoring, alterations and made-to-measure clothing.',
      },
      {
        name: 'Beauty & hair',
        blurb: 'Hair, makeup, nails and grooming.',
      },
      {
        name: 'Plumbing',
        blurb: 'Leaks, pipes, taps and water systems.',
      },
      {
        name: 'Electrical',
        blurb: 'Wiring, sockets, lighting and electrical faults.',
      },
      {
        name: 'Carpentry',
        blurb: 'Furniture, doors and woodwork.',
      },
      {
        name: 'Catering & cooking',
        blurb: 'Meals cooked for your home or event.',
      },
      {
        name: 'Photography',
        blurb: 'Photos for events, portraits and products.',
      },
      {
        name: 'Tutoring & lessons',
        blurb: 'Lessons at home or online.',
      },
      {
        name: 'Something else',
        blurb: 'Describe what you need if it is not listed.',
      },
    ],
  },
  providers: {
    title: 'Become a provider',
    subtitle: `Offer your services on Suskii in ${openIn}, and send your own price on each job.`,
    requirementsTitle: 'What you need',
    requirements: [
      'The Suskii app, which is on Google Play for Android phones',
      'To be 18 or older',
      "A valid ID card, such as a national ID card, a passport or a driver's licence: you type its number and send a photo of it. The kinds of ID accepted are set per country, and a Suskii Verification Officer reviews them by hand",
      'A payout account to be paid into. In Nigeria the name on the account is checked before it can receive money. In Rwanda only the format of the number is checked and the name cannot be confirmed, so check the number carefully',
    ],
    earningsTitle: 'How you are paid',
    earningsBody:
      'Suskii keeps a commission on the agreed price, and each job shows you the agreed price, the commission and the amount you receive. Your earnings are held until the job is confirmed, and for about 24 hours after that so a dispute can still be opened. The customer confirms the job, or it is confirmed automatically 24 hours after you mark it done. On a job with goods money, your earnings also wait until the receipt is approved. They are then sent to your payout account. You can also withdraw your available balance yourself. Larger withdrawals need staff approval.',
    cta: 'Get the app on Google Play',
  },
  businesses: {
    title: 'Suskii for businesses',
    subtitle: 'Order services for your company, or offer its services to customers.',
    points: [
      {
        title: 'Request for your business',
        body: 'Choose Business when you post a request. You can add a purchase order reference, a cost centre and an on-site contact.',
      },
      {
        title: 'Provide as a business',
        body: 'Register your business, and Suskii verifies it before it can make offers. Every worker passes provider verification before they can be given a job.',
      },
      {
        title: 'Assign the work',
        body: 'A job can be passed to a different worker until someone sets off. You can keep a list of your vehicles and assign each one to a worker.',
      },
    ],
    cta: 'Contact us',
  },
  safety: {
    title: 'Safety on your errand',
    subtitle: 'What Suskii does on each job, and where its limits are.',
    features: [
      {
        title: 'Verified providers',
        body: 'Only verified providers can send offers. A Suskii Verification Officer reviews their documents by hand first.',
      },
      {
        title: 'Handover PIN',
        body: 'The provider starts the job by entering your pickup PIN. A job with a drop-off also needs your delivery PIN before it can be marked done.',
      },
      {
        title: 'Live tracking, chat and calls',
        body: "Once a provider is assigned you can chat with them and call them in the app. Calls are not recorded and share no phone numbers. You can see the provider's position only while they are on the way, have arrived or are working, and only while they keep the job open on their screen. If they lock the phone or switch to another app, the position stops updating, and the map shows the last place we know and how long ago that was.",
      },
      {
        title: 'Held payment and disputes',
        body: 'Suskii holds your payment while the job is done. If something goes wrong after you pay, open a dispute. A dispute officer who was not involved in the job decides it. Open the dispute before the payment is released to the provider, which happens about 24 hours after the job is confirmed. A job you do not confirm is confirmed automatically 24 hours after the provider marks it done.',
      },
      {
        title: 'SOS',
        body: "The customer and the provider each have an SOS button on the job screen, and the customer also has one on the tracking screen. It alerts Suskii's safety team. Suskii is not an emergency service, so if you are in danger, call the emergency services first.",
      },
      {
        title: 'Ratings',
        body: "After a job, the customer and the provider can rate each other. Each offer shows the provider's rating. In the Android app, each offer also shows the share of jobs the provider completes.",
      },
    ],
  },
  meet: {
    title: 'Suskii Meet',
    subtitle:
      'The social side of Suskii. Adults can see people near them, match, chat privately and find local events and meet-ups.',
    features: [
      {
        title: 'Adults only',
        body: 'Meet is open to everyone aged 18 and over. Before you make a Meet profile, match, chat, host a meet-up or join one, you enter your date of birth, and by joining you agree to the Suskii Meet terms and community guidelines. You can look at meet-ups without this step.',
      },
      {
        title: 'In the Android app',
        body: 'Profiles, matching and chat are in the Suskii app for Android. The Suskii website has meet-ups and your Meet account controls.',
      },
      {
        title: 'Photos are checked first',
        body: 'Every photo is checked for nudity and violence before another member sees it. You can report or block anyone, and a person on our team looks at every report.',
      },
      {
        title: 'Free, with optional plans',
        body: 'You can use Meet on the free plan. Premium, Gold and VIP are optional paid memberships, bought through Google Play where they are offered. The price is the one Google Play shows you.',
      },
    ],
    guidelinesCta: 'Read the Suskii Meet guidelines',
    cta: 'Get the app',
  },
  referrals: {
    metaTitle: 'Invitation',
    title: 'Join Suskii',
    subtitle:
      `Post an errand, get price offers from verified providers near you and agree a price. Suskii is open in ${openIn}.`,
    rewardsNote:
      'Referral rewards are not paid at the moment. A code only shows who invited you.',
    invitedTitle: 'You were invited to Suskii',
    codeLabel: 'Referral code',
    invitedBody:
      'You can join without this code. To use it, type it under "Referral code" on the page that asks for your mobile number when you sign up. If you have already signed up, you can still add it on the Invite friends page, until your first errand or job.',
    steps: [
      {
        title: 'Get the app',
        body: 'Suskii is on Google Play for Android phones. You can also use it in a web browser at app.suskiierrand.com.',
      },
      {
        title: 'Create an account',
        body: 'Sign up with an email address and a password. We email you a 6-digit code to confirm the address. You can also sign up with Google. Then we ask for your mobile number, and you can type a referral code on the same page.',
      },
      {
        title: 'Choose how you use Suskii',
        body: 'Post errands as a customer, or offer your services as a provider once Suskii has verified you.',
      },
    ],
    cta: 'Get the app',
  },
  faq: {
    title: 'Frequently asked questions',
    items: [
      {
        q: 'Where is Suskii available?',
        a: `Suskii is open in ${openIn}. The app is on Google Play for Android phones, and there is no iPhone app. You can also use Suskii in a web browser at app.suskiierrand.com.`,
      },
      {
        q: 'How is the price set?',
        a: 'You post a request and verified providers near you send price offers. You can accept an offer, decline it or counter with your own price. The price you agree is the price of the job.',
      },
      {
        q: 'What do I pay?',
        a: 'The agreed price plus a service charge. The payment screen shows every line and the total before you pay. If the provider has to buy goods for you, you can prepay goods money. It goes to the provider only against a receipt, and any unspent part is refunded to you.',
      },
      {
        q: 'How do I pay?',
        a: "You pay in the app once a price is agreed. The payment methods on offer depend on your country. Suskii holds the payment while the job is done. You confirm the job when it is done. If you do not, it is confirmed automatically 24 hours after the provider marks it done. The provider's share is released about 24 hours after the job is confirmed, so if something is wrong, open a dispute before then.",
      },
      {
        q: 'Who are the providers?',
        a: 'Individuals and businesses who offer their services on Suskii. A provider can send offers only after a Suskii Verification Officer has reviewed their documents and approved them.',
      },
      {
        q: 'What if something goes wrong?',
        a: 'Before you pay, you can cancel a request for free, except while a checkout is open. A checkout you start and do not finish closes by itself after about 30 minutes, and then you can cancel again. After you pay, open a dispute from the job screen, and a dispute officer who was not involved in the job decides what is refunded. Open the dispute before the payment is released to the provider, which happens about 24 hours after the job is confirmed. It cannot be opened after that. You can also reach support from Help & support in the app, or by email.',
      },
      {
        q: 'How do providers get paid?',
        a: "Earnings are held until the job is confirmed, and for about 24 hours after that so a dispute can still be opened. The customer confirms the job, or it is confirmed automatically 24 hours after the provider marks it done. On a job with goods money, earnings also wait until the receipt is approved. They are then sent to the provider's payout account.",
      },
      {
        q: 'Can I use Suskii for my business?',
        a: 'Yes. You can post requests for your business, and a verified business can offer services and give jobs to its workers.',
      },
      {
        q: 'What is Suskii Meet?',
        a: 'The social side of Suskii, for adults aged 18 and over. You can see people near you, match, chat privately and find local events and meet-ups. Profiles, matching and chat are in the Android app.',
      },
      {
        q: 'Do referral codes earn rewards?',
        a: 'Not at the moment. Referral rewards are not paid for now. You can still type the code of the friend who invited you when you sign up. If you have already signed up, you can add it on the Invite friends page, until your first errand or job.',
      },
    ],
  },
  contact: {
    title: 'Contact us',
    subtitle: 'Questions about Suskii, partnerships or press: write to us.',
    emailLabel: 'Email support',
    emailAddress: 'support@suskiierrand.com',
    inAppTitle: 'Help & support in the app',
    inAppBody:
      'If you have an account, open Profile, then Help & support, and create a ticket. Support works through tickets and email. There is no phone line or live chat.',
  },
  legal: {
    privacyTitle: 'Privacy policy',
    termsTitle: 'Terms of service',
    meetGuidelinesTitle: 'Suskii Meet guidelines',
    childSafetyTitle: 'Child safety standards',
    childSafetyDescription:
      'Suskii : Errands & Meet has zero tolerance for child sexual abuse and exploitation. How to report a concern, and what we do about it.',
  },
  cities: {
    cta: 'Get the app',
  },
  city: {
    lagos: { name: 'Lagos', tagline: 'Suskii is open across Nigeria, Lagos included.' },
    abuja: { name: 'Abuja', tagline: 'Suskii is open across Nigeria, Abuja included.' },
    'port-harcourt': {
      name: 'Port Harcourt',
      tagline: 'Suskii is open across Nigeria, Port Harcourt included.',
    },
    ibadan: { name: 'Ibadan', tagline: 'Suskii is open across Nigeria, Ibadan included.' },
    kano: { name: 'Kano', tagline: 'Suskii is open across Nigeria, Kano included.' },
    kigali: { name: 'Kigali', tagline: 'Suskii is open across Rwanda, Kigali included.' },
  },
  notFound: {
    title: 'Page not found',
    body: 'The page you are looking for does not exist or has moved.',
    cta: 'Back to home',
  },
  errorPage: errorPageEn,
  payReturn: {
    metaTitle: 'Payment',
    title: "We're confirming your payment",
    body: 'Go back to the Suskii app. Your request updates on its own once the payment is confirmed, and Suskii holds the money until the job is done.',
    notCompletedTitle: 'Payment not completed',
    notCompletedBody: "If you didn't finish paying, go back to the Suskii app and try again.",
    webPrompt: 'Paid on the Suskii website instead?',
    webCta: 'Continue on the website',
  },
  deleteAccount: {
    title: 'Delete your Suskii account',
    subtitle:
      'You can delete your account at any time, from the app or from the web. Nothing is charged and no reason is needed.',
    steps: [
      {
        title: 'In the app',
        body: 'Open Profile, then Settings, and tap Delete account. Confirm, and you are signed out on every device.',
      },
      {
        title: 'On the web',
        body: 'Sign in at app.suskiierrand.com with the same email and password, or with Google, open Settings, and choose Delete account.',
      },
      {
        title: 'Changed your mind?',
        body: 'Sign in again before the deletion date and choose Keep my account. Your account is as you left it, but the meet-ups you were hosting stay cancelled.',
      },
    ],
    whatHappensTitle: 'What is deleted, and what is kept',
    whatHappens: [
      'When you ask for the deletion, the meet-ups you host that have not ended yet are cancelled at once, and the people going are told.',
      'After a 30-day grace period the name, phone number and email address on your account, your trusted contacts and your favourites are erased, and the account can no longer be signed in to.',
      'Records of jobs you took part in stay with those jobs for as long as the law and dispute rules require. That covers each request and its addresses, and the payments, refunds, payouts, messages, proofs and disputes. It also covers the ratings you gave and received, with any comments. A business request also keeps the on-site contact name and phone number given for it.',
      'Support tickets you created are kept, with their messages. So are the SOS alerts you raised, with any location sent with them.',
      'If you ever added a payout account, its details (the name on the account and the account or mobile money number) are kept, even for an account you removed.',
      'If you were a provider, your ID number, the documents you uploaded for verification (such as the photo of your ID) and your verification results are kept. So are the bio and business name on your provider profile. The privacy policy lists how long identity documents and payment records are kept.',
      'Deletion waits while you have an open request or job, an open dispute, or a balance left in your wallet or earnings. If one is still open when the 30 days end, your account is deleted once it is settled. The app does not tell you that the deletion is waiting, so email support@suskiierrand.com if you are not sure your account was deleted.',
      'Your Suskii Meet profile goes too: your photos, prompts, preferences, likes, matches and statuses are erased. Anyone you were chatting with keeps their copy of that chat for 30 days so they can still report it, and then it is deleted for both of you.',
      'You can delete just your Suskii Meet profile instead, with Delete Meet profile inside Meet, and keep your Suskii account.',
    ],
    contact: 'No longer have access to your email or Google account? Email support@suskiierrand.com and we will verify it is you.',
  },
};

export default en;
export type Dictionary = typeof en;
