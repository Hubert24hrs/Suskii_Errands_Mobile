'use client';

// One person's ID: what they typed and the photo side by side, and under each of the two what may be
// decided about it. What is on the ID is there for a minute; how it stands stays.

import { useId, type ReactNode } from 'react';
import { dict } from '@/lib/i18n';
import {
  askedFor,
  birthDateText,
  isApproved,
  isWaiting,
  issuerName,
  numberBlock,
  otherGoesToo,
  photoHasNoFile,
  photoWasSent,
  suspendedNow,
  takesNumberBack,
} from '@/lib/idCase';
import { idTypeLabel, namesItsCountry } from '@/lib/idTypes';
import { ID_REASONS, reasonOfKey } from '@/lib/kycReasons';
import type { IdCase, IdDetails, IdHalf, IdHalfName, KycStepStatus } from '@/mocks/types';
import { CountdownTimer } from '@/components/CountdownTimer';
import { Drawer } from '@/components/Drawer';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import { countryName, formatDateTime } from '../_shared';
import { NoticeLine } from '../meet-safety/Confirm';
import { alertText, dangerButton, plainButton, primaryButton, quiet, strong } from '../meet-safety/parts';
import { DocumentOnScreen } from './DocumentOnScreen';
import { ReasonDialog } from './ReasonDialog';
import { TakeBackEffects, takeBackTitle } from './TakeBackEffects';
import { WarningBox } from './WarningBox';
import type { useIdDesk } from './useIdDesk';

const t = dict.verification.id;
const words = dict.verification;

const CHIPS: Readonly<Record<KycStepStatus, { label: string; tone: 'success' | 'error' | 'warning' | 'neutral' }>> = {
  not_started: { label: words.statuses.not_sent, tone: 'neutral' },
  consent_pending: { label: words.statuses.not_sent, tone: 'neutral' },
  in_progress: { label: words.statuses.not_sent, tone: 'neutral' },
  in_review: { label: words.statuses.in_review, tone: 'warning' },
  verified: { label: words.statuses.approved, tone: 'success' },
  rejected: { label: words.statuses.rejected, tone: 'error' },
  expired: { label: words.statuses.expired, tone: 'error' },
};

export function reasonText(key: string | undefined): string {
  const name = reasonOfKey(key) ?? 'other';
  return (words.rejectionReasons as Record<string, string>)[name];
}

/** What the same press does to the other half, in words. */
function otherToo(idCase: IdCase, half: IdHalfName, reason: string): string | undefined {
  const how = otherGoesToo(idCase, half, reason);
  return how && t.together[half === 'number' ? 'photo' : 'number'][how];
}

/** When it was sent, and what came of it. */
function historyOf(half: IdHalf): string {
  const at = half.reviewedAt === undefined ? undefined : formatDateTime(new Date(half.reviewedAt));
  if (isApproved(half)) return at ? t.approvedOn.replace('{date}', at) : t.approvedNow;
  if (half.status === 'rejected') {
    const text = at ? t.rejectedOn.replace('{date}', at) : t.rejectedNow;
    return text.replace('{reason}', reasonText(half.reasonKey));
  }
  return half.submittedAt ? t.sentOn.replace('{date}', formatDateTime(half.submittedAt)) : '';
}

/** One thing that is on the ID. Nothing given is said, not left out. */
function Given({ name, value, note, children }: {
  name: string;
  value: string | undefined;
  note?: string;
  children?: (value: string) => ReactNode;
}) {
  return (
    <div className="grid grid-cols-[minmax(7rem,2fr)_5fr] items-baseline gap-x-md gap-y-xs py-sm">
      <dt className={`text-label-large ${quiet}`}>{name}</dt>
      <dd className={`min-w-0 break-words text-body-large ${value === undefined ? quiet : strong}`}>
        {value === undefined ? t.notGiven : (children?.(value) ?? value)}
      </dd>
      {note ? <dd className={`col-start-2 text-body-small ${quiet}`}>{note}</dd> : null}
    </div>
  );
}

