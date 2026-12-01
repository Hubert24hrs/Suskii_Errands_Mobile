import type { MeetDictionary } from './meet.en';

// Pidgin for the Meet v5 website pages; waits for a native speaker's
// sign-off like the app's (OD-50).
const meetPcm = {
  landingTitle: 'Suskii Meet',
  landingBody: 'Meet new people wey dey near you, privately. Meet profiles, chat and status dey inside the Android app, na only for adults.',
  getApp: 'Get the Android app',
  eventsTitle: 'Meet-ups and events',
  eventsBody: 'Meet-ups wey dey near you still dey here for the website: join one, or host your own for public place.',
  eventsCta: 'See meet-ups',
  accountCta: 'Your Meet account',
  accountTitle: 'Your Meet account',
  accountBody: 'Who fit see you, your privacy and the people wey you block. Every other thing dey inside the app.',
  notOn: 'Meet never open for your account yet. Meet-ups dey open for everybody.',
  noProfile: 'You no get Meet profile. Create one for the Android app.',
  summary: '{name} · {photos} photos wey dem approve',
  statusActive: 'Active',
  statusPending: 'Dem dey check your photos',
  statusDraft: 'E never finish',
  visible: 'Show me for Discover and Nearby',
  paused: 'Pause Meet',
  privacyTitle: 'Privacy',
  hideFromErrandContacts: 'Hide me from people wey I don do errand with',
  showGender: 'Show my gender',
  readReceipts: 'Read receipts',
  blockedTitle: 'People wey I block',
  blockedEmpty: 'You never block anybody.',
  unblock: 'Unblock',
  unblockNote: 'If you unblock, match or chat no go come back.',
  someone: 'Somebody',
  deleteTitle: 'Delete Meet profile',
  deleteBody: 'Your Meet profile, photos, matches and chats go clear. Your Suskii Errands account go remain.',
  deleteConfirm: 'Delete my Meet profile',
  deleted: 'Your Meet profile don delete.',
  notificationsTitle: 'Suskii Meet',
  notifSocial: 'Likes, matches and messages',
  notifNudges: 'Reminders',
  notifNote: 'Meet notifications no dey show name, photo or message for your lock screen.',
} satisfies MeetDictionary;

export default meetPcm;
