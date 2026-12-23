'use client';

import { useRouter } from 'next/navigation';
import { useRef, useState } from 'react';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import {
  bootstrapRepository,
  catalogRepository,
  organizationRepository,
  providerKycRepository,
  userRepository,
} from '@/lib/repositories';
import { newIdempotencyKey } from '@/lib/idempotency';
import type {
  BusinessAccount,
  ProviderKind,
  ProviderKycProfile,
  ServiceArea,
  ServiceCategory,
  VehicleType,
} from '@/mocks/types';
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

interface Saved {
  profile: ProviderKycProfile;
  businesses: BusinessAccount[];
  name: string;
}

/**
 * Saving writes the whole form over what is stored, so there is no form to save until what is
 * stored has been read (V14, 2026-12-22): read afresh for every visit, and left alone while the
 * form is open.
 */
export function OnboardingClient({ locale, dict }: { locale: Locale; dict: Dictionary }) {
  const saved = useQuery({
    queryKey: ['provider', 'setup'],
    queryFn: async (): Promise<Saved> => {
      const [profile, businesses, user] = await Promise.all([
        providerKycRepository.getKycProfile(),
        organizationRepository.getMyBusinessAccounts(),
        userRepository.getProfile(),
      ]);
      return { profile, businesses, name: user.displayName.trim() };
    },
    staleTime: Infinity,
    gcTime: 0,
  });
  const categories = useQuery({ queryKey: ['catalog', 'categories'], queryFn: () => catalogRepository.getCategories() });
  const bootstrap = useQuery({ queryKey: ['bootstrap'], queryFn: () => bootstrapRepository.getBootstrap() });
  const failed = [saved, categories, bootstrap].find((query) => query.isLoadingError);

  return (
    <ProviderPage locale={locale} dict={dict}>
      {failed ? (
        <StateBlock
          variant="error"
          errorMessage={errorText(dict, failed.error)}
          retryLabel={dict.common.retry}
          onRetry={() => void failed.refetch()}
        />
      ) : saved.data && categories.data && bootstrap.data ? (
        <SetupForm
          saved={saved.data}
          categories={categories.data}
          areas={bootstrap.data.countryPack.serviceAreas ?? []}
          locale={locale}
          dict={dict}
        />
      ) : (
        <StateBlock variant="loading" />
      )}
    </ProviderPage>
  );
}

