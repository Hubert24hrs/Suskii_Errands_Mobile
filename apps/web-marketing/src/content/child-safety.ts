/**
 * The child sexual abuse and exploitation (CSAE) standards page Google Play's Child Safety
 * Standards policy requires of social and dating apps (Meet v5 design §8.11; owner, 2026-12-01:
 * "do everything for me"). Published as a draft on the OD-34 precedent of the privacy policy and
 * the terms: publish now, counsel reviews afterwards. Points counsel has not confirmed (OD-42):
 *
 *  - the Nigerian and Rwandan authorities confirmed CSAM is reported to, and the route
 *    (VERIFY-IN-RESEARCH; RB-17 escalates to the owner the same day until counsel names them);
 *  - how long evidence is kept when an authority asks for it, which the law of each country sets;
 *  - the 24-hour reply to the child-safety mailbox, which is the owner's commitment, not a legal one.
 *
 * Verified 2026-12-01 [V]: Google Play's Child Safety Standards policy (Developer Policy Center,
 * support.google.com/googleplay/android-developer/answer/9878809) asks for published standards that
 * prohibit CSAE, an in-app feedback mechanism, action on CSAM including removal, compliance with
 * child safety laws including a process to report confirmed CSAM to the National Center for Missing
 * and Exploited Children or the relevant regional authority, and a designated point of contact.
 * NCMEC's CyberTipline takes public reports at report.cybertip.org (missingkids.org/gethelpnow/
 * cybertipline). Whether the Internet Watch Foundation runs a reporting portal for Nigeria or
 * Rwanda was not confirmed, so the page does not name one (VERIFY-IN-RESEARCH).
 *
 * The page names the app exactly as Google Play does: "Suskii : Errands & Meet" since the rename of
 * 2026-12-08 (ADR-0044), so it is deployed once Play has approved that name. It describes the system as
 * built on 2026-12-22: every Meet photo is checked by Google Cloud Vision for nudity and violence
 * before anybody else sees it, and one that is doubtful or could not be checked waits for a person
 * (ADR-0065, which must be deployed before this page goes up; RB-08 has the order). The check judges
 * nobody's age and compares nothing with known abuse images, so the page must never suggest that it
 * finds either. An under-18 date closes the account for 30 days, not the phone (ADR-0064), and
 * hosting or joining a meet-up asks for the date too (`create_meetup`, `join_meetup`). The page
 * promises only what one admin can do: a single super_admin can suspend for up to a year and bar
 * the devices (`admin_meet_suspend`), while a permanent ban needs a second admin
 * (`admin_meet_approve_ban`), so it says "suspend" until two admins exist. It names no phone
 * integrity check: the server has one, and no app asks for it (HANDOFF.md). English only, like the
 * whole site. No dashes as punctuation in this copy (owner rule, 2026-12-01).
 */

import type { PolicySection } from './privacy-policy';

