// The Content waiting tab's rules: why something is there, and what allowing or removing it does.
// Pure and import-free at runtime (type imports only), so `node --test` can load it.
//
// The server decides again (admin_meet_decide_case), and what follows from a decision is written in
// private.meet_case_decided and private.meet_apply_photo_decision. Change this with them.

import type { MeetPhotoReason, MeetWaitingItem } from '../mocks/types';

/** The most one call of the queue returns (admin_meet_moderation_queue). */
export const WAITING_LIMIT = 200;

type Judged = Pick<
  MeetWaitingItem,
  'kind' | 'labels' | 'visibility' | 'priority' | 'held' | 'profileNow'
>;

/** Somebody who may be under 18: two hours to act. */
export function isUrgentItem(item: Pick<MeetWaitingItem, 'priority'>): boolean {
  return item.priority === 1;
}

/**
 * Reported content is decided from its report: allowing it here would leave the report open with
 * nothing behind it, and its steps for child safety unread.
 */
export function decidedHere(item: Pick<MeetWaitingItem, 'openReports'>): boolean {
  return item.openReports === 0;
}

/** Brought here by a count of strikes or reports: there is a person to look at, and no content. */
export function aboutThePerson(item: Pick<MeetWaitingItem, 'kind' | 'labels'>): boolean {
  return (
    item.kind === 'meet_profile' &&
    !item.labels.includes('text') &&
    (item.labels.includes('strikes') || item.labels.includes('risk'))
  );
}

/**
 * A bio or an answer that says its writer is a child. It hides the whole person, and a new profile
 * of theirs, until the case is decided, and either answer ends that
 * (private.meet_child_words_decided). The labels do not say whose word `underage` is: an answer the
 * filter holds for something else has it from a report, and shows them again once that is dismissed.
 */
export function hidesTheirProfile(
  item: Pick<MeetWaitingItem, 'kind' | 'labels' | 'priority' | 'held' | 'profileNow'>,
): boolean {
  return (
    isUrgentItem(item) &&
    item.labels.includes('text') &&
    (item.kind === 'meet_profile' || item.kind === 'meet_prompt') &&
    (item.held || !item.profileNow)
  );
}

export interface WaitingWords {
  /** Google's findings by category, and `unknown`. */
  found: Record<string, string>;
  smallCopyOnly: string;
  unavailable: string;
  newPhoto: string;
  firstPhoto: string;
  /** `{reason}` is the reason the reporter chose. */
  reported: string;
  /** What our own filter and counts write. */
  labels: Record<string, string>;
  unknown: string;
}

/** Why it is here, in words, the weightiest first. Never empty, and never a code. */
export function waitingReasons(
  item: Pick<MeetWaitingItem, 'labels' | 'photoCheck' | 'firstPhoto'>,
  words: WaitingWords,
  reportReasons: Record<string, string>,
): string[] {
  const { labels, photoCheck } = item;
  const has = (label: string) => labels.includes(label);
  const out: string[] = [];

  if (photoCheck?.result === 'flagged') {
    const found = photoCheck.found.length > 0 ? photoCheck.found : ['unknown'];
    out.push(...found.map((code) => words.found[code] ?? words.found.unknown));
    if (photoCheck.smallCopyOnly) out.push(words.smallCopyOnly);
  } else if (photoCheck?.result === 'unavailable') {
    out.push(words.unavailable);
  }
  // `harassment` is a word of the filter's and a reason of a reporter's: a report explains it.
  const reported = has('report') ? labels.filter((code) => code in reportReasons) : [];
  out.push(...reported.map((code) => words.reported.replace('{reason}', reportReasons[code])));
  out.push(
    ...labels
      // A count names its own subject, so the filter's word for it would only repeat it.
      .filter((code) => code in words.labels && !reported.includes(code))
      .filter((code) => !(has('risk') && code === 'solicitation'))
      .map((code) => words.labels[code]),
  );
  if (has('photo') && out.length === 0) out.push(words.newPhoto);
  if (item.firstPhoto) out.push(words.firstPhoto);
  return out.length > 0 ? [...new Set(out)] : [words.unknown];
}

export type WaitingDecision = 'allow' | 'remove';

export type WaitingEffect =
  | 'nothing'
  | 'gone'
  | 'stays'
  | 'shows'
  | 'showsNow'
  | 'showsWithout'
  | 'showsStatus'
  | 'comesDown'
  | 'neverShown'
  | 'clearsBio';

/** What becomes of the content. */
export function effectOf(item: Judged, decision: WaitingDecision): WaitingEffect {
  if (aboutThePerson(item)) return 'nothing';
  if (hidesTheirProfile(item)) {
    // The case keeps the words it was opened for, so what counts is the profile they have by now.
    if (!item.profileNow) return 'gone';
    return decision === 'allow' ? 'showsNow' : 'showsWithout';
  }
  if (item.visibility === 'gone') return 'gone';
  if (decision === 'allow') {
    if (item.visibility === 'shown') return 'stays';
    // A status lasts 24 hours, and the wait counts.
    return item.kind === 'meet_status' ? 'showsStatus' : 'shows';
  }
  if (item.kind === 'meet_profile') return 'clearsBio';
  return item.visibility === 'shown' ? 'comesDown' : 'neverShown';
}

/**
 * What the person sees of it. They are notified either way about a photo or their own profile
 * words, only of a removal when somebody reported it, and never about a chat, a game or a count.
 */
export function seenByThem(
  item: Judged,
  decision: WaitingDecision,
): 'approved' | 'refused' | 'goneQuietly' | 'nothing' {
  const has = (label: string) => item.labels.includes(label);
  if (has('photo') || has('text') || (decision === 'remove' && has('report'))) {
    return decision === 'allow' ? 'approved' : 'refused';
  }
  return effectOf(item, decision) === 'comesDown' ? 'goneQuietly' : 'nothing';
}

/** Whether removing it needs one of the reasons of RB-17 section 2: a photo, or a photo status. */
export function needsPhotoReason(
  item: Pick<MeetWaitingItem, 'kind' | 'picturePaths'>,
  decision: WaitingDecision,
): boolean {
  return decision === 'remove' && (item.kind === 'meet_photo' || item.picturePaths.length > 0);
}

/** Refusing a photo as under 18 hides the whole profile and opens an urgent report about it. */
export function opensUrgentReport(reason: MeetPhotoReason | null): boolean {
  return reason === 'underage_appearance';
}