function Typed({ details }: { details: IdDetails }) {
  const { fields } = t;
  return (
    <dl className="divide-y divide-outline dark:divide-outline-dark">
      <Given
        name={fields.idType}
        value={details.idType === '' ? undefined : idTypeLabel(t.types, details.idType)}
      />
      <Given name={fields.idNumber} value={details.idNumber}>
        {(number) => (
          // A font in which 0 is no O and 1 is no I.
          <span data-testid="id-number" className="break-all font-mono text-title-large slashed-zero">
            {number}
          </span>
        )}
      </Given>
      <Given
        name={fields.issuingCountry}
        value={
          details.issuingCountry === ''
            ? undefined
            : issuerName(details.issuingCountry, dict.dashboard.countries)
        }
        // For every other kind nobody is asked, and the country of the account is the right one.
        note={
          namesItsCountry(details.idType) && !details.issuingCountryGiven
            ? t.countryNotNamed
            : undefined
        }
      />
      <Given name={fields.firstName} value={details.firstName} />
      <Given name={fields.lastName} value={details.lastName} />
      <Given
        name={fields.dateOfBirth}
        value={details.dateOfBirth === undefined ? undefined : birthDateText(details.dateOfBirth)}
      />
    </dl>
  );
}

export function IdCaseDrawer({
  desk: { desk, openAgain, openPhoto, onSeen, ask, approve, answer, close, codePrompt },
  mayReview,
  superAdmin,
}: {
  desk: ReturnType<typeof useIdDesk>;
  mayReview: boolean;
  /** Only they take back the approval of a suspended provider's number. */
  superAdmin: boolean;
}) {
  if (!desk) return <>{codePrompt}</>;
  const { idCase, shown, question } = desk;
  const photo = idCase?.photo ?? null;
  const files = photo?.uploadRefs ?? [];
  const suspendedUntil = idCase ? suspendedNow(idCase) : undefined;
  const suspended = (text: string) =>
    text.replace('{date}', suspendedUntil ? formatDateTime(suspendedUntil) : '');

  /** Why the approval of the number stays, for everybody but a super admin. */
  const numberStays = !superAdmin && suspendedUntil ? suspended(words.suspended.kept) : undefined;
  /** Why what was asked about cannot be done for this reason, or for any. */
  const blockedFor = (reason: string | undefined): string | undefined => {
    if (!idCase || !question || !numberStays) return undefined;
    if (question.half === 'number') {
      if (!isApproved(idCase.number)) return undefined;
      return isApproved(idCase.photo) ? `${numberStays} ${words.suspended.photoNow}` : numberStays;
    }
    return reason !== undefined && takesNumberBack(idCase, 'photo', reason)
      ? `${numberStays} ${words.suspended.otherReason}`
      : undefined;
  };
  /** What a super admin is asked first: the server does not ask them. */
  const warning = (reason: string | undefined) =>
    idCase &&
    question &&
    superAdmin &&
    suspendedUntil &&
    (reason === undefined
      ? question.half === 'number' && isApproved(idCase.number)
      : takesNumberBack(idCase, question.half, reason)) ? (
      <WarningBox testId="id-suspended">{suspended(words.suspended.superAdmin)}</WarningBox>
    ) : null;

  /** Why this half cannot be approved now, in words. */
  const blockOf = (half: IdHalfName, of: IdCase): string | undefined => {
    const why = half === 'number' ? numberBlock(of) : photoHasNoFile(of) ? 'noFile' : undefined;
    if (why) return t.block[why];
    if (files.every((ref) => desk.seen.includes(ref))) return undefined;
    return files.length === 1
      ? t.block.notSeen
      : t.block.notAllSeen.replace('{n}', String(files.length));
  };

  const half = (name: IdHalfName, of: IdCase) => (
    <Half
      name={name}
      half={of[name]}
      warning={name === 'number' && of.numberOnAnotherAccount ? t.otherAccount : undefined}
      block={blockOf(name, of)}
      stays={
        name === 'number' && numberStays
          ? isApproved(of.photo)
            ? `${numberStays} ${words.suspended.photoNow}`
            : numberStays
          : undefined
      }
      busy={desk.deciding || desk.reading}
      mayReview={mayReview}
      refusal={question === undefined && desk.pressed === name ? desk.refusal : undefined}
      onApprove={() => approve(name)}
      onReject={() => ask({ kind: 'reject', half: name })}
      onTakeBack={() => ask({ kind: 'takeBack', half: name })}
    />
  );

  return (
    <>
      <Drawer
        open
        extraWide
        onClose={close}
        title={desk.target.personName}
        closeLabel={dict.common.close}
      >
        <div className="flex flex-col gap-lg">
          <div className="flex flex-wrap items-center justify-between gap-md">
            <p className={`text-body-medium ${quiet}`}>
              {desk.target.country === ''
                ? t.accountNowhere
                : t.accountIn.replace('{country}', countryName(desk.target.country))}
            </p>
            {shown ? (
              <CountdownTimer
                deadline={new Date(shown.until).toISOString()}
                expiredLabel={t.timeUp}
                className={`text-body-small ${quiet}`}
              />
            ) : null}
          </div>
          <p className={`max-w-3xl text-body-medium ${quiet}`}>{t.notice}</p>
          <NoticeLine notice={desk.notice ?? null} />

          {desk.reading && !shown ? <StateBlock variant="loading" /> : null}
          {!desk.reading && !shown && idCase !== null ? (
            <div className="flex flex-col items-start gap-md">
              {desk.problem ? (
                <p role="alert" className={`text-body-large ${alertText}`}>
                  {desk.problem}
                </p>
              ) : desk.timeUp ? (
                <p role="status" className={`text-body-large ${strong}`}>
                  {t.timeUp}
                </p>
              ) : null}
              <button type="button" onClick={openAgain} className={primaryButton}>
                {idCase ? t.openAgain : t.open}
              </button>
            </div>
          ) : null}
          {idCase === null ? <p className={`text-body-large ${strong}`}>{t.nothing}</p> : null}

          {idCase ? (
            <div className="grid items-start gap-lg md:grid-cols-2">
              <section
                data-testid="id-half-number"
                aria-label={t.half.number}
                className={cardClass}
              >
                <h3 className={`text-title-large ${strong}`}>{t.half.number}</h3>
                {shown?.details ? <Typed details={shown.details} /> : null}
                {idCase.numberOnFile || isWaiting(idCase.number) ? null : (
                  <p className={`text-body-large ${strong}`}>
                    {idCase.number === null ? t.numberNotSent : t.numberNotKept}
                  </p>
                )}
                {half('number', idCase)}
              </section>

              <section data-testid="id-half-photo" aria-label={t.half.photo} className={cardClass}>
                <h3 className={`text-title-large ${strong}`}>{t.half.photo}</h3>
                {photoWasSent(idCase) ? null : (
                  <p className={`text-body-large ${strong}`}>{t.noPhoto}</p>
                )}
                {shown?.files.map((file) => (
                  <DocumentOnScreen
                    key={file.uploadRef}
                    file={file.blob}
                    label={t.pictureLabel}
                    onSeen={() => onSeen(file.uploadRef)}
                  />
                ))}
                {shown && desk.photoProblem ? (
                  <p role="alert" className={`text-body-medium ${alertText}`}>
                    {desk.photoProblem}
                  </p>
                ) : null}
                {shown ? (
                  <div className="flex flex-wrap gap-sm empty:hidden">
                    {files.map((ref, i) =>
                      shown.files.some((file) => file.uploadRef === ref) ? null : (
                        <button
                          key={ref}
                          type="button"
                          disabled={desk.reading}
                          onClick={() => openPhoto(ref)}
                          className={plainButton}
                        >
                          {files.length === 1
                            ? t.photoAgain
                            : t.morePhotos.replace('{n}', String(i + 1))}
                        </button>
                      ),
                    )}
                  </div>
                ) : null}
                {half('photo', idCase)}
              </section>
            </div>
          ) : null}
        </div>
      </Drawer>

      {idCase ? (
        <ReasonDialog
          open={question?.kind === 'reject'}
          title={question ? t.reject[question.half] : ''}
          reasons={ID_REASONS}
          confirmLabel={words.rejectCta}
          busy={desk.deciding}
          error={desk.refusal}
          onConfirm={answer}
          onClose={() => ask(undefined)}
          block={blockedFor}
          effects={(reason) =>
            reason && question ? (
              <div className={`flex flex-col gap-sm text-body-medium ${strong}`}>
                <p className={`text-label-large ${quiet}`}>{t.reject.next}</p>
                <p>{t.asked[askedFor(idCase, question.half, reason)]}</p>
                <p className="empty:hidden">{otherToo(idCase, question.half, reason)}</p>
                {warning(reason)}
              </div>
            ) : null
          }
        />
      ) : null}
      {idCase ? (
        <ReasonDialog
          open={question?.kind === 'takeBack'}
          title={words.takeBack.cta}
          intro={question ? takeBackTitle(t.half[question.half], desk.target.personName) : ''}
          reasons={ID_REASONS}
          confirmLabel={words.takeBack.confirm}
          busy={desk.deciding}
          error={desk.refusal}
          onConfirm={answer}
          onClose={() => ask(undefined)}
          block={blockedFor}
          effects={(reason) =>
            question ? (
              <>
                <TakeBackEffects
                  standing={
                    isApproved(idCase.number) && isApproved(idCase.photo)
                      ? words.takeBack.verifiedId
                      : words.takeBack.unverifiedId
                  }
                  more={[
                    reason && otherToo(idCase, question.half, reason),
                    question.half === 'number' ||
                    (reason !== undefined && takesNumberBack(idCase, 'photo', reason))
                      ? words.takeBack.numberGone
                      : undefined,
                    reason &&
                      `${t.reject.next}: ${t.asked[askedFor(idCase, question.half, reason)]}`,
                  ]}
                />
                {warning(reason)}
              </>
            ) : null
          }
        />
      ) : null}
      {codePrompt}
    </>
  );
}

