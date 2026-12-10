'use client';

import { useRouter } from 'next/navigation';
import { useEffect, useRef, useState } from 'react';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import {
  bootstrapRepository,
  catalogRepository,
  organizationRepository,
  providerKycRepository,
} from '@/lib/repositories';
import { newIdempotencyKey } from '@/lib/idempotency';
import type { ProviderKind, VehicleType } from '@/mocks/types';
import { StateBlock } from '@/components/StateBlock';
import {
  BusinessFields,
  businessFieldsComplete,
  emptyBusinessFields,
  toRegisterBusinessInput,
  type BusinessFieldValues,
} from '@/components/BusinessFields';
import {
  Notice,
  ProviderPage,
  btnPrimary,
  card,
  categoryDescription,
  categoryLabel,
  errorText,
  inputClass,
  labelClass,
  fill,
  mutedText,
  pageTitle,
} from '../_shared';

const VEHICLES: VehicleType[] = ['walking', 'bicycle', 'motorcycle', 'tricycle', 'car', 'van', 'truck'];

export function OnboardingClient({ locale, dict }: { locale: Locale; dict: Dictionary }) {
  const t = dict.provider.onboarding;
  const router = useRouter();
  const queryClient = useQueryClient();
  const profile = useQuery({ queryKey: ['provider', 'kyc'], queryFn: () => providerKycRepository.getKycProfile() });
  const categories = useQuery({ queryKey: ['catalog', 'categories'], queryFn: () => catalogRepository.getCategories() });
  const bootstrap = useQuery({ queryKey: ['bootstrap'], queryFn: () => bootstrapRepository.getBootstrap() });
  const areas = bootstrap.data?.countryPack.serviceAreas ?? [];

  // A business provider is a registered company (2026-12-10): register_business
  // with purpose 'provider' makes the provider profile a business one, and
  // the business sends offers only once an admin has verified it.
  const businesses = useQuery({
    queryKey: ['business', 'accounts'],
    queryFn: () => organizationRepository.getMyBusinessAccounts(),
  });
  const providerBusiness = businesses.data?.find((b) => b.isProvider && b.role === 'owner');
  const [kind, setKind] = useState<ProviderKind>('individual');
  const [business, setBusiness] = useState<BusinessFieldValues>(emptyBusinessFields);
  const businessKey = useRef<{ forInput: string; key: string }>(undefined);
  const [services, setServices] = useState<string[]>([]);
  const [serviceQuery, setServiceQuery] = useState('');
  const [state, setState] = useState('');
  const [vehicle, setVehicle] = useState<VehicleType | ''>('');
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState<{ text: string; tone: 'success' | 'error' }>();
  const key = useRef<{ forInput: string; key: string }>(undefined);

  useEffect(() => {
    const p = profile.data;
    if (!p) return;
    setKind(p.kind);
    setServices(p.serviceCategoryIds);
    setState(p.serviceAreaIds[0] ?? '');
    setVehicle(p.vehicleType ?? '');
  }, [profile.data]);

  // A business already registered to order errands is the same company: start
  // from its details. The registration number is sealed, so it is typed again.
  useEffect(() => {
    const own = businesses.data?.find((b) => b.role === 'owner');
    if (!own) return;
    if (own.isProvider) setKind('business');
    setBusiness((current) =>
      current.legalName !== ''
        ? current
        : {
            ...current,
            legalName: own.legalName,
            businessType: own.businessType ?? '',
            addressLine: own.addressLine ?? '',
            city: own.city ?? '',
            stateRegion: own.stateRegion ?? '',
            contactEmail: own.contactEmail ?? '',
            contactPhone: own.contactPhone ?? '',
          },
    );
  }, [businesses.data]);

  const registering = kind === 'business' && !providerBusiness;

  async function save() {
    const input = {
      kind,
      serviceCategoryIds: services,
      // One state, from the dropdown: the code goes over the wire.
      serviceAreaIds: state ? [state] : [],
      vehicleType: vehicle || undefined,
      businessName: registering ? business.legalName.trim() || undefined : undefined,
    };
    const forInput = JSON.stringify(input);
    if (key.current?.forInput !== forInput) key.current = { forInput, key: newIdempotencyKey() };
    setBusy(true);
    setNotice(undefined);
    try {
      await providerKycRepository.saveOnboarding(input, key.current.key);
      key.current = undefined;
      if (registering) {
        const register = toRegisterBusinessInput(business, 'provider');
        const forRegister = JSON.stringify(register);
        if (businessKey.current?.forInput !== forRegister) {
          businessKey.current = { forInput: forRegister, key: newIdempotencyKey() };
        }
        await organizationRepository.registerBusiness(register, businessKey.current.key);
        businessKey.current = undefined;
        await queryClient.invalidateQueries({ queryKey: ['business', 'accounts'] });
      }
      setNotice({ text: registering ? t.businessRegistered : t.saved, tone: 'success' });
      await queryClient.invalidateQueries({ queryKey: ['provider', 'kyc'] });
      router.push(`/${locale}/provider/verification?firstRun=1`);
    } catch (error) {
      setNotice({ text: errorText(dict, error), tone: 'error' });
    } finally {
      setBusy(false);
    }
  }

  if (profile.isPending || categories.isPending || businesses.isPending) {
    return (
      <ProviderPage locale={locale} dict={dict}>
        <StateBlock variant="loading" />
      </ProviderPage>
    );
  }

  const words = serviceQuery.trim().toLowerCase().split(/\s+/).filter((w) => w !== '');
  // Chosen services stay listed whatever the search, so a provider never loses one from view.
  const shownServices = (categories.data ?? []).filter((c) => {
    if (services.includes(c.id) || words.length === 0) return true;
    const haystack = [
      categoryLabel(dict, categories.data ?? [], c.id),
      categoryDescription(dict, c) ?? '',
      ...Object.values(c.displayNames ?? {}),
      c.id.replace(/_/g, ' '),
    ]
      .join(' ')
      .toLowerCase();
    return words.every((w) => haystack.includes(w));
  });

  return (
    <ProviderPage locale={locale} dict={dict}>
      <h1 className={pageTitle}>{t.title}</h1>
      <section className={`${card} flex flex-col gap-lg`}>
        <fieldset className="flex flex-col gap-xs">
          <legend className={labelClass}>{t.kind}</legend>
          <div className="flex flex-wrap gap-lg">
            {(['individual', 'business'] as const).map((k) => (
              <label key={k} className="flex items-center gap-xs text-body-medium">
                <input type="radio" name="provider-kind" checked={kind === k} onChange={() => setKind(k)} />
                {t[k]}
              </label>
            ))}
          </div>
        </fieldset>
        {kind === 'business' && providerBusiness ? (
          <p
            data-testid="onboarding-business-status"
            className="rounded-md border border-outline p-md text-body-medium text-ink-primary dark:border-outline-dark dark:text-ink-dark-primary"
          >
            {fill(
              providerBusiness.verificationStatus === 'verified'
                ? t.businessVerified
                : providerBusiness.verificationStatus === 'rejected'
                  ? t.businessRejected
                  : t.businessUnderReview,
              { name: providerBusiness.legalName },
            )}
          </p>
        ) : null}
        {registering ? (
          <div className="flex flex-col gap-md" data-testid="onboarding-business">
            <p className={mutedText}>{t.businessIntro}</p>
            <BusinessFields
              dict={dict}
              value={business}
              onChange={setBusiness}
              inputClassName={inputClass}
              labelClassName={labelClass}
              idPrefix="onboarding-business"
            />
          </div>
        ) : null}

        <fieldset className="flex flex-col gap-xs" data-testid="onboarding-services">
          <legend className={labelClass}>{t.services}</legend>
          {/* The customer's list, choosing several: one catalogue for both sides. */}
          <input
            type="search"
            aria-label={dict.servicePicker.search}
            placeholder={dict.servicePicker.search}
            value={serviceQuery}
            onChange={(e) => setServiceQuery(e.target.value)}
            className={inputClass}
          />
          <div className="grid gap-xs sm:grid-cols-2">
            {shownServices.map((c) => (
              <label key={c.id} className="flex items-start gap-xs text-body-medium">
                <input
                  type="checkbox"
                  className="mt-[3px]"
                  data-testid={`onboarding-service-${c.id}`}
                  checked={services.includes(c.id)}
                  onChange={(e) =>
                    setServices((current) => (e.target.checked ? [...current, c.id] : current.filter((id) => id !== c.id)))
                  }
                />
                <span className="flex flex-col">
                  {categoryLabel(dict, categories.data ?? [], c.id)}
                  {categoryDescription(dict, c) ? (
                    <span className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                      {categoryDescription(dict, c)}
                    </span>
                  ) : null}
                </span>
              </label>
            ))}
          </div>
          {shownServices.length === 0 ? (
            <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">{dict.servicePicker.empty}</p>
          ) : null}
        </fieldset>

        <label className="flex flex-col gap-xs">
          <span className={labelClass}>{t.state}</span>
          <select data-testid="onboarding-state" value={state} onChange={(e) => setState(e.target.value)} className={inputClass}>
            <option value="">{t.stateHint}</option>
            {areas.map((area) => (
              <option key={area.code} value={area.code}>
                {area.name}
              </option>
            ))}
          </select>
        </label>

        <label className="flex flex-col gap-xs">
          <span className={labelClass}>{t.vehicle}</span>
          <select value={vehicle} onChange={(e) => setVehicle(e.target.value as VehicleType | '')} className={inputClass}>
            <option value="">{t.vehicleNone}</option>
            {VEHICLES.map((v) => (
              <option key={v} value={v}>
                {t.vehicleTypes[v]}
              </option>
            ))}
          </select>
        </label>

        <div>
          <button
            type="button"
            data-testid="onboarding-save"
            disabled={busy || services.length === 0 || !state || (registering && !businessFieldsComplete(business))}
            onClick={() => void save()}
            className={btnPrimary}
          >
            {t.save}
          </button>
        </div>
        <Notice text={notice?.text} tone={notice?.tone} />
        <p className={mutedText}>{dict.provider.lockedBody}</p>
      </section>
    </ProviderPage>
  );
}