function SetupForm({
  saved: { profile, businesses, name: savedName },
  categories,
  areas,
  locale,
  dict,
}: {
  saved: Saved;
  categories: ServiceCategory[];
  areas: ServiceArea[];
  locale: Locale;
  dict: Dictionary;
}) {
  const t = dict.provider.onboarding;
  const router = useRouter();
  const queryClient = useQueryClient();
  // Staff have approved this provider: the server then refuses another vehicle or business name,
  // and by that time it has already replaced the services and states of the same save.
  const approved = profile.overallStatus === 'verified';

  // A business provider is a registered company (2026-12-10): register_business
  // with purpose 'provider' makes the provider profile a business one, and
  // the business sends offers only once an admin has verified it.
  const owned = businesses.find((b) => b.role === 'owner');
  const providerBusiness = businesses.find((b) => b.isProvider && b.role === 'owner');
  const [kind, setKind] = useState<ProviderKind>(owned?.isProvider ? 'business' : profile.kind);
  // Customers read it on every offer. Signing up with an email never asks for one (only Google
  // brings it), so somebody who works on their own gives it here; a business has its own.
  const [name, setName] = useState(savedName);
  const nameOnFile = useRef(savedName);
  // A business already registered to order errands is the same company: start
  // from its details. The registration number is sealed, so it is typed again.
  const [business, setBusiness] = useState<BusinessFieldValues>(() => ({
    ...emptyBusinessFields,
    legalName: owned?.legalName ?? '',
    businessType: owned?.businessType ?? '',
    addressLine: owned?.addressLine ?? '',
    city: owned?.city ?? '',
    stateRegion: owned?.stateRegion ?? '',
    contactEmail: owned?.contactEmail ?? '',
    contactPhone: owned?.contactPhone ?? '',
  }));
  const businessKey = useRef<{ forInput: string; key: string }>(undefined);
  // Only what is still on offer: a service or state withdrawn since then is nowhere on this form,
  // and the server would refuse the whole save for it.
  const [services, setServices] = useState(() =>
    profile.serviceCategoryIds.filter((id) => categories.some((c) => c.id === id)),
  );
  const [states, setStates] = useState(() =>
    profile.serviceAreaIds.filter((code) => areas.some((area) => area.code === code)),
  );
  const [serviceQuery, setServiceQuery] = useState('');
  const [vehicle, setVehicle] = useState<VehicleType | ''>(profile.vehicleType ?? '');
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState<{ text: string; tone: 'success' | 'error' }>();
  const key = useRef<{ forInput: string; key: string }>(undefined);

  const registering = kind === 'business' && !providerBusiness;

  async function save() {
    const input = {
      kind,
      serviceCategoryIds: services,
      serviceAreaIds: states,
      vehicleType: approved ? undefined : vehicle || undefined,
    };
    const forInput = JSON.stringify(input);
    if (key.current?.forInput !== forInput) key.current = { forInput, key: newIdempotencyKey() };
    setBusy(true);
    setNotice(undefined);
    try {
      if (kind === 'individual' && name.trim() !== nameOnFile.current) {
        queryClient.setQueryData(['user', 'me'], await userRepository.updateDisplayName(name));
        nameOnFile.current = name.trim();
      }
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
        void queryClient.invalidateQueries({ queryKey: ['business', 'accounts'] });
        void queryClient.invalidateQueries({ queryKey: ['provider', 'setup'] });
      }
      // The start-up data says how far this provider has come: the home went on asking for a set-up
      // that was done.
      for (const stale of [['bootstrap'], ['provider', 'kyc'], ['provider', 'home']]) {
        void queryClient.invalidateQueries({ queryKey: stale });
      }
      const done = approved ? t.savedApproved : t.saved;
      setNotice({ text: registering ? t.businessRegistered : done, tone: 'success' });
      if (!approved) router.push(`/${locale}/provider/verification?firstRun=1`);
    } catch (error) {
      setNotice({ text: errorText(dict, error), tone: 'error' });
    } finally {
      setBusy(false);
    }
  }

  const words = serviceQuery.trim().toLowerCase().split(/\s+/).filter((w) => w !== '');
  // Chosen services stay listed whatever the search, so a provider never loses one from view.
  const shownServices = categories.filter((c) => {
    if (services.includes(c.id) || words.length === 0) return true;
    const haystack = [
      categoryLabel(dict, categories, c.id),
      categoryDescription(dict, c) ?? '',
      ...Object.values(c.displayNames ?? {}),
      c.id.replace(/_/g, ' '),
    ]
      .join(' ')
      .toLowerCase();
    return words.every((w) => haystack.includes(w));
  });

  return (
    <>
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
        {kind === 'individual' ? (
          <label className="flex flex-col gap-xs">
            <span className={labelClass}>{t.name}</span>
            <input
              data-testid="onboarding-name"
              autoComplete="name"
              value={name}
              maxLength={80}
              onChange={(e) => setName(e.target.value)}
              className={inputClass}
            />
            <span className={mutedText}>{t.nameHint}</span>
          </label>
        ) : null}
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
                  {categoryLabel(dict, categories, c.id)}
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

        <div className="flex flex-col gap-xs">
          <label className="flex flex-col gap-xs">
            <span className={labelClass}>{t.state}</span>
            <select
              data-testid="onboarding-state"
              value={states[0] ?? ''}
              onChange={(e) => setStates(e.target.value ? [e.target.value] : [])}
              className={inputClass}
            >
              <option value="">{t.stateHint}</option>
              {areas.map((area) => (
                <option key={area.code} value={area.code}>
                  {area.name}
                </option>
              ))}
            </select>
          </label>
          {/* Older versions of the app took several; the list above holds one. */}
          {states.length > 1 ? (
            <p data-testid="onboarding-states" className={mutedText}>
              {fill(t.statesSaved, {
                states: states.map((code) => areas.find((area) => area.code === code)?.name ?? code).join(', '),
              })}
            </p>
          ) : null}
        </div>

        {approved ? (
          <div className="flex flex-col gap-xs" data-testid="onboarding-vehicle-fixed">
            <span className={labelClass}>{t.vehicle}</span>
            <span className="text-body-large text-ink-primary dark:text-ink-dark-primary">
              {vehicle ? t.vehicleTypes[vehicle] : t.vehicleNone}
            </span>
            <p className={mutedText}>{t.vehicleFixed}</p>
          </div>
        ) : (
          <label className="flex flex-col gap-xs">
            <span className={labelClass}>{t.vehicle}</span>
            <select value={vehicle} onChange={(e) => setVehicle(e.target.value as VehicleType | '')} className={inputClass}>
              {/* A saved vehicle can be changed and not taken away: "On foot" says the same. */}
              {profile.vehicleType ? null : <option value="">{t.vehicleNone}</option>}
              {VEHICLES.map((v) => (
                <option key={v} value={v}>
                  {t.vehicleTypes[v]}
                </option>
              ))}
            </select>
          </label>
        )}

        <div>
          <button
            type="button"
            data-testid="onboarding-save"
            disabled={
              busy ||
              services.length === 0 ||
              states.length === 0 ||
              (kind === 'individual' && name.trim() === '') ||
              (registering && !businessFieldsComplete(business))
            }
            onClick={() => void save()}
            className={btnPrimary}
          >
            {approved ? t.saveApproved : t.save}
          </button>
        </div>
        <Notice text={notice?.text} tone={notice?.tone} />
        {approved ? null : <p className={mutedText}>{dict.provider.lockedBody}</p>}
      </section>
    </>
  );
}
