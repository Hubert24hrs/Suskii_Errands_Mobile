/**
 * The Suskii Meet community guidelines, version 1 (`meet.guidelines_version` 1; the
 * `legal_documents` rows of type `meet_guidelines` in 20261202120100 point here). Joining Meet is
 * agreeing to this version, and the check-in records which one (OD-84), so a change of substance is
 * a new version: raise `meet.guidelines_version` and add a row, and everybody agrees again.
 *
 * Published as a draft on the OD-34 precedent (publish now, counsel reviews afterwards). Points
 * counsel has not confirmed: the prohibited-conduct list (OD-24, OD-50) and the ban rules (RB-17).
 * It describes the system as built on 2026-12-22: the contact and money filter (design §8.2), the
 * automatic holds a report places (OD-49, ADR-0031), and photos that Google Cloud Vision checks
 * before anybody else sees them (ADR-0065). It names no safety tool Meet lacks:
 * trip sharing exists only for errand requests (`trip_share_links.request_id`), and the Meet Safety
 * centre has reporting and emergency numbers but no SOS button. It says "suspension", not
 * "permanent ban", because a permanent ban needs two admins (`admin_meet_approve_ban`).
 *
 * docs/store/meet-copy-rules.md applies, and this file is inside the CI grep. The guidelines forbid
 * paid company without naming it in the words that list forbids, so no exemption is needed. No
 * dashes as punctuation in this copy (owner rule, 2026-12-01). English only.
 *
 * 20 December 2026: an appeal names the email address on the account, not the phone number, because
 * sign-in is by email and a new account may have no phone. No rule changes, so this is still
 * version 1 and nobody accepts again.
 *
 * 22 December 2026: how photos are checked, that a meet-up can be reported too, and that the phones
 * barred are those of a profile staff found to be under 18, never of somebody who typed an under-18
 * date (ADR-0064). What a member may and may not do is unchanged, so still version 1, and the date
 * on the page stays.
 */

import type { PolicySection } from './privacy-policy';

export const meetGuidelines: { updated: string; sections: PolicySection[] } = {
  updated: '20 December 2026',
  sections: [
    {
      heading: 'Who Suskii Meet is for',
      blocks: [
        {
          kind: 'p',
          text: 'Suskii Meet is the part of the Suskii : Errands & Meet app for meeting new people nearby, in Nigeria and Rwanda. It is for adults only: you must be 18 or older. By using Meet you agree to these guidelines and to our terms of service.',
        },
        {
          kind: 'list',
          items: [
            'One Meet profile per person, and it must be yours.',
            'If you meet someone on Meet who seems to be under 18, report them with the Under 18 reason. Their profile leaves discovery straight away.',
            'Our child safety standards apply to everything on Meet: suskiierrand.com/en/legal/child-safety',
          ],
        },
      ],
    },
    {
      heading: 'Be yourself',
      blocks: [
        {
          kind: 'list',
          items: [
            'Use your real first name and recent photos of you. No photos of other people, famous people, cartoons or stock images.',
            'No photos of children, even your own.',
            'No nudity or sexual content in photos, statuses, prompts or your bio.',
            'Do not pretend to be someone else, or say you are verified when you are not.',
          ],
        },
      ],
    },
    {
      heading: 'Respect and consent',
      blocks: [
        {
          kind: 'list',
          items: [
            'Be kind. No insults, harassment, threats or hate about anyone\'s tribe, religion, gender, disability or where they come from.',
            'No means no. If someone does not reply, unmatches or says they are not interested, leave it there.',
            'Do not send sexual messages or images to anyone who has not clearly said they want them, and never pressure anyone to send one.',
            'Never share a screenshot, photo or message someone sent you on Meet anywhere else.',
          ],
        },
      ],
    },
    {
      heading: 'Money has no place in Meet',
      blocks: [
        {
          kind: 'list',
          items: [
            'Never ask anyone for money, transport fare, airtime, gift cards, bank details or a loan, and never send them to someone you met on Meet.',
            'Never offer or ask for money or gifts in return for a date, company, photos or a relationship. Meet is not for paid dating.',
            'No selling, investment offers, crypto or forex schemes, or business promotion.',
            'If anyone asks you for money, it is almost always a scam. Report them with the Asking for money or gifts reason.',
          ],
        },
      ],
    },
    {
      heading: 'Keep contact details private until you trust someone',
      blocks: [
        {
          kind: 'p',
          text: 'Keep the conversation in Suskii until you know someone. Meet does not deliver messages that contain a phone number, an email address, a link or a social media handle, or that ask for money. You see why your message was not sent, and the other person never sees it.',
        },
        {
          kind: 'p',
          text: 'Repeated attempts to get round this pause your messages for 24 hours.',
        },
      ],
    },
    {
      heading: 'Meeting in person',
      blocks: [
        {
          kind: 'list',
          items: [
            'Meet in a busy public place, in daylight if you can, and never at someone\'s home on a first meeting.',
            'Tell a friend where you are going, who you are meeting and when you expect to be back.',
            'Arrange your own transport there and back.',
            'If you feel unsafe, leave. In an emergency call 112; the Safety centre in Meet lists the local emergency numbers.',
          ],
        },
      ],
    },
    {
      heading: 'Photos are checked first',
      blocks: [
        {
          kind: 'p',
          text: 'Your photos are checked before anyone else sees them. Automatic checks confirm that each upload is a real image of a supported size, remove hidden data such as where the photo was taken, flag exact copies of photos already on another member\'s profile, and look for nudity and violence. A photo that passes appears at once. If a check finds a possible problem, or cannot run, someone on our team looks at the photo first, and you see "In review" until then. No check catches everything. If you see a photo that breaks these guidelines, report it and we will act on it.',
        },
      ],
    },
    {
      heading: 'Reports, blocks and automatic holds',
      blocks: [
        {
          kind: 'list',
          items: [
            'You can report any profile, photo, status, message or meet-up. The person is never told who reported them.',
            'A report keeps a copy of what you reported, and for a message the ten messages before it, so the evidence survives even if the other person deletes their account.',
            'Blocking is immediate. You disappear from each other everywhere in Suskii, any match and chat between you closes, and they are not told.',
            'A report that someone may be under 18, a child-safety report, or a bio or an answer that says its author is under 18 takes that profile out of discovery straight away, automatically.',
            'Reports go to the Suskii safety team, child-safety reports first.',
            'If several different members report the same person, that person is held out of discovery automatically until the safety team has looked at the reports.',
          ],
        },
      ],
    },
    {
      heading: 'What happens if you break these guidelines',
      blocks: [
        {
          kind: 'p',
          text: 'Depending on what happened, we may remove the content, limit what you can do on Meet for a while, suspend your Meet profile, or ban you from Meet. Anything involving a child, a Meet profile of someone under 18, or coming back after a ban means a suspension from Meet and a block on the phones you used. We report child sexual abuse material to the authorities.',
        },
        {
          kind: 'p',
          text: 'If you think we got it wrong, write to support@suskiierrand.com with the email address on your account and we will look again.',
        },
      ],
    },
  ],
};
