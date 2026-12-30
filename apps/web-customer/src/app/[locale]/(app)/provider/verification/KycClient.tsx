'use client';

import Link from 'next/link';
import { useEffect, useRef, useState } from 'react';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { bootstrapRepository, mediaUploadRepository, providerKycRepository } from '@/lib/repositories';
import { newIdempotencyKey } from '@/lib/idempotency';
import { idTypeLabel } from '@/lib/idTypes';
import { bucketAccepts, prepareDocumentForUpload } from '@/lib/imageUpload';
import { idTypesFor } from '@/mocks/types';
import type {
  KycStep,
  KycStepInput,
  KycStepKind,
  KycStepStatus,
  PayoutAccountResult,
  ProviderKycProfile,
} from '@/mocks/types';
import { PhoneNumberField, usePhoneNumber } from '@/components/PhoneNumberField';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import {
  Notice,
  ProviderPage,
  btnPrimary,
  btnSecondary,
  card,
  errorText,
  inputClass,
  labelClass,
  mutedText,
  pageTitle,
  sectionTitle,
} from '../_shared';

type Feedback = { text: string; tone: 'success' | 'error' } | undefined;

/** A file kyc-docs would refuse, caught before it is sent. */
class FileNotAccepted extends Error {}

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

const WAITS_FOR_THE_PERSON: readonly KycStepStatus[] = ['not_started', 'consent_pending', 'rejected', 'expired'];

/** The first step that still waits for the person; undefined once staff have everything. A number
 * without its photo reads "in progress": what is missing is the photo, not the number. */
function nextToSend(profile: ProviderKycProfile): KycStep | undefined {
  return profile.steps.find((s) => s.required && WAITS_FOR_THE_PERSON.includes(s.status));
}

/** Why staff turned a step down, in the app's words. A reason this version does not know still gets some. */
function refusalText(t: Dictionary['provider']['kyc'], step: KycStep): string {
  const reasons: Record<string, string> = t.refused;
  return reasons[step.rejectionReasonKey ?? ''] ?? t.refused.kycRejectOther;
}

