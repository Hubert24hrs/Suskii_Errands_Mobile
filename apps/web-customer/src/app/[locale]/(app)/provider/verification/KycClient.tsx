'use client';

// What a provider sends before they may take errands, and how it stands. An ID is one thing here although
// the server knows it as two steps, and it has a form of its own (IdForm.tsx). Every other step of the
// country's list keeps a place and a form of its own. Mirrors
// apps/mobile/lib/features/provider/provider_kyc_page.dart.

import Link from 'next/link';
import { useEffect, useRef, useState, useSyncExternalStore, type ReactNode } from 'react';
import { useQuery, useQueryClient, type QueryClient } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import {
  authRepository,
  bootstrapRepository,
  mediaUploadRepository,
  providerKycRepository,
} from '@/lib/repositories';
import { newIdempotencyKey } from '@/lib/idempotency';
import { elevenDigits, kycFile } from '@/lib/idForm';
import { ID_STEPS, idState, lastSentAt, nextToSend, type IdState } from '@/lib/idState';
import { cleanIdNumber, idKindWords, idNumberFits, offeredIdTypes } from '@/lib/idTypes';
import { idActionLabel, idStageBody, idStageLabel, idStageTone } from '@/lib/idWords';
import { SentIdentity, type IdOnItsWay, type IdOutcome } from '@/lib/sentIdentity';
import { within } from '@/lib/within';
import type {
  KycStep,
  KycStepInput,
  KycStepKind,
  KycStepStatus,
  PayoutAccountResult,
  ProviderKycProfile,
} from '@/mocks/types';
import { useModeSwitch } from '@/components/ModeSwitch';
import { PhoneNumberField, usePhoneNumber } from '@/components/PhoneNumberField';
import { useSession } from '@/components/Session';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import { IdForm } from './IdForm';
import {
  Notice,
  ProviderPage,
  btnPrimary,
  btnSecondary,
  card,
  errorText,
  fill,
  inputClass,
  labelClass,
  mutedText,
  pageTitle,
  sectionTitle,
} from '../_shared';

type Feedback = { text: string; tone: 'success' | 'error' } | undefined;

/** Their forms show a list of the person's country, its kinds of ID or its states, which comes with the
 * start-up data. */
const LISTS_OF_THE_COUNTRY: readonly KycStepKind[] = ['government_id', 'address'];

/** A file that does not go up, with what is wrong with it. */
class FileNotAccepted extends Error {}

/** A number that cannot be a NIN or a BVN. */
class NumberNotAccepted extends Error {}

const KYC = ['provider', 'kyc'] as const;

/** What else on the site goes by how the person stands. */
const STANDING = [['bootstrap'], ['provider', 'home'], ['user', 'me']] as const;

/** The ID on its way, one for each person for as long as they are on the site: it must not end with the
 * page it was sent from. Somebody else gets a new client, and with it a new one of these (Providers). */
const sentIdentities = new WeakMap<QueryClient, SentIdentity>();

function useSentIdentity(): SentIdentity {
  const client = useQueryClient();
  let sent = sentIdentities.get(client);
  if (sent === undefined) {
    sent = new SentIdentity(providerKycRepository);
    sentIdentities.set(client, sent);
  }
  return sent;
}

function tone(status: KycStepStatus) {
  switch (status) {
    case 'verified':
      return 'success' as const;
    case 'rejected':
    case 'expired':
      return 'error' as const;
    case 'in_review':
    case 'in_progress':
    case 'consent_pending':
      return 'info' as const;
    default:
      return 'neutral' as const;
  }
}

/** Why staff turned a step down, in the app's words. A reason this version does not know still gets some. */
function refusalText(t: Dictionary['provider']['kyc'], step: KycStep): string {
  const reasons: Record<string, string> = t.refused;
  return reasons[step.rejectionReasonKey ?? ''] ?? t.refused.kycRejectOther;
}

