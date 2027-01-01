'use client';

// The ID in one form: which one it is, its number, and a photo of it. It asks only for what is still
// wanted (`IdState.sending`). Mirrors apps/mobile/lib/features/provider/provider_id_form.dart. What is
// asked, what is missing and where a refusal belongs are in lib/idForm.ts.

import Link from 'next/link';
import { useEffect, useId, useRef, useState, type FormEvent, type ReactNode } from 'react';
import { PRIVACY_POLICY_URL } from '@/lib/appLinks';
import { digitsOnly, type BirthDateParts } from '@/lib/birthDate';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import {
  ANOTHER_ID,
  emptyAnswers,
  IDENTITY_FIELDS,
  identityInput,
  idQuestions,
  missingAnswers,
  refusedForm,
  type IdAnswers,
  type IdentityField,
  type IdProblems,
  type IdWanted,
} from '@/lib/idForm';
import type { IdState } from '@/lib/idState';
import { idKindWords, offeredIdTypes } from '@/lib/idTypes';
import { idFormIntro } from '@/lib/idWords';
import { bucketAccepts, prepareDocumentForUpload } from '@/lib/imageUpload';
import { countryByCode, countryMatches, ISSUING_COUNTRIES } from '@/lib/issuingCountries';
import { mediaUploadRepository } from '@/lib/repositories';
import { IdPicture, type IdOnItsWay, type IdOutcome, type IdToSend } from '@/lib/sentIdentity';
import type { AppBootstrap } from '@/mocks/types';
import { Modal } from '@/components/Modal';
import { btnPrimary, btnSecondary, fill, inputClass, labelClass, mutedText } from '../_shared';

const errorClass = 'text-body-small text-error dark:text-error-dark';
const linkClass = 'text-label-large text-brand-primary hover:underline dark:text-brand-secondary';
const bodyClass = 'text-body-large text-ink-primary dark:text-ink-dark-primary';

/** What a text field of this form always has: nothing in it is learned, corrected or filled in. */
const personal = { autoComplete: 'off', autoCorrect: 'off', spellCheck: false } as const;