export function KycClient({ locale, dict }: { locale: Locale; dict: Dictionary }) {
  const t = dict.provider.kyc;
  const queryClient = useQueryClient();
  const profile = useQuery({ queryKey: ['provider', 'kyc'], queryFn: () => providerKycRepository.getKycProfile() });
  const [open, setOpen] = useState<KycStepKind>();
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState<Feedback>();
  const reviewKey = useRef<string>(undefined);
  const next = profile.data && nextToSend(profile.data);
  // From onboarding at sign up: the documents can wait (owner brief 2026-12-01).
  const [firstRun, setFirstRun] = useState(false);
  useEffect(() => setFirstRun(new URLSearchParams(window.location.search).get('firstRun') === '1'), []);

  async function submitForReview() {
    setBusy(true);
    setNotice(undefined);
    reviewKey.current ??= newIdempotencyKey();
    try {
      await providerKycRepository.submitForReview(reviewKey.current);
      reviewKey.current = undefined;
      setNotice({ text: t.submitted, tone: 'success' });
      await queryClient.invalidateQueries({ queryKey: ['provider', 'kyc'] });
    } catch (error) {
      setNotice({ text: errorText(dict, error), tone: 'error' });
    } finally {
      setBusy(false);
    }
  }

  return (
    <ProviderPage locale={locale} dict={dict}>
      <div className="flex flex-wrap items-center justify-between gap-md">
        <h1 className={pageTitle}>{t.title}</h1>
        {profile.data ? (
          <StatusChip label={t.overall[profile.data.overallStatus]} tone={tone(profile.data.overallStatus)} />
        ) : null}
      </div>
      {firstRun ? (
        <p data-testid="kyc-first-run" className="text-body-large text-ink-primary dark:text-ink-dark-primary">
          {t.firstRunIntro}
        </p>
      ) : null}
      <p className={mutedText}>{t.intro}</p>
      <Link href={`/${locale}/provider/onboarding`} className="text-label-large text-brand-primary hover:underline dark:text-brand-secondary">
        {t.editServices}
      </Link>
      <Notice text={notice?.text} tone={notice?.tone} />
      {profile.isPending ? (
        <StateBlock variant="loading" />
      ) : profile.isLoadingError ? (
        <StateBlock variant="error" errorMessage={errorText(dict, profile.error)} retryLabel={dict.common.retry} onRetry={() => void profile.refetch()} />
      ) : (
        <>
          <ul className="flex flex-col gap-md" data-testid="kyc-steps">
            {profile.data.steps.map((step) => (
              <li key={step.kind} className={`${card} flex flex-col gap-md`} data-testid={`kyc-step-${step.kind}`}>
                <div className="flex flex-wrap items-center justify-between gap-sm">
                  <span className={sectionTitle}>{t.steps[step.kind]}</span>
                  <div className="flex items-center gap-sm">
                    <StatusChip label={t.overall[step.status]} tone={tone(step.status)} />
                    {step.status !== 'verified' && step.status !== 'in_review' ? (
                      <button
                        type="button"
                        data-testid={`kyc-open-${step.kind}`}
                        onClick={() => setOpen(open === step.kind ? undefined : step.kind)}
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
                ) : null}
                {open === step.kind ? (
                  <StepForm
                    step={step}
                    dict={dict}
                    onDone={(sent) => {
                      // On to the next one still missing: people typed the ID number, saw it
                      // listed and left, and nobody can check a number without the photo.
                      const following = nextToSend(sent)?.kind;
                      setOpen(following === step.kind ? undefined : following);
                      setNotice({ text: t.saved, tone: 'success' });
                      queryClient.setQueryData(['provider', 'kyc'], sent);
                    }}
                  />
                ) : null}
              </li>
            ))}
          </ul>
          {next ? (
            open === next.kind ? null : (
              <div>
                <button type="button" data-testid="kyc-next" onClick={() => setOpen(next.kind)} className={btnPrimary}>
                  {t.next.replace('{step}', t.steps[next.kind])}
                </button>
              </div>
            )
          ) : profile.data.overallStatus !== 'verified' && profile.data.overallStatus !== 'in_review' ? (
            <div>
              <button type="button" data-testid="kyc-submit-review" disabled={busy} onClick={() => void submitForReview()} className={btnPrimary}>
                {t.submit}
              </button>
            </div>
          ) : null}
        </>
      )}
      {firstRun ? (
        <Link href={`/${locale}`} data-testid="kyc-skip" className={btnSecondary}>
          {t.skip}
        </Link>
      ) : null}
    </ProviderPage>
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
  const idTypes = idTypesFor(bootstrap.data?.countryPack);
  const idType = idTypes.includes(v('idType')) ? v('idType') : idTypes[0];
  // A photo of a document is re-encoded first, so the camera's location and the rest of its
  // metadata never reach storage; a PDF goes as it is.
  // Sent once: after an answer that got lost the next press repeats the same request, and with a
  // second copy of the file the server would refuse that.
  const uploaded = useRef(new Map<File, string>());
  const upload = async (original: File) => {
    const before = uploaded.current.get(original);
    if (before) return before;
    const file = await prepareDocumentForUpload(original);
    if (!bucketAccepts('kyc-docs', file)) throw new FileNotAccepted();
    const path = await mediaUploadRepository.upload({ bucket: 'kyc-docs', file });
    uploaded.current.set(original, path);
    return path;
  };

  async function build(): Promise<KycStepInput | undefined> {
    switch (step.kind) {
      case 'government_id':
        return v('idNumber').trim() ? { kind: 'government_id', idType, idNumber: v('idNumber').trim() } : undefined;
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
      setNotice({ text: error instanceof FileNotAccepted ? t.fileType : errorText(dict, error), tone: 'error' });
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

  const states = bootstrap.data?.countryPack.serviceAreas ?? [];
  return (
    <div className="flex flex-col gap-md" data-testid={`kyc-form-${step.kind}`}>
      {step.kind === 'government_id' ? (
        <>
          <label className="flex flex-col gap-xs">
            <span className={labelClass}>{t.idType}</span>
            <select data-testid="kyc-id-type" value={idType} onChange={(e) => set('idType')(e.target.value)} className={inputClass}>
              {idTypes.map((code) => (
                <option key={code} value={code}>
                  {idTypeLabel(t.idTypes, code)}
                </option>
              ))}
            </select>
          </label>
          <Field label={t.idNumber} value={v('idNumber')} onChange={set('idNumber')} testId="kyc-id-number" />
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