export const childSafetyStandards: { updated: string; sections: PolicySection[] } = {
  updated: '8 December 2026',
  sections: [
    {
      heading: 'Our standard',
      blocks: [
        {
          kind: 'p',
          text: 'Suskii : Errands & Meet has zero tolerance for child sexual abuse and exploitation (CSAE) and for child sexual abuse material (CSAM). This applies everywhere in the Suskii : Errands & Meet app and on our websites: errands, chat, calls, Suskii Meet profiles, photos, statuses, messages and meet-ups.',
        },
        {
          kind: 'p',
          text: 'Suskii : Errands & Meet is for adults only. Nobody under 18 may use it, and Suskii Meet, the part of the app for meeting new people, is for adults only too.',
        },
      ],
    },
    {
      heading: 'What is not allowed',
      blocks: [
        {
          kind: 'list',
          items: [
            'Any image, video, text or audio that shows, describes or sexualises a child, including drawings, edited images and images made by AI.',
            'Grooming: contacting a child, or someone you believe is a child, to build trust for a sexual purpose.',
            'Asking a child for sexual images, threatening to share images of a child, or demanding anything in return for not sharing them.',
            'Arranging to meet a child for a sexual purpose, or helping anyone else to do so.',
            'Trafficking or selling a child, or offering a child for sex.',
            'Sharing links to, or asking where to find, child sexual abuse material.',
            'Using Suskii if you are under 18, or helping someone under 18 to use it.',
          ],
        },
        {
          kind: 'p',
          text: 'Do not post photos of children on a Suskii Meet profile or status, even your own children. Meet photos are of you.',
        },
      ],
    },
    {
      heading: 'How we check age',
      blocks: [
        {
          kind: 'list',
          items: [
            'Our Google Play listing is for adults only, and Google can stop people it knows are under 18 from finding and installing the app.',
            'Suskii Meet asks for your date of birth the first time you open it, or the first time you host or join a meet-up, whichever comes first. Our server works out your age where you live. Anyone under 18 is turned away, we do not keep the date they gave, and that account cannot try again for 30 days.',
            'Once Meet has accepted your date of birth, it cannot be changed in the app. A correction needs proof of identity sent to support.',
            'A report that someone may be under 18 takes their Meet profile out of discovery straight away, before anyone has looked at the report.',
          ],
        },
      ],
    },
    {
      heading: 'How to report',
      blocks: [
        {
          kind: 'p',
          text: 'You do not need an account, proof or certainty to report a concern. Tell us what you saw and we will act on it.',
        },
        {
          kind: 'list',
          items: [
            'In the app: open Suskii Meet, then the Safety centre, and tap Report a child-safety concern. You do not need to name a profile.',
            'In the app, from a person or a meet-up: every Meet profile, chat, message, status and meet-up has a Report option. Choose Under 18 or Child safety.',
            'On an errand, in the app or on the website: use "Report or block" and tell us what you saw.',
            'By email: write to childsafety@suskiierrand.com. Do not attach or forward any image of a child. Describe where you saw it, and we will find it.',
            'If a child is in danger now, call the police or emergency services first. In Nigeria and Rwanda the emergency number is 112, and in Rwanda the child helpline is 116.',
            'You can also report child sexual abuse material directly to the National Center for Missing and Exploited Children (NCMEC) in the United States, through its CyberTipline at report.cybertip.org.',
          ],
        },
      ],
    },
    {
      heading: 'What we do',
      blocks: [
        {
          kind: 'list',
          items: [
            'Hide first. A child-safety or under-18 report takes the reported profile out of Meet discovery at once, automatically.',
            'Remove. We remove child sexual abuse material and any content that breaks this standard as soon as we know about it.',
            'Preserve. We keep the evidence in restricted storage that only our safety team can open, and we never copy or forward it except to the authorities.',
            'Suspend. We suspend the accounts involved from Suskii Meet and block the phones they used, so a new account on the same phone cannot come back.',
            'Report. We report confirmed child sexual abuse material to NCMEC and to the relevant authorities in Nigeria or Rwanda, and we cooperate with law enforcement investigations.',
          ],
        },
        {
          kind: 'p',
          text: 'Photos on Suskii Meet are checked before anyone else sees them. Automatic checks confirm that each upload is a real image, remove hidden data such as the place a photo was taken, and flag exact copies of photos already on another profile. Google Cloud Vision then looks for nudity and violence. If a check finds a possible problem, or cannot run, a member of our staff looks at the photo first. No automatic check can tell how old someone is, or catch everything, which is why every report matters and why we act on child-safety reports first.',
        },
      ],
    },
    {
      heading: 'Our child-safety contact',
      blocks: [
        {
          kind: 'p',
          text: 'Our designated child-safety point of contact can be reached at childsafety@suskiierrand.com. This address is for reports from the public, from law enforcement and from Google Play about child sexual abuse and exploitation on Suskii : Errands & Meet. We aim to reply within 24 hours.',
        },
        {
          kind: 'p',
          text: 'For anything else, write to support@suskiierrand.com, or to privacy@suskiierrand.com about your personal data.',
        },
      ],
    },
    {
      heading: 'Related pages',
      blocks: [
        {
          kind: 'list',
          items: [
            'Suskii Meet guidelines: suskiierrand.com/en/legal/meet-guidelines',
            'Privacy policy: suskiierrand.com/en/legal/privacy',
            'Terms of service: suskiierrand.com/en/legal/terms',
          ],
        },
      ],
    },
  ],
};
