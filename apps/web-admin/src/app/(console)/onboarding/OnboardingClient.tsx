'use client';

// Onboarding (owner brief 2026-12-10): a super admin opens accounts in any beta or live
// country, a country admin only in its own. The form checks the same limits the admin-onboard
// Edge Function does (src/lib/onboarding.ts) so a mistake points at its field; the server
// still decides, and its refusals land here as dictionary copy.

import { useEffect, useMemo, useRef, useState, type ReactNode } from 'react';
import { useRouter } from 'next/navigation';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import { countriesInScope, isSuperAdmin } from '@/lib/access';
import {
  BUSINESS_TYPES,
  EMPTY_ONBOARDING_FORM,
  validateOnboarding,
  type OnboardingField,
  type OnboardingFieldError,
  type OnboardingForm,
} from '@/lib/onboarding';
import { onboardingRepository } from '@/lib/repositories';
import type { BusinessType, OnboardingRecord } from '@/mocks/types';
import { DataTable, type Column } from '@/components/DataTable';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import { inputClass, labelClass, panelClass, primaryButton } from '../_form';
import {
  adminRoles,
  can,
  countryName,
  errorText,
  formatDateTime,
  isSessionError,
  useAdminSession,
} from '../_shared';

const t = dict.onboarding;

function Segmented<T extends string>({
  label,
  value,
  options,
  onChange,
}: {
  label: string;
  value: T;
  options: Array<{ value: T; label: string }>;
  onChange: (value: T) => void;
}) {
  return (
    <div className="flex flex-col gap-xs">
      <span className={labelClass}>{label}</span>
      <div role="group" aria-label={label} className="inline-flex w-fit overflow-hidden rounded-md border border-outline dark:border-outline-dark">
        {options.map((o) => {
          const active = o.value === value;
          return (
            <button
              key={o.value}
              type="button"
              aria-pressed={active}
              onClick={() => onChange(o.value)}
              className={`px-lg py-sm text-label-large transition-colors duration-normal ease-standard ${
                active
                  ? 'bg-brand-primary text-brand-on-primary'
                  : 'text-ink-primary hover:bg-surface-muted dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted'
              }`}
            >
              {o.label}
            </button>
          );
        })}
      </div>
    </div>
  );
}

function FormField({
  id,
  label,
  error,
  hint,
  children,
}: {
  id: string;
  label: string;
  error?: OnboardingFieldError;
  hint?: string;
  children: ReactNode;
}) {
  return (
    <div className="flex flex-col gap-xs">
      <label htmlFor={id} className={labelClass}>
        {label}
      </label>
      {children}
      {error ? (
        <span id={`${id}-error`} className="text-body-small text-error dark:text-error-dark">
          {t.fieldErrors[error]}
        </span>
      ) : hint ? (
        <span className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">{hint}</span>
      ) : null}
    </div>
  );
}

