// Suskii Meet v5 on the website (design §7.1, OD-39): a landing, the
// account controls and the notification categories. Discovery, photos,
// chat, statuses and games are in the Android app only. Copy rules:
// docs/store/meet-copy-rules.md.

const meetEn = {
  landingTitle: 'Suskii Meet',
  landingBody: "Meet new people near you, privately. Meet's profiles, chat and statuses are in the Android app, for adults only.",
  getApp: 'Get the Android app',
  eventsTitle: 'Meet-ups and events',
  eventsBody: 'Meet-ups near you stay here on the website: join one, or host your own in a public place.',
  eventsCta: 'Browse meet-ups',
  accountCta: 'Your Meet account',
  accountTitle: 'Your Meet account',
  accountBody: 'Your visibility, privacy and blocks. Everything else is in the app.',
  notOn: "Suskii Meet isn't available for your account right now. You can still look at meet-ups here.",
  noProfile: "You don't have a Meet profile. Create one in the Android app.",
  // The server closes the profile to these two, and lets them undo a block and delete it.
  suspended: 'Your Meet access is paused for now.',
  guidelinesChanged:
    'Our community guidelines have changed. To go on using Meet, read and accept them in the Android app.',
  stillHere: 'Here you can still unblock people and delete your Meet profile.',
  summary: '{name} · {photos} approved photos',
  statusActive: 'Active',
  statusPending: 'Photos in review',
  statusDraft: 'Not finished',
  visible: 'Show me in Discover and Nearby',
  paused: 'Pause Meet',
  pausedNote: 'Hide your profile until you come back. Your matches and chats stay.',
  privacyTitle: 'Privacy',
  hideFromErrandContacts: "Hide me from people I've done errands with",
  showGender: 'Show my gender',
  readReceipts: 'Read receipts',
  blockedTitle: 'Blocked',
  blockedEmpty: "You haven't blocked any Meet profiles.",
  unblock: 'Unblock',
  unblockNote: 'Unblocking never brings back a match or a chat.',
  someone: 'Someone',
  deleteTitle: 'Delete Meet profile',
  deleteBody:
    'Your Meet profile, photos and matches are erased. Your chats close, and a copy is kept for 30 days, then deleted for both of you. Your Suskii account stays.',
  // Only for somebody whose plan renews, here and where the whole account is deleted.
  deletePlan: 'This does not cancel your paid Meet plan. Cancel it in {store}.',
  storePlay: 'Google Play',
  storeApple: 'the App Store',
  deleteConfirm: 'Delete my Meet profile',
  deleted: 'Your Meet profile was deleted.',
  // Asked once, before somebody hosts or joins a meet-up (components/MeetAge.tsx).
  ageTitle: 'Your date of birth',
  ageBody: 'Only people of 18 and over can host or join a meet-up. We never show the date.',
  ageLabel: 'Date of birth',
  ageIs: 'You are {age}',
  ageContinue: 'Continue',
  ageTermsPrefix: 'By continuing you agree to the',
  ageTermsLink: 'Suskii Meet terms and community guidelines',
  notYetTitle: "You're not 18 yet",
  notYetBody: 'Meet-ups are only for people aged 18 and over.',
  notYetBack: 'Go back',
  notYetSupport: 'Entered the wrong date? Contact support',
  unavailableTitle: "Meet isn't available on this account",
  unavailableSupport: 'If you think this is a mistake, contact support.',
  notificationsTitle: 'Suskii Meet',
  notifSocial: 'Likes, matches and messages',
  notifNudges: 'Reminders',
  notifNote: 'Meet notifications never show a name, a photo or a message on your lock screen.',
};

export default meetEn;
export type MeetDictionary = typeof meetEn;