export function IdForm({
  id,
  locale,
  dict,
  start,
  trip,
  send,
  onLost,
}: {
  /** As it stood when the form was opened. The page goes on reading, and the form stays as it is. */
  id: IdState;
  locale: Locale;
  dict: Dictionary;
  start: AppBootstrap | undefined;
  trip: IdOnItsWay['trip'];
  /** Sends it, and closes the form once it has arrived or staff have decided meanwhile. */
  send: (what: { picture?: IdPicture; form: (path?: string) => IdToSend }) => Promise<IdOutcome>;
  /** It failed after the form was left. */
  onLost: () => void;
}) {
  const t = dict.provider.kyc.id;
  const pack = start?.countryPack;
  const uid = useId();
  const at = (field: IdentityField) => `${uid}-${field}`;

  /** What is asked for. Not only `id`: the person may take another ID instead. */
  const [now, setNow] = useState(id);
  const [answers, setAnswers] = useState(() => emptyAnswers(id));
  const [wanted, setWanted] = useState<IdWanted>({ photo: false, details: false });
  const [picture, setPicture] = useState<IdPicture>();
  const [reading, setReading] = useState(false);
  const [problems, setProblems] = useState<IdProblems>({});
  const [failure, setFailure] = useState<string>();
  /** Counts the times something was found wrong, so that each one brings its first answer into view. */
  const [turnedAway, setTurnedAway] = useState(0);
  const [busy, setBusy] = useState(false);
  const [choosingCountry, setChoosingCountry] = useState(false);

  const top = useRef<HTMLFormElement>(null);
  const fileInput = useRef<HTMLInputElement>(null);
  /** The latest file that was chosen, while it is being read. */
  const latestFile = useRef<File>(undefined);
  /** False once the form was left. What is on its way is finished all the same. */
  const here = useRef(false);
  useEffect(() => {
    here.current = true;
    top.current?.focus();
    return () => {
      here.current = false;
    };
  }, []);

  useEffect(() => {
    if (turnedAway === 0) return;
    const first = IDENTITY_FIELDS.find((field) => problems[field] !== undefined);
    document.getElementById(first === undefined ? `${uid}-send` : `${uid}-${first}`)?.focus();
    // Only when something was turned away, and not with every letter that is typed after it.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [turnedAway]);

  const asked = idQuestions(now, answers, wanted, start);
  const words = asked.kind === undefined ? undefined : idKindWords(dict, asked.kind, pack);
  // Until a kind is chosen there is nothing to say about the rest.
  const open = asked.kind !== undefined || !asked.number;

  /** Something is typed or chosen: what was said about it goes. */
  function change(field: IdentityField, answer: Partial<IdAnswers>) {
    setAnswers((before) => ({ ...before, ...answer }));
    setProblems(({ [field]: _, ...others }) => others);
    setFailure(undefined);
  }

  function begin(from: IdState, kind: string | undefined) {
    setNow(from);
    // Another kind is another ID: its number, its country and its picture are new.
    setAnswers((before) => ({ ...before, kind, country: undefined, number: '' }));
    latestFile.current = undefined;
    setReading(false);
    setPicture(undefined);
    setProblems({});
    setFailure(undefined);
  }

  async function take(file: File) {
    latestFile.current = file;
    setReading(true);
    // Redrawn first, so that the place it was taken at and the rest of a camera's notes stay here, and
    // so that what is shown is what is sent. A PDF goes as it is.
    const prepared = await prepareDocumentForUpload(file);
    // Another file was chosen meanwhile, or another kind of ID.
    if (latestFile.current !== file) return;
    setReading(false);
    if (!bucketAccepts('kyc-docs', prepared)) {
      setProblems((before) => ({ ...before, photo_path: dict.provider.kyc.fileType }));
      return;
    }
    setPicture(new IdPicture(prepared, (f) => mediaUploadRepository.upload({ bucket: 'kyc-docs', file: f })));
    setProblems(({ photo_path: _, ...others }) => others);
    setFailure(undefined);
  }

  async function submit(event: FormEvent) {
    event.preventDefault();
    if (busy || reading || !open) return;
    const missing = missingAnswers(dict, asked, answers, picture !== undefined, start);
    setFailure(undefined);
    setProblems(missing);
    if (Object.keys(missing).length > 0) {
      setTurnedAway((n) => n + 1);
      return;
    }
    setBusy(true);
    const sentPicture = asked.photo ? picture : undefined;
    const outcome = await send({
      picture: sentPicture,
      form: (path) =>
        asked.number
          ? identityInput(asked, answers, path)
          : { kind: 'id_document_capture', uploadRef: path ?? '' },
    });
    if (outcome.how !== 'failed') return;
    if (!here.current) {
      onLost();
      return;
    }
    const refusal = refusedForm(dict, outcome.error, {
      asked,
      answers,
      wanted,
      hasPicture: sentPicture !== undefined,
      uploaded: outcome.uploaded,
    });
    setWanted(refusal.wanted);
    setProblems(refusal.problems);
    setFailure(refusal.failure);
    if (refusal.dropPicture) setPicture(undefined);
    else if (refusal.uploadAgain) setPicture((before) => before?.again());
    setBusy(false);
    setTurnedAway((n) => n + 1);
  }

  function closeCountries() {
    setChoosingCountry(false);
    document.getElementById(at('issuing_country'))?.focus();
  }

  const { keeps, why } = idFormIntro(dict, now);
  return (
    <>
      <form
        ref={top}
        tabIndex={-1}
        aria-label={t.idTitle}
        data-testid="id-form"
        noValidate
        onSubmit={(event) => void submit(event)}
        className="outline-none"
      >
        <fieldset disabled={busy} className="flex min-w-0 flex-col gap-lg">
          {keeps !== undefined || why !== undefined ? (
            <div className="flex flex-col gap-xs">
              {keeps !== undefined ? <p className={bodyClass}>{keeps}</p> : null}
              {why !== undefined ? (
                <p className="whitespace-pre-line text-body-medium text-error dark:text-error-dark">{why}</p>
              ) : null}
            </div>
          ) : null}
          {now.newNumberNeedsStaff ? (
            <div className="flex flex-col items-start gap-xs">
              <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary">{t.idNewNumberHelp}</p>
              <Link href={`/${locale}/support`} data-testid="id-support" className={linkClass}>
                {dict.support.title}
              </Link>
            </div>
          ) : null}

          {now.kindRule === 'fixed' ? (
            // On file already, also a kind the country no longer offers. The server does not always say
            // which.
            words !== undefined ? (
              <div className="flex flex-col gap-xs">
                <span className={labelClass}>{t.idKindLabel}</span>
                <span data-testid="id-kind-on-file" className={bodyClass}>
                  {words.label}
                </span>
              </div>
            ) : null
          ) : (
            <div className="flex flex-col gap-xs">
              <Answer
                id={at('id_type')}
                label={t.idKindLabel}
                hint={now.sending === 'numberOnly' ? t.idKindOnPhoto : undefined}
                problem={problems.id_type}
              >
                {(described) => (
                  <select
                    {...described}
                    data-testid="id-kind"
                    value={asked.kind ?? ''}
                    onChange={(e) => begin(now, e.target.value)}
                    className={`${inputClass} text-ellipsis`}
                  >
                    <option value="" disabled>
                      {t.idKindHint}
                    </option>
                    {offeredIdTypes(pack).map((kind) => (
                      <option key={kind} value={kind}>
                        {idKindWords(dict, kind, pack).label}
                      </option>
                    ))}
                  </select>
                )}
              </Answer>
              {asked.country !== undefined ? (
                <div className="flex flex-wrap items-center gap-x-sm">
                  <span id={`${uid}-country-line`} data-testid="id-issued-by" className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
                    {fill(t.idIssuedBy, { country: countryByCode(asked.country)?.name ?? asked.country })}
                  </span>
                  <button
                    type="button"
                    id={at('issuing_country')}
                    data-testid="id-country-change"
                    aria-describedby={`${uid}-country-line`}
                    onClick={() => setChoosingCountry(true)}
                    className={`${linkClass} py-sm`}
                  >
                    {t.idIssuedByChange}
                  </button>
                  <Problem id={`${at('issuing_country')}-problem`} text={problems.issuing_country} />
                </div>
              ) : null}
            </div>
          )}

          {open && asked.number && words !== undefined ? (
            <Answer id={at('id_number')} label={words.numberLabel} hint={words.numberHint} problem={problems.id_number}>
              {(described) => (
                <input
                  {...described}
                  {...personal}
                  type="text"
                  data-testid="id-number"
                  inputMode={words.keyboard === 'digits' ? 'numeric' : 'text'}
                  autoCapitalize="characters"
                  value={answers.number}
                  onChange={(e) => change('id_number', { number: e.target.value })}
                  className={inputClass}
                />
              )}
            </Answer>
          ) : null}

          {open && asked.details ? (
            <>
              <Answer id={at('first_name')} label={t.idFirstName} hint={t.idAsPrinted} problem={problems.first_name}>
                {(described) => (
                  <input
                    {...described}
                    {...personal}
                    type="text"
                    data-testid="id-first-name"
                    autoCapitalize="words"
                    value={answers.firstName}
                    onChange={(e) => change('first_name', { firstName: e.target.value })}
                    className={inputClass}
                  />
                )}
              </Answer>
              <Answer id={at('last_name')} label={t.idSurname} hint={t.idAsPrinted} problem={problems.last_name}>
                {(described) => (
                  <input
                    {...described}
                    {...personal}
                    type="text"
                    data-testid="id-last-name"
                    autoCapitalize="words"
                    value={answers.lastName}
                    onChange={(e) => change('last_name', { lastName: e.target.value })}
                    className={inputClass}
                  />
                )}
              </Answer>
              <BirthDate
                id={at('date_of_birth')}
                dict={dict}
                value={answers.birthDate}
                problem={problems.date_of_birth}
                onChange={(birthDate) => change('date_of_birth', { birthDate })}
              />
            </>
          ) : null}

          {open && asked.photo ? (
            <div className="flex flex-col items-start gap-sm">
              <div className="flex flex-col gap-xs">
                <span className={labelClass}>{t.idPhotoTitle}</span>
                <span id={`${at('photo_path')}-hint`} data-testid="id-photo-hint" className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
                  {words?.photoHint ?? t.idPhotoOther}
                </span>
              </div>
              {picture !== undefined ? <Picture file={picture.file} dict={dict} /> : null}
              <Problem id={`${at('photo_path')}-problem`} text={problems.photo_path} />
              <button
                type="button"
                id={at('photo_path')}
                data-testid="id-photo"
                aria-describedby={`${at('photo_path')}-hint ${at('photo_path')}-problem`}
                disabled={reading}
                onClick={() => fileInput.current?.click()}
                className={btnSecondary}
              >
                {picture === undefined ? t.idPhotoAdd : t.idPhotoAgain}
              </button>
              <input
                ref={fileInput}
                type="file"
                accept="image/*,application/pdf"
                data-testid="id-photo-file"
                aria-hidden
                tabIndex={-1}
                className="sr-only"
                onChange={(e) => {
                  const file = e.target.files?.[0];
                  // So that the same file can be chosen again.
                  e.target.value = '';
                  if (file) void take(file);
                }}
              />
            </div>
          ) : null}

          {open ? (
            <div className="flex flex-col items-start gap-sm">
              {failure !== undefined ? (
                <p role="alert" data-testid="id-failure" className={errorClass}>
                  {failure}
                </p>
              ) : null}
              <p role="status" data-testid="id-trip" className="text-body-medium text-ink-primary empty:hidden dark:text-ink-dark-primary">
                {trip === null ? '' : trip === 'uploading' ? t.idUploading : t.idSending}
              </p>
              <button type="submit" id={`${uid}-send`} data-testid="id-send" disabled={busy || reading} className={btnPrimary}>
                {t.idSend}
              </button>
            </div>
          ) : null}
          {now.anotherIdAllowed ? (
            <button
              type="button"
              data-testid="id-another"
              onClick={() => {
                setWanted((before) => ({ ...before, photo: false }));
                begin(ANOTHER_ID, undefined);
                top.current?.focus();
              }}
              className={`${linkClass} self-start py-sm`}
            >
              {t.idUseAnother}
            </button>
          ) : null}
        </fieldset>

        <div className="mt-lg flex items-start gap-sm">
          <svg aria-hidden viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" strokeWidth="1.8" className="mt-xxs shrink-0 text-ink-secondary dark:text-ink-dark-secondary">
            <rect x="5" y="11" width="14" height="9" rx="2" />
            <path d="M8 11V8a4 4 0 0 1 8 0v3" />
          </svg>
          <p className={mutedText}>
            {t.idWhoSees}{' '}
            <a
              href={PRIVACY_POLICY_URL}
              target="_blank"
              rel="noopener noreferrer"
              data-testid="id-privacy"
              className="text-brand-primary underline dark:text-brand-secondary"
            >
              {dict.auth.legalPrivacy}
            </a>
          </p>
        </div>
      </form>

      {/* Outside the form: Enter in its search would send the form. */}
      <IssuingCountryModal
        open={choosingCountry}
        selected={asked.country}
        dict={dict}
        onClose={closeCountries}
        onChoose={(country) => {
          change('issuing_country', { country });
          closeCountries();
        }}
      />
    </>
  );
}

type Described = { id: string; 'aria-invalid'?: true; 'aria-describedby'?: string };

/** One answer: its name, the field, and below it a hint that stays while somebody types and what is
 * wrong with it. */
function Answer({
  id,
  label,
  hint,
  problem,
  children,
}: {
  id: string;
  label: string;
  hint?: string;
  problem?: string;
  children: (described: Described) => ReactNode;
}) {
  const described = [hint && `${id}-hint`, problem && `${id}-problem`].filter(Boolean).join(' ');
  return (
    <div className="flex flex-col gap-xs">
      <label htmlFor={id} className={labelClass}>
        {label}
      </label>
      {children({
        id,
        'aria-invalid': problem === undefined ? undefined : true,
        'aria-describedby': described === '' ? undefined : described,
      })}
      {hint !== undefined ? (
        <span id={`${id}-hint`} className={mutedText}>
          {hint}
        </span>
      ) : null}
      <Problem id={`${id}-problem`} text={problem} />
    </div>
  );
}

function Problem({ id, text }: { id: string; text?: string }) {
  return text === undefined ? null : (
    <span id={id} role="alert" data-testid="id-problem" className={errorClass}>
      {text}
    </span>
  );
}

/** The day and the year are typed, and the month is chosen by its name. No calendar: nobody finds a day
 * of thirty years ago in one. */
function BirthDate({
  id,
  dict,
  value,
  problem,
  onChange,
}: {
  id: string;
  dict: Dictionary;
  value: BirthDateParts;
  problem?: string;
  onChange: (value: BirthDateParts) => void;
}) {
  const { id: t, birthMonths } = dict.provider.kyc;
  const part = (name: string, child: ReactNode, width: string) => (
    <label className={`flex flex-col gap-xs ${width}`}>
      <span className={mutedText}>{name}</span>
      {child}
    </label>
  );
  const digits = (key: 'day' | 'year', most: number) => (
    <input
      // The first part stands for all three when the form brings them into view.
      id={key === 'day' ? id : undefined}
      {...personal}
      type="text"
      data-testid={`id-birth-${key}`}
      inputMode="numeric"
      aria-invalid={problem === undefined ? undefined : true}
      aria-describedby={problem === undefined ? undefined : `${id}-problem`}
      value={value[key]}
      onChange={(e) => onChange({ ...value, [key]: digitsOnly(e.target.value, most) })}
      className={inputClass}
    />
  );
  return (
    <div role="group" aria-labelledby={`${id}-label`} className="flex flex-col gap-xs">
      <span id={`${id}-label`} className={labelClass}>
        {t.idBirthDate}
      </span>
      <span className={mutedText}>{t.idAsPrinted}</span>
      <div className="flex flex-wrap gap-sm">
        {part(t.idBirthDay, digits('day', 2), 'w-16')}
        {part(
          t.idBirthMonth,
          <select
            data-testid="id-birth-month"
            value={value.month}
            onChange={(e) => onChange({ ...value, month: e.target.value })}
            className={inputClass}
          >
            <option value="" disabled />
            {birthMonths.map((name, i) => (
              <option key={name} value={String(i + 1)}>
                {name}
              </option>
            ))}
          </select>,
          'min-w-32 flex-1',
        )}
        {part(t.idBirthYear, digits('year', 4), 'w-20')}
      </div>
      <Problem id={`${id}-problem`} text={problem} />
    </div>
  );
}

/** The picture, small, from this computer's memory: the server's store cannot be read by any page. A PDF,
 * or a picture this browser cannot draw, stands there by its name. */
function Picture({ file, dict }: { file: File; dict: Dictionary }) {
  const [url, setUrl] = useState<string>();
  const [broken, setBroken] = useState(false);
  useEffect(() => {
    if (!file.type.startsWith('image/')) return;
    const made = URL.createObjectURL(file);
    setUrl(made);
    setBroken(false);
    return () => URL.revokeObjectURL(made);
  }, [file]);

  if (url === undefined || broken) {
    return (
      <span
        data-testid="id-picture"
        className="max-w-full truncate rounded-md border border-outline px-md py-sm text-body-medium text-ink-primary dark:border-outline-dark dark:text-ink-dark-primary"
      >
        {file.name}
      </span>
    );
  }
  return (
    <img
      data-testid="id-picture"
      src={url}
      alt={dict.provider.kyc.id.idPhotoTaken}
      onError={() => setBroken(true)}
      className="h-36 w-auto max-w-full rounded-md object-contain"
    />
  );
}

/** Every country there is, with a search field. */
function IssuingCountryModal({
  open,
  selected,
  dict,
  onClose,
  onChoose,
}: {
  open: boolean;
  selected: string | undefined;
  dict: Dictionary;
  onClose: () => void;
  onChoose: (code: string) => void;
}) {
  const t = dict.provider.kyc.id;
  const [typed, setTyped] = useState('');
  useEffect(() => {
    if (open) setTyped('');
  }, [open]);
  const found = open ? ISSUING_COUNTRIES.filter((country) => countryMatches(country, typed)) : [];
  return (
    <Modal open={open} onClose={onClose} title={t.idCountryTitle} closeLabel={dict.common.close}>
      <input
        type="search"
        data-testid="id-country-search"
        aria-label={t.idCountrySearch}
        placeholder={t.idCountrySearch}
        autoComplete="off"
        value={typed}
        onChange={(e) => setTyped(e.target.value)}
        className={inputClass}
      />
      <ul data-testid="id-countries" className="mt-md max-h-80 overflow-y-auto">
        {found.map(({ code, name }) => (
          <li key={code}>
            <button
              type="button"
              aria-pressed={code === selected}
              onClick={() => onChoose(code)}
              className="min-h-12 w-full rounded-sm px-sm py-sm text-left text-body-large text-ink-primary hover:bg-surface-muted aria-pressed:text-brand-primary dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted dark:aria-pressed:text-brand-secondary"
            >
              {name}
            </button>
          </li>
        ))}
      </ul>
      <p role="status" className="text-body-medium text-ink-secondary empty:hidden dark:text-ink-dark-secondary">
        {open && found.length === 0 ? t.idCountryNone : ''}
      </p>
    </Modal>
  );
}