const cardClass =
  'flex min-w-0 flex-col gap-md rounded-lg border border-outline bg-surface-raised p-lg dark:border-outline-dark dark:bg-surface-dark-raised';

/** How one half stands, and the buttons for it. */
function Half({
  name,
  half,
  warning,
  block,
  stays,
  busy,
  mayReview,
  refusal,
  onApprove,
  onReject,
  onTakeBack,
}: {
  name: IdHalfName;
  half: IdHalf | null;
  warning: string | undefined;
  block: string | undefined;
  /** Why its approval cannot be taken back now. */
  stays: string | undefined;
  busy: boolean;
  mayReview: boolean;
  refusal: string | undefined;
  onApprove: () => void;
  onReject: () => void;
  onTakeBack: () => void;
}) {
  const blockId = useId();
  const chip = CHIPS[half?.status ?? 'not_started'];
  return (
    <div className="flex flex-col gap-md border-t border-outline pt-md dark:border-outline-dark">
      <div className="flex flex-wrap items-center gap-sm">
        <StatusChip label={chip.label} tone={chip.tone} />
        {half ? <span className={`text-body-small ${quiet}`}>{historyOf(half)}</span> : null}
      </div>
      {warning ? <WarningBox testId="id-other-account">{warning}</WarningBox> : null}
      {isWaiting(half) && mayReview ? (
        <>
          {block ? (
            <p id={blockId} className={`text-body-medium ${strong}`}>
              {block}
            </p>
          ) : null}
          <div className="flex flex-wrap gap-md">
            <button
              type="button"
              disabled={busy || block !== undefined}
              aria-describedby={block ? blockId : undefined}
              aria-label={`${words.approveCta}: ${t.half[name]}`}
              onClick={onApprove}
              className={primaryButton}
            >
              {words.approveCta}
            </button>
            <button
              type="button"
              disabled={busy}
              aria-label={`${words.rejectCta}: ${t.half[name]}`}
              onClick={onReject}
              className={dangerButton}
            >
              {words.rejectCta}
            </button>
          </div>
        </>
      ) : null}
      {isApproved(half) && mayReview && stays ? (
        <p data-testid="id-number-stays" className={`text-body-medium ${strong}`}>
          {stays}
        </p>
      ) : null}
      {isApproved(half) && mayReview && !stays ? (
        <div>
          <button
            type="button"
            disabled={busy}
            aria-label={`${words.takeBack.cta}: ${t.half[name]}`}
            onClick={onTakeBack}
            className={plainButton}
          >
            {words.takeBack.cta}
          </button>
        </div>
      ) : null}
      {refusal ? (
        <p role="alert" className={`text-body-medium ${alertText}`}>
          {refusal}
        </p>
      ) : null}
    </div>
  );
}