export function OnboardingClient() {
  const router = useRouter();
  const queryClient = useQueryClient();
  const sessionQuery = useAdminSession();
  const roles = adminRoles(sessionQuery.data);
  const mayRead = roles !== undefined && can(roles, 'onboarding.read');
  const mayCreate = roles !== undefined && can(roles, 'onboarding.create');
  const superAdmin = roles !== undefined && isSuperAdmin(roles);
  const scope = sessionQuery.data?.admin.countryScope ?? null;

  const [form, setForm] = useState<OnboardingForm>(EMPTY_ONBOARDING_FORM);
  const [fieldErrors, setFieldErrors] = useState<Partial<Record<OnboardingField, OnboardingFieldError>>>({});
  const [submitError, setSubmitError] = useState<string | null>(null);
  const [success, setSuccess] = useState<{ business: boolean } | null>(null);
  const [busy, setBusy] = useState(false);

  // One key per intent: the same payload retried reuses it, a changed form starts a new one.
  const intentKeys = useRef<Record<string, string>>({});

  const countriesQuery = useQuery({
    queryKey: ['onboarding', 'countries'],
    queryFn: () => onboardingRepository.listCountries(),
    enabled: mayRead,
    staleTime: 5 * 60_000,
  });
  const recentQuery = useQuery({
    queryKey: ['onboarding', 'recent'],
    queryFn: () => onboardingRepository.listRecent(50),
    enabled: mayRead,
  });

  const countries = useMemo(
    () => countriesInScope(countriesQuery.data ?? [], superAdmin ? null : scope),
    [countriesQuery.data, superAdmin, scope],
  );

  // A country admin with one country never has to pick it.
  useEffect(() => {
    if (form.country === '' && countries.length === 1) {
      setForm((f) => ({ ...f, country: countries[0]!.code }));
    }
  }, [countries, form.country]);

  useEffect(() => {
    for (const error of [countriesQuery.error, recentQuery.error]) {
      if (error && isSessionError(error)) router.replace('/sign-in');
    }
  }, [countriesQuery.error, recentQuery.error, router]);

  const set = <K extends keyof OnboardingForm>(key: K, value: OnboardingForm[K]) => {
    setForm((f) => ({ ...f, [key]: value }));
    setSuccess(null);
    if (key in fieldErrors) {
      setFieldErrors((e) => {
        const next = { ...e };
        delete next[key as OnboardingField];
        if (key === 'email' || key === 'phone') {
          if (next.email === 'contactRequired') delete next.email;
          if (next.phone === 'contactRequired') delete next.phone;
        }
        return next;
      });
    }
  };

  const submit = async () => {
    setSubmitError(null);
    setSuccess(null);
    const result = validateOnboarding(form, countries.map((c) => c.code));
    if (!result.ok) {
      setFieldErrors(result.errors);
      return;
    }
    setFieldErrors({});
    const intent = JSON.stringify(result.payload);
    const key = (intentKeys.current[intent] ??= newIdempotencyKey());
    setBusy(true);
    try {
      const done = await onboardingRepository.onboard(result.payload, key);
      delete intentKeys.current[intent];
      setSuccess({ business: done.organizationId !== null });
      setForm((f) => ({
        ...EMPTY_ONBOARDING_FORM,
        accountKind: f.accountKind,
        purpose: f.purpose,
        country: f.country,
      }));
      void queryClient.invalidateQueries({ queryKey: ['onboarding', 'recent'] });
      void queryClient.invalidateQueries({ queryKey: ['verification'] });
      void queryClient.invalidateQueries({ queryKey: ['directory'] });
    } catch (e) {
      if (isSessionError(e)) router.replace('/sign-in');
      else setSubmitError(errorText(e));
    } finally {
      setBusy(false);
    }
  };

  if (sessionQuery.isPending) return <StateBlock variant="loading" />;
  if (!mayRead) {
    return <StateBlock variant="empty" emptyTitle={dict.errors.ERR_PERMISSION_DENIED} />;
  }

  const business = form.accountKind === 'business';
  const describedBy = (field: OnboardingField) =>
    fieldErrors[field] ? `ob-${field}-error` : undefined;
  const textInput = (field: OnboardingField, type: 'text' | 'email' | 'tel' = 'text') => (
    <input
      id={`ob-${field}`}
      type={type}
      value={form[field]}
      onChange={(e) => set(field, e.target.value as OnboardingForm[typeof field])}
      aria-invalid={fieldErrors[field] ? true : undefined}
      aria-describedby={describedBy(field)}
      className={inputClass}
    />
  );

  const columns: Column<OnboardingRecord>[] = [
    { key: 'name', label: t.recent.columns.name, render: (r) => r.displayName },
    {
      key: 'contact',
      label: t.recent.columns.contact,
      render: (r) => [r.email, r.phone].filter(Boolean).join(' · ') || '—',
    },
    {
      key: 'kind',
      label: t.recent.columns.kind,
      render: (r) => (
        <StatusChip
          label={r.accountKind === 'business' ? t.kind.business : t.kind.individual}
          tone={r.accountKind === 'business' ? 'info' : 'neutral'}
        />
      ),
    },
    {
      key: 'purpose',
      label: t.recent.columns.purpose,
      render: (r) => t.purpose[r.purpose],
    },
    { key: 'business', label: t.recent.columns.business, render: (r) => r.legalName ?? '—' },
    { key: 'country', label: t.recent.columns.country, render: (r) => countryName(r.country) },
    { key: 'by', label: t.recent.columns.by, render: (r) => r.onboardedByName },
    { key: 'when', label: t.recent.columns.when, render: (r) => formatDateTime(r.createdAt) },
  ];

  return (
    <div className="flex flex-col gap-xl">
      <div className="flex flex-col gap-xs">
        <h1 className="text-headline-medium text-ink-primary dark:text-ink-dark-primary">{t.title}</h1>
        <p className="max-w-3xl text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
          {t.subtitle}
        </p>
      </div>

      {mayCreate ? (
        countriesQuery.isPending ? (
          <StateBlock variant="loading" />
        ) : countriesQuery.isError ? (
          <StateBlock
            variant="error"
            errorMessage={errorText(countriesQuery.error)}
            retryLabel={dict.common.retry}
            onRetry={() => void countriesQuery.refetch()}
          />
        ) : countries.length === 0 ? (
          <StateBlock variant="empty" emptyTitle={t.noCountries} />
        ) : (
          <form
            noValidate
            className={`${panelClass} max-w-4xl`}
            onSubmit={(e) => {
              e.preventDefault();
              void submit();
            }}
          >
            <div className="flex flex-wrap gap-xl">
              <Segmented
                label={t.kind.label}
                value={form.accountKind}
                options={[
                  { value: 'individual', label: t.kind.individual },
                  { value: 'business', label: t.kind.business },
                ]}
                onChange={(v) => set('accountKind', v)}
              />
              <Segmented
                label={t.purpose.label}
                value={form.purpose}
                options={[
                  { value: 'customer', label: t.purpose.customer },
                  { value: 'provider', label: t.purpose.provider },
                ]}
                onChange={(v) => set('purpose', v)}
              />
            </div>

            <h2 className="text-title-medium text-ink-primary dark:text-ink-dark-primary">
              {t.sections.person}
            </h2>
            <div className="grid gap-lg md:grid-cols-2">
              <FormField id="ob-fullName" label={t.fields.fullName} error={fieldErrors.fullName}>
                {textInput('fullName')}
              </FormField>
              <FormField id="ob-country" label={t.fields.country} error={fieldErrors.country}>
                <select
                  id="ob-country"
                  value={form.country}
                  onChange={(e) => set('country', e.target.value)}
                  aria-invalid={fieldErrors.country ? true : undefined}
                  aria-describedby={describedBy('country')}
                  className={inputClass}
                >
                  {countries.length > 1 ? <option value="">{t.fields.countryPlaceholder}</option> : null}
                  {countries.map((c) => (
                    <option key={c.code} value={c.code}>
                      {`${c.name} (${c.code}) · ${t.countryStatus[c.status]}`}
                    </option>
                  ))}
                </select>
              </FormField>
              <FormField
                id="ob-email"
                label={t.fields.email}
                error={fieldErrors.email}
                hint={t.fields.contactHint}
              >
                {textInput('email', 'email')}
              </FormField>
              <FormField id="ob-phone" label={t.fields.phone} error={fieldErrors.phone}>
                {textInput('phone', 'tel')}
              </FormField>
            </div>

            {business ? (
              <>
                <h2 className="text-title-medium text-ink-primary dark:text-ink-dark-primary">
                  {t.sections.business}
                </h2>
                <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                  {t.sections.businessNote}
                </p>
                <div className="grid gap-lg md:grid-cols-2">
                  <FormField id="ob-legalName" label={t.fields.legalName} error={fieldErrors.legalName}>
                    {textInput('legalName')}
                  </FormField>
                  <FormField
                    id="ob-registrationNumber"
                    label={t.fields.registrationNumber}
                    error={fieldErrors.registrationNumber}
                  >
                    {textInput('registrationNumber')}
                  </FormField>
                  <FormField id="ob-businessType" label={t.fields.businessType} error={fieldErrors.businessType}>
                    <select
                      id="ob-businessType"
                      value={form.businessType}
                      onChange={(e) => set('businessType', e.target.value as BusinessType | '')}
                      aria-invalid={fieldErrors.businessType ? true : undefined}
                      aria-describedby={describedBy('businessType')}
                      className={inputClass}
                    >
                      <option value="">{t.fields.businessTypePlaceholder}</option>
                      {BUSINESS_TYPES.map((bt) => (
                        <option key={bt} value={bt}>
                          {t.businessTypes[bt]}
                        </option>
                      ))}
                    </select>
                  </FormField>
                  <FormField id="ob-taxId" label={t.fields.taxId} error={fieldErrors.taxId}>
                    {textInput('taxId')}
                  </FormField>
                  <FormField id="ob-industry" label={t.fields.industry} error={fieldErrors.industry}>
                    {textInput('industry')}
                  </FormField>
                  <FormField id="ob-addressLine" label={t.fields.addressLine} error={fieldErrors.addressLine}>
                    {textInput('addressLine')}
                  </FormField>
                  <FormField id="ob-city" label={t.fields.city} error={fieldErrors.city}>
                    {textInput('city')}
                  </FormField>
                  <FormField id="ob-stateRegion" label={t.fields.stateRegion} error={fieldErrors.stateRegion}>
                    {textInput('stateRegion')}
                  </FormField>
                  <FormField id="ob-contactEmail" label={t.fields.contactEmail} error={fieldErrors.contactEmail}>
                    {textInput('contactEmail', 'email')}
                  </FormField>
                  <FormField id="ob-contactPhone" label={t.fields.contactPhone} error={fieldErrors.contactPhone}>
                    {textInput('contactPhone', 'tel')}
                  </FormField>
                </div>
              </>
            ) : null}

            {success ? (
              <div
                role="status"
                className="rounded-md border border-success bg-success/10 px-lg py-md text-body-medium text-ink-primary dark:border-success-dark dark:bg-success-dark/20 dark:text-ink-dark-primary"
              >
                <p>{t.success}</p>
                {success.business ? <p className="mt-xs">{t.successBusiness}</p> : null}
              </div>
            ) : null}
            {submitError ? (
              <p role="alert" className="text-body-medium text-error dark:text-error-dark">
                {submitError}
              </p>
            ) : null}

            <div>
              <button type="submit" disabled={busy} className={primaryButton}>
                {busy ? t.submitting : t.submitCta}
              </button>
            </div>
          </form>
        )
      ) : null}

      <section className="flex flex-col gap-md">
        <h2 className="text-title-large text-ink-primary dark:text-ink-dark-primary">{t.recent.title}</h2>
        {recentQuery.isPending ? (
          <StateBlock variant="loading" />
        ) : recentQuery.isError ? (
          <StateBlock
            variant="error"
            errorMessage={errorText(recentQuery.error)}
            retryLabel={dict.common.retry}
            onRetry={() => void recentQuery.refetch()}
          />
        ) : (
          <DataTable
            columns={columns}
            rows={recentQuery.data}
            keyOf={(r) => r.id}
            emptyTitle={t.recent.empty}
          />
        )}
      </section>
    </div>
  );
}
