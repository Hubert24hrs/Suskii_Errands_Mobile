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
  notOn: "Meet isn't on for your account yet. Meet-ups are open to everybody.",
  noProfile: "You don't have a Meet profile. Create one in the Android app.",
  summary: '{name} · {photos} approved photos',
  statusActive: 'Active',
  statusPending: 'Photos in review',
  statusDraft: 'Not finished',
  visible: 'Show me in Discover and Nearby',
  paused: 'Pause Meet',
  privacyTitle: 'Privacy',
  hideFromErrandContacts: "Hide me from people I've done errands with",
  showGender: 'Show my gender',
  readReceipts: 'Read receipts',
  blockedTitle: 'Blocked',
  blockedEmpty: "You haven't blocked anyone.",
  unblock: 'Unblock',
  unblockNote: 'Unblocking never brings back a match or a chat.',
  someone: 'Someone',
  deleteTitle: 'Delete Meet profile',
  deleteBody: 'Your Meet profile, photos, matches and chats are erased. Your Suskii Errands account stays.',
  deleteConfirm: 'Delete my Meet profile',
  deleted: 'Your Meet profile was deleted.',
  notificationsTitle: 'Suskii Meet',
  notifSocial: 'Likes, matches and messages',
  notifNudges: 'Reminders',
  notifNote: 'Meet notifications never show a name, a photo or a message on your lock screen.',
};

export default meetEn;
export type MeetDictionary = typeof meetEn;