export function KycClient({ locale, dict }: { locale: Locale; dict: Dictionary }) {
  const t = dict.provider.kyc;
  const queryClient = useQueryClient();
  const session = useSession();
  const { switching, switchTo } = useModeSwitch(locale);
  const sent = useSentIdentity();
  const { trip, lost } = useSyncExternalStore(sent.onChange, sent.onItsWay, sent.onItsWay);
  const bootstrap = useQuery({ queryKey: ['bootstrap'], queryFn: () => bootstrapRepository.getBootstrap() });
  const profile = useQuery({
    queryKey: KYC,
    // Somebody may look at the ID while the page is open. A reading that fails or never ends is skipped:
    // what stands on the page stays, and the next one comes all the same.
    queryFn: () => within(30_000, providerKycRepository.getKycProfile()),
    refetchInterval: 15_000,
  });
  /** The form that is open, and what it was opened on: an ID is taken as it stood then. */
  const [open, setOpen] = useState<{ kind: KycStepKind; on: ProviderKycProfile }>();
  const [notice, setNotice] = useState<Feedback>();
  /** Staff decided while somebody filled in the form. */
  const [checked, setChecked] = useState(false);
  // From onboarding at sign up: the documents can wait (owner brief 2026-12-01).
  const [firstRun, setFirstRun] = useState(false);
  useEffect(() => setFirstRun(new URLSearchParams(window.location.search).get('firstRun') === '1'), []);

  const pack = bootstrap.data?.countryPack;
  const data = profile.data;
  const id = data && idState(data, pack);
  const next = data && nextToSend(data, pack);
  // Decided for this person as a whole, and nothing has run out since.
  const verified = data !== undefined && next === undefined && data.overallStatus === 'verified';
  // It says to send the ID, so it goes once that is done.
  const nothingSent = trip === null && (id === undefined ? next !== undefined : id.stage === 'notStarted');

  /** Puts an answer of the server on the page. A reading on its way may be older, and would undo it. */
  async function show(answer: ProviderKycProfile) {
    await queryClient.cancelQueries({ queryKey: KYC });
    queryClient.setQueryData(KYC, answer);
  }

  async function handOver(answer: ProviderKycProfile) {
    const told = await sent.handOver(answer, pack);
    if (told === undefined) return;
    await show(told);
    for (const queryKey of STANDING) void queryClient.invalidateQueries({ queryKey });
  }

  // When the page opens, and after each sending: a hand-over that got lost is made up for, and so is one
  // an older version of this page left to a button. Once for each sending and not with every reading.
  const sentAt = data && lastSentAt(data)?.getTime();
  const mayHandOver = data !== undefined && !bootstrap.isPending && trip === null;
  useEffect(() => {
    if (mayHandOver && sentAt !== undefined) void handOver(data);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [mayHandOver, sentAt]);

  // Staff approve, and take an approval back, while the page is open. The other pages are read again.
  const overall = data?.overallStatus;
  const stood = useRef(overall);
  useEffect(() => {
    if (overall === undefined || overall === stood.current) return;
    const first = stood.current === undefined;
    stood.current = overall;
    if (!first) for (const queryKey of STANDING) void queryClient.invalidateQueries({ queryKey });
  }, [overall, queryClient]);

  function openStep(kind: KycStepKind) {
    setNotice(undefined);
    setChecked(false);
    sent.forgetLost();
    setOpen(data && { kind, on: data });
  }

  /** On to the next one still missing: people typed the ID number, saw it listed and left, and nobody can
   * check a number without the photo. Only where `kind` is still open. */
  function goOnFrom(kind: KycStepKind, answer: ProviderKycProfile) {
    const following = nextToSend(answer, pack);
    setOpen((now) =>
      now?.kind !== kind
        ? now
        : // Refused at once, which its place on the page says.
          following === undefined || following === kind
          ? undefined
          : { kind: following, on: answer },
    );
  }

  async function sendId(what: Pick<Parameters<SentIdentity['send']>[0], 'openedOn' | 'picture' | 'form'>): Promise<IdOutcome> {
    const outcome = await sent.send({
      ...what,
      person: session.status === 'signed_in' ? session.userId : session.status === 'signed_out' ? null : undefined,
      watchSession: (onChange) => authRepository.watchSession(onChange),
    });
    if (outcome.how === 'sent') {
      await show(outcome.profile);
      goOnFrom('government_id', outcome.profile);
      void handOver(outcome.profile);
    } else if (outcome.how === 'checked') {
      setOpen((now) => (now?.kind === 'government_id' ? undefined : now));
      setChecked(true);
      void queryClient.invalidateQueries({ queryKey: KYC });
    } else if (outcome.how === 'failed' && outcome.earlier) {
      // An earlier form is on file that nobody was told about.
      void queryClient.invalidateQueries({ queryKey: KYC });
    }
    return outcome;
  }

  // What stands in place of such a form while the start-up data is not there.
  const noStart =
    bootstrap.data !== undefined ? null : bootstrap.isError ? (
      <StateBlock variant="error" errorMessage={errorText(dict, bootstrap.error)} retryLabel={dict.common.retry} onRetry={() => void bootstrap.refetch()} />
    ) : (
      <StateBlock variant="loading" />
    );

  // The heading says the same as the ID while it is the ID that everything waits for.
  const stage = !verified && (next === undefined || next === 'government_id') ? id?.stage : undefined;

  return (
    <ProviderPage locale={locale} dict={dict}>
      <div className="flex flex-wrap items-center justify-between gap-md">
        <h1 className={pageTitle}>{t.title}</h1>
        {data === undefined ? null : stage !== undefined ? (
          <StatusChip label={idStageLabel(dict, stage)} tone={idStageTone(stage)} />
        ) : (
          <StatusChip label={t.overall[data.overallStatus]} tone={tone(data.overallStatus)} />
        )}
      </div>
      {firstRun && nothingSent ? (
        <p data-testid="kyc-first-run" className="text-body-large text-ink-primary dark:text-ink-dark-primary">
          {t.firstRunIntro}
        </p>
      ) : null}
      {verified ? null : <p className={mutedText}>{t.intro}</p>}
      <Link href={`/${locale}/provider/onboarding`} className="text-label-large text-brand-primary hover:underline dark:text-brand-secondary">
        {t.editServices}
      </Link>
      <Notice text={notice?.text} tone={notice?.tone} />
      {data === undefined ? (
        profile.isError ? (
          <StateBlock variant="error" errorMessage={errorText(dict, profile.error)} retryLabel={dict.common.retry} onRetry={() => void profile.refetch()} />
        ) : (
          <StateBlock variant="loading" />
        )
      ) : (
        <>
          <ul className="flex flex-col gap-md" data-testid="kyc-steps">
            {data.steps.map((step, place) => {
              if (id !== undefined && ID_STEPS.includes(step.kind)) {
                // Where the first half of the ID stands, all of it does.
                if (place !== data.steps.findIndex((s) => ID_STEPS.includes(s.kind))) return null;
                const openedOn = open?.kind === 'government_id' ? open.on : undefined;
                const asked = openedOn && idState(openedOn, pack);
                return (
                  <IdCard key="id" id={id} dict={dict} trip={trip} lost={lost} checked={checked} onClose={() => setOpen(undefined)}>
                    {openedOn === undefined || asked === undefined
                      ? null
                      : (noStart ?? (
                          <IdForm
                            id={asked}
                            locale={locale}
                            dict={dict}
                            start={bootstrap.data}
                            trip={trip}
                            send={(what) => sendId({ ...what, openedOn })}
                            onLost={() => sent.sayLost()}
                          />
                        ))}
                  </IdCard>
                );
              }
              return (
                <li key={step.kind} className={`${card} flex flex-col gap-md`} data-testid={`kyc-step-${step.kind}`}>
                  <div className="flex flex-wrap items-center justify-between gap-sm">
                    <span className={sectionTitle}>{t.steps[step.kind]}</span>
                    <div className="flex items-center gap-sm">
                      <StatusChip label={t.overall[step.status]} tone={tone(step.status)} />
                      {step.status !== 'verified' && step.status !== 'in_review' ? (
                        <button
                          type="button"
                          data-testid={`kyc-open-${step.kind}`}
                          onClick={() => (open?.kind === step.kind ? setOpen(undefined) : openStep(step.kind))}
                          className={btnSecondary}
                        >
                          {step.status === 'not_started' ? t.start : t.update}
                        </button>
                      ) : null}
                    </div>
                  </div>
                  {step.status === 'rejected' ? (
                    <p data-testid={`kyc-refused-${step.kind}`} className="text-body-medium text-error dark:text-error-dark">
                      {refusalText(t, step)}
                    </p>
                  ) : step.status === 'in_review' ? (
                    <p className={mutedText}>{t.waiting}</p>
                  ) : null}
                  {open?.kind === step.kind
                    ? ((LISTS_OF_THE_COUNTRY.includes(step.kind) ? noStart : null) ?? (
                        <StepForm
                          step={step}
                          dict={dict}
                          onDone={(answer) => {
                            setNotice({ text: t.saved, tone: 'success' });
                            void show(answer).then(() => goOnFrom(step.kind, answer));
                            void handOver(answer);
                          }}
                        />
                      ))
                    : null}
                </li>
              );
            })}
          </ul>
          {next !== undefined ? (
            open?.kind === next ? null : (
              <div>
                <button
                  type="button"
                  data-testid="kyc-next"
                  disabled={trip !== null}
                  onClick={() => openStep(next)}
                  className={btnPrimary}
                >
                  {(id !== undefined && next === 'government_id' ? idActionLabel(dict, id.stage) : undefined) ??
                    fill(t.next, { step: t.steps[next] })}
                </button>
              </div>
            )
          ) : verified ? (
            <div>
              <button
                type="button"
                data-testid="kyc-work"
                disabled={switching}
                onClick={() => {
                  setNotice(undefined);
                  void switchTo('provider', (error) => setNotice({ text: errorText(dict, error), tone: 'error' }));
                }}
                className={btnPrimary}
              >
                {t.id.idActionWork}
              </button>
            </div>
          ) : null}
        </>
      )}
      {firstRun && !verified ? (
        <Link href={`/${locale}`} data-testid="kyc-skip" className={btnSecondary}>
          {data !== undefined && (next === undefined || trip !== null) ? t.continue : t.skip}
        </Link>
      ) : null}
    </ProviderPage>
  );
}

/** The ID as one thing: how far it is, and in one sentence what is missing, what happens next, or why it
 * was refused. While its form is open, that stands there instead. */
function IdCard({
  id,
  dict,
  trip,
  lost,
  checked,
  onClose,
  children: form,
}: {
  id: IdState;
  dict: Dictionary;
  trip: IdOnItsWay['trip'];
  lost: boolean;
  checked: boolean;
  onClose: () => void;
  children: ReactNode;
}) {
  const t = dict.provider.kyc.id;
  // Once the form is gone, whoever reads by ear or goes by the keyboard is at what stands there now.
  const body = useRef<HTMLParagraphElement>(null);
  const open = form !== null;
  const wasOpen = useRef(false);
  useEffect(() => {
    if (wasOpen.current && !open) body.current?.focus();
    wasOpen.current = open;
  }, [open]);

  const refused = trip === null && idStageTone(id.stage) === 'error';
  return (
    <li className={`${card} flex flex-col gap-md`} data-testid="kyc-id">
      <div className="flex flex-wrap items-center justify-between gap-sm">
        <h2 className={sectionTitle}>{t.idTitle}</h2>
        {open ? (
          // What is on its way goes on. The page then says how far it is.
          <button type="button" data-testid="kyc-id-close" onClick={onClose} className={btnSecondary}>
            {dict.common.close}
          </button>
        ) : (
          <StatusChip label={idStageLabel(dict, id.stage)} tone={idStageTone(id.stage)} />
        )}
      </div>
      {form ?? (
        <p
          ref={body}
          tabIndex={-1}
          role="status"
          data-testid="kyc-id-body"
          className={`whitespace-pre-line text-body-medium outline-none ${
            refused ? 'text-error dark:text-error-dark' : 'text-ink-primary dark:text-ink-dark-primary'
          }`}
        >
          {trip === 'uploading' ? t.idUploading : trip === 'sending' ? t.idSending : idStageBody(dict, id)}
        </p>
      )}
      {checked ? (
        <p role="status" data-testid="kyc-id-checked" className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
          {t.idCheckedMeanwhile}
        </p>
      ) : null}
      {lost ? <Notice text={t.idNotSent} tone="error" /> : null}
    </li>
  );
}

function Field({
  label,
  value,
  onChange,
  type = 'text',
  testId,
}: {
  label: string;
  value: string;
  onChange: (value: string) => void;
  type?: string;
  testId?: string;
}) {
  return (
    <label className="flex flex-col gap-xs">
      <span className={labelClass}>{label}</span>
      <input type={type} data-testid={testId} value={value} onChange={(e) => onChange(e.target.value)} className={inputClass} />
    </label>
  );
}

function FileField({ label, onFile }: { label: string; onFile: (file: File | undefined) => void }) {
  return (
    <label className="flex flex-col gap-xs">
      <span className={labelClass}>{label}</span>
      <input type="file" accept="image/*,application/pdf" onChange={(e) => onFile(e.target.files?.[0])} className="text-body-medium" />
    </label>
  );
}

function StepForm({
  step,
  dict,
  onDone,
}: {
  step: KycStep;
  dict: Dictionary;
  onDone: (sent: ProviderKycProfile) => void;
}) {
  const t = dict.provider.kyc;
  const bootstrap = useQuery({ queryKey: ['bootstrap'], queryFn: () => bootstrapRepository.getBootstrap() });
  const [values, setValues] = useState<Record<string, string>>({});
  const [files, setFiles] = useState<Record<string, File | undefined>>({});
  const [consent, setConsent] = useState(false);
  const [resolved, setResolved] = useState<PayoutAccountResult>();
  const phone = usePhoneNumber();
  const [phoneError, setPhoneError] = useState<string>();
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState<Feedback>();
  const key = useRef<{ forInput: string; key: string }>(undefined);
  const v = (name: string) => values[name] ?? '';
  const set = (name: string) => (value: string) => setValues((current) => ({ ...current, [name]: value }));
  // The kinds the person's country accepts, in its pack's order. The one picked counts while it
  // is on offer, else the first: nothing picked yet, or a pack that arrived after the pick.
  const pack = bootstrap.data?.countryPack;
  const idTypes = offeredIdTypes(pack);
  const idType = idTypes.includes(v('idType')) ? v('idType') : (idTypes[0] ?? '');
  const idWords = idKindWords(dict, idType, pack);
  // Sent once: after an answer that got lost the next press repeats the same request, and with a
  // second copy of the file the server would refuse that.
  const uploaded = useRef(new Map<File, string>());
  const upload = async (original: File) => {
    const before = uploaded.current.get(original);
    if (before) return before;
    const ready = await kycFile(dict, original);
    if ('problem' in ready) throw new FileNotAccepted(ready.problem);
    const path = await mediaUploadRepository.upload({ bucket: 'kyc-docs', file: ready.file });
    uploaded.current.set(original, path);
    return path;
  };

  async function build(): Promise<KycStepInput | undefined> {
    switch (step.kind) {
      // Alone only where the country asks for the number and for no photo.
      case 'government_id': {
        const idNumber = cleanIdNumber(v('idNumber'));
        if (idType === '' || idNumber === '') return undefined;
        if (!idNumberFits(pack, idType, idNumber)) throw new NumberNotAccepted();
        return { kind: 'government_id', idType, idNumber };
      }
      case 'id_document_capture':
        return files.document ? { kind: 'id_document_capture', uploadRef: await upload(files.document) } : undefined;
      case 'police_clearance':
        if (!consent || !files.document || !v('certNumber') || !v('issueDate') || !v('expiryDate')) return undefined;
        return {
          kind: 'police_clearance',
          certificateNumber: v('certNumber').trim(),
          issueDate: v('issueDate'),
          expiryDate: v('expiryDate'),
          uploadRef: await upload(files.document),
        };
      case 'address':
        if (!v('line1').trim() || !v('city').trim() || !v('state')) return undefined;
        return {
          kind: 'address',
          line1: v('line1'),
          line2: v('line2') || undefined,
          city: v('city'),
          state: v('state'),
          landmarkNote: v('landmark') || undefined,
        };
      case 'guarantor':
        if (!v('name').trim() || phone.e164 === null || !v('relationship').trim()) return undefined;
        return { kind: 'guarantor', fullName: v('name'), phoneE164: phone.e164, relationship: v('relationship') };
      case 'payout_account':
        return resolved?.nameMatch ? { kind: 'payout_account', bankCode: v('bankCode'), accountNumber: v('accountNumber') } : undefined;
      case 'vehicle_documents':
        if (!files.licence || !files.registration) return undefined;
        return {
          kind: 'vehicle_documents',
          licenceUploadRef: await upload(files.licence),
          registrationUploadRef: await upload(files.registration),
          insuranceUploadRef: files.insurance ? await upload(files.insurance) : undefined,
        };
      case 'credentials': {
        if (!v('description').trim()) return undefined;
        const refs = files.document ? [await upload(files.document)] : [];
        return { kind: 'credentials', description: v('description'), uploadRefs: refs };
      }
      default:
        return undefined;
    }
  }

  async function submit() {
    if (step.kind === 'guarantor' && phone.e164 === null) {
      setPhoneError(dict.contactPhone.invalid);
      return;
    }
    setBusy(true);
    setNotice(undefined);
    try {
      const input = await build();
      if (!input) {
        setNotice({ text: dict.errors.ERR_INVALID_ARGUMENT, tone: 'error' });
        return;
      }
      const forInput = JSON.stringify(input);
      if (key.current?.forInput !== forInput) key.current = { forInput, key: newIdempotencyKey() };
      const sent = await providerKycRepository.submitStep(input, key.current.key);
      key.current = undefined;
      onDone(sent);
    } catch (error) {
      const text =
        error instanceof FileNotAccepted
          ? error.message
          : error instanceof NumberNotAccepted
            ? elevenDigits(dict, idType)
            : errorText(dict, error);
      setNotice({ text, tone: 'error' });
    } finally {
      setBusy(false);
    }
  }

  async function resolve() {
    setBusy(true);
    setNotice(undefined);
    try {
      setResolved(await providerKycRepository.resolvePayoutAccount({ bankCode: v('bankCode'), accountNumber: v('accountNumber') }));
    } catch (error) {
      setNotice({ text: errorText(dict, error), tone: 'error' });
    } finally {
      setBusy(false);
    }
  }

  if (step.kind === 'provider_facial' || step.kind === 'customer_facial') {
    return <p className={mutedText}>{t.selfieBody}</p>;
  }

  const states = pack?.serviceAreas ?? [];
  return (
    <div className="flex flex-col gap-md" data-testid={`kyc-form-${step.kind}`}>
      {step.kind === 'government_id' ? (
        <>
          <label className="flex flex-col gap-xs">
            <span className={labelClass}>{t.id.idKindLabel}</span>
            <select data-testid="kyc-id-type" value={idType} onChange={(e) => set('idType')(e.target.value)} className={inputClass}>
              {idTypes.map((code) => (
                <option key={code} value={code}>
                  {idKindWords(dict, code, pack).label}
                </option>
              ))}
            </select>
          </label>
          <Field label={idWords.numberLabel} value={v('idNumber')} onChange={set('idNumber')} testId="kyc-id-number" />
        </>
      ) : null}
      {step.kind === 'id_document_capture' ? <FileField label={t.file} onFile={(f) => setFiles({ document: f })} /> : null}
      {step.kind === 'police_clearance' ? (
        <>
          <Field label={t.certNumber} value={v('certNumber')} onChange={set('certNumber')} />
          <div className="grid gap-md sm:grid-cols-2">
            <Field label={t.issueDate} type="date" value={v('issueDate')} onChange={set('issueDate')} />
            <Field label={t.expiryDate} type="date" value={v('expiryDate')} onChange={set('expiryDate')} />
          </div>
          <FileField label={t.file} onFile={(f) => setFiles({ document: f })} />
          <label className="flex items-start gap-sm text-body-medium">
            <input type="checkbox" checked={consent} onChange={(e) => setConsent(e.target.checked)} />
            {t.consent}
          </label>
        </>
      ) : null}
      {step.kind === 'address' ? (
        <>
          <Field label={t.line1} value={v('line1')} onChange={set('line1')} testId="kyc-address-line1" />
          <Field label={t.line2} value={v('line2')} onChange={set('line2')} />
          <div className="grid gap-md sm:grid-cols-2">
            <Field label={t.city} value={v('city')} onChange={set('city')} testId="kyc-address-city" />
            <label className="flex flex-col gap-xs">
              <span className={labelClass}>{t.stateField}</span>
              <select data-testid="kyc-address-state" value={v('state')} onChange={(e) => set('state')(e.target.value)} className={inputClass}>
                <option value="">{dict.provider.onboarding.stateHint}</option>
                {states.map((s) => (
                  <option key={s.code} value={s.name}>
                    {s.name}
                  </option>
                ))}
              </select>
            </label>
          </div>
          <Field label={t.landmark} value={v('landmark')} onChange={set('landmark')} />
        </>
      ) : null}
      {step.kind === 'guarantor' ? (
        <>
          <Field label={t.guarantorName} value={v('name')} onChange={set('name')} />
          <PhoneNumberField
            dict={dict}
            phone={phone}
            label={t.guarantorPhone}
            error={phoneError}
            onEdit={() => setPhoneError(undefined)}
            testId="kyc-guarantor-phone"
          />
          <Field label={t.relationship} value={v('relationship')} onChange={set('relationship')} />
        </>
      ) : null}
      {step.kind === 'payout_account' ? (
        <>
          <div className="grid gap-md sm:grid-cols-2">
            <Field label={t.bankCode} value={v('bankCode')} onChange={set('bankCode')} />
            <Field label={t.accountNumber} value={v('accountNumber')} onChange={set('accountNumber')} />
          </div>
          <div>
            <button type="button" disabled={busy || !v('bankCode') || !v('accountNumber')} onClick={() => void resolve()} className={btnSecondary}>
              {t.resolve}
            </button>
          </div>
          {resolved ? (
            <p className={resolved.nameMatch ? 'text-body-medium text-success dark:text-success-dark' : 'text-body-medium text-error dark:text-error-dark'}>
              {resolved.resolvedName} · {resolved.maskedAccountNumber} · {resolved.nameMatch ? t.nameMatch : t.nameNoMatch}
            </p>
          ) : null}
        </>
      ) : null}
      {step.kind === 'vehicle_documents' ? (
        <>
          <FileField label={t.licence} onFile={(f) => setFiles((c) => ({ ...c, licence: f }))} />
          <FileField label={t.registration} onFile={(f) => setFiles((c) => ({ ...c, registration: f }))} />
          <FileField label={t.insurance} onFile={(f) => setFiles((c) => ({ ...c, insurance: f }))} />
        </>
      ) : null}
      {step.kind === 'credentials' ? (
        <>
          <label className="flex flex-col gap-xs">
            <span className={labelClass}>{t.description}</span>
            <textarea value={v('description')} onChange={(e) => set('description')(e.target.value)} rows={3} className={inputClass} />
          </label>
          <FileField label={t.file} onFile={(f) => setFiles({ document: f })} />
        </>
      ) : null}
      <div>
        <button type="button" data-testid={`kyc-save-${step.kind}`} disabled={busy} onClick={() => void submit()} className={btnPrimary}>
          {t.save}
        </button>
      </div>
      <Notice text={notice?.text} tone={notice?.tone} />
    </div>
  );
}
