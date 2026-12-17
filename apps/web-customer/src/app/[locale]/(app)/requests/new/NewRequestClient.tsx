'use client';

import { useEffect, useRef, useState, type ChangeEvent } from 'react';
import Link from 'next/link';
import { useRouter } from 'next/navigation';
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import { isUploadableImage, prepareImageForUpload } from '@/lib/imageUpload';
import {
  bootstrapRepository,
  catalogRepository,
  isAppError,
  mediaUploadRepository,
  organizationRepository,
  placesRepository,
  requestRepository,
} from '@/lib/repositories';
import type { CreateRequestInput, GeoPoint, Urgency } from '@/mocks/types';
import { MoneyField } from '@/components/MoneyField';
import { MoneyText } from '@/components/MoneyText';
import { StateBlock } from '@/components/StateBlock';
import { categoryDescription, categoryLabel, errorText } from '../_shared';
import { PickupMap } from '@/components/PickupMap';
import {
  BusinessFields,
  businessFieldsComplete,
  emptyBusinessFields,
  toRegisterBusinessInput,
  type BusinessFieldValues,
} from '@/components/BusinessFields';

const URGENCY_LEVELS: Urgency[] = ['flexible', 'standard', 'urgent', 'emergency'];

/**
 * A photo on its way to `request-media/<customer id>/<file>`, the folder the bucket's policy
 * gives the customer. Only an uploaded photo's path goes to create_request, which records each
 * as a request_media row the provider on the job can read.
 */
interface PhotoUpload {
  id: number;
  name: string;
  file: File;
  status: 'uploading' | 'uploaded' | 'failed';
  path?: string;
  error?: string;
  /** False when the file itself is refused (not a photo, too large): trying again cannot help. */
  retryable: boolean;
}

/**
 * One idempotency key per user intent (M3.14): the key survives retries of
 * the same intent and is regenerated when the inputs change or the intent
 * succeeds.
 */
function useIntentKey() {
  const ref = useRef<{ key: string; fingerprint: string } | null>(null);
  return {
    keyFor(fingerprint: string): string {
      if (!ref.current || ref.current.fingerprint !== fingerprint) {
        ref.current = { key: newIdempotencyKey(), fingerprint };
      }
      return ref.current.key;
    },
    reset() {
      ref.current = null;
    },
  };
}

const inputClasses =
  'rounded-md border border-outline bg-surface-raised px-md py-sm text-body-large text-ink-primary outline-none transition-colors duration-normal ease-standard focus:border-brand-primary placeholder:text-ink-secondary dark:border-outline-dark dark:bg-surface-dark-raised dark:text-ink-dark-primary dark:placeholder:text-ink-dark-secondary';

const labelClasses = 'text-label-large text-ink-primary dark:text-ink-dark-primary';

export function NewRequestClient({ locale, dict }: { locale: Locale; dict: Dictionary }) {
  const router = useRouter();
  const queryClient = useQueryClient();

  // Ordering for a business (2026-12-10): the request is created as today,
  // then set_request_business_details names the business before publishing.
  const [accountType, setAccountType] = useState<'individual' | 'business'>('individual');
  const isBusiness = accountType === 'business';
  const businessQuery = useQuery({
    queryKey: ['business', 'accounts'],
    queryFn: () => organizationRepository.getMyBusinessAccounts(),
    enabled: isBusiness,
  });
  const [organizationId, setOrganizationId] = useState('');
  useEffect(() => {
    const rows = businessQuery.data;
    if (!rows || organizationId !== '') return;
    const usable = rows.filter((r) => !r.suspended);
    if (usable.length > 0) setOrganizationId(usable[0].organizationId);
  }, [businessQuery.data, organizationId]);
  const selectedBusiness = businessQuery.data?.find((r) => r.organizationId === organizationId);
  const [poReference, setPoReference] = useState('');
  const [costCenter, setCostCenter] = useState('');
  const [onsiteName, setOnsiteName] = useState('');
  const [onsitePhone, setOnsitePhone] = useState('');
  const [invoiceRequired, setInvoiceRequired] = useState(false);
  const [businessFields, setBusinessFields] = useState<BusinessFieldValues>(emptyBusinessFields);
  const registerIntent = useIntentKey();
  const register = useMutation({
    mutationFn: () => {
      const input = toRegisterBusinessInput(businessFields, 'customer');
      return organizationRepository.registerBusiness(input, registerIntent.keyFor(JSON.stringify(input)));
    },
    onSuccess: async (id) => {
      registerIntent.reset();
      setOrganizationId(id);
      await queryClient.invalidateQueries({ queryKey: ['business', 'accounts'] });
    },
  });

  const categoriesQuery = useQuery({
    queryKey: ['catalog', 'categories'],
    queryFn: () => catalogRepository.getCategories(),
  });
  // Bootstrap carries the country pack (currency) and syncs the server clock.
  const bootstrapQuery = useQuery({
    queryKey: ['bootstrap'],
    queryFn: () => bootstrapRepository.getBootstrap(),
  });
  const currency = bootstrapQuery.data?.countryPack.currencyCode ?? 'NGN';

  const [categoryId, setCategoryId] = useState('');
  const [serviceQuery, setServiceQuery] = useState('');
  // A custom service is posted with the customer's own words for it (2 to 80
  // characters, requests_custom_category_label), as on the app's form.
  const [customLabel, setCustomLabel] = useState('');
  const isCustom = categoryId === 'custom';
  const [description, setDescription] = useState('');
  const [pickupLabel, setPickupLabel] = useState('');
  // Where the pickup is on the map: matching finds the nearest providers to
  // this point, and without it a request reaches nobody (ADR-0022).
  const [pickupPoint, setPickupPoint] = useState<GeoPoint | undefined>();
  // The text the home address or "Use my location" last put in the pickup
  // field: filled again only while it still says that, so typing is never lost.
  const autoPickupLabel = useRef<string | undefined>(undefined);
  const fillPickupLabel = (label: string) => {
    setPickupLabel((current) => {
      if (current.trim() !== '' && current.trim() !== autoPickupLabel.current) return current;
      autoPickupLabel.current = label;
      return label;
    });
  };
  // The saved home address is the default pickup (2026-12-01), applied once
  // while nothing has been set by hand: a typed address with the home's
  // coordinates would send the request to the wrong place, because matching
  // uses the point. Mirrors _applyHome in create_request_page.dart.
  // A pickup already named (Ask Suskii's, handed to the form) keeps its name
  // and starts its pin at home: without that the map sat on its default centre.
  const homeQuery = useQuery({ queryKey: ['homePlace'], queryFn: () => placesRepository.getHomePlace() });
  useEffect(() => {
    const home = homeQuery.data;
    if (!home || pickupPoint !== undefined) return;
    setPickupPoint(home.point);
    if (pickupLabel.trim() === '') fillPickupLabel(home.label);
    // Only when the saved address arrives, read against what the form holds then.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [homeQuery.data]);
  const [landmark, setLandmark] = useState('');
  const [destinationLabel, setDestinationLabel] = useState('');
  const [urgency, setUrgency] = useState<Urgency>('standard');
  // A service chosen on the home page arrives as ?service=<key> and starts
  // selected; Ask Suskii's "Open the form" card also sends what it gathered
  // (custom service label, description, pickup, landmark, destination,
  // urgency). Never money.
  useEffect(() => {
    const q = new URLSearchParams(window.location.search);
    const preset = q.get('service');
    if (preset) setCategoryId(preset);
    const text = (key: string) => q.get(key)?.trim() ?? '';
    if (text('description')) setDescription(text('description'));
    if (text('customLabel')) setCustomLabel(text('customLabel').slice(0, 80));
    if (text('pickup')) setPickupLabel(text('pickup'));
    if (text('landmark')) setLandmark(text('landmark'));
    if (text('destination')) setDestinationLabel(text('destination'));
    const u = q.get('urgency');
    if (u && (URGENCY_LEVELS as string[]).includes(u)) setUrgency(u as Urgency);
  }, []);
  const [scheduleMode, setScheduleMode] = useState<'now' | 'later'>('now');
  const [scheduledAt, setScheduledAt] = useState('');
  const [preferredPriceMinor, setPreferredPriceMinor] = useState<number | null>(null);
  const [itemFloatMinor, setItemFloatMinor] = useState<number | null>(null);
  const [declaredValueMinor, setDeclaredValueMinor] = useState<number | null>(null);
  const [photos, setPhotos] = useState<PhotoUpload[]>([]);
  const photoIds = useRef(0);
  const [verificationRequired, setVerificationRequired] = useState(false);

  // Rounded to ~100 m so dragging the map does not refetch on every frame.
  const nearKey = pickupPoint
    ? [Math.round(pickupPoint.latitude * 1000) / 1000, Math.round(pickupPoint.longitude * 1000) / 1000]
    : null;
  const nearbyQuery = useQuery({
    queryKey: ['catalog', 'nearby', nearKey?.[0], nearKey?.[1], categoryId],
    queryFn: () =>
      catalogRepository.getNearbyProviders({
        at: { latitude: nearKey![0], longitude: nearKey![1] },
        categoryId: categoryId === '' || categoryId === 'custom' ? undefined : categoryId,
      }),
    enabled: nearKey !== null,
  });

  const priceBandQuery = useQuery({
    queryKey: ['catalog', 'priceBand', categoryId],
    queryFn: () => catalogRepository.getPriceBand({ categoryId }),
    enabled: categoryId !== '',
  });

  const draftIntent = useIntentKey();
  const publishIntent = useIntentKey();
  // A key names one operation on the server, so the publish step keeps its own: a retry after
  // a failed publish replays the create (same draft) and publishes under a stable key.
  const publishStepIntent = useIntentKey();

  const buildInput = (): CreateRequestInput => ({
    categoryId,
    isCustomCategory: isCustom ? true : undefined,
    customCategoryLabel: isCustom ? customLabel.trim() : undefined,
    description: description.trim(),
    pickup: {
      label: pickupLabel.trim(),
      point: pickupPoint,
      landmarkNote: landmark.trim() === '' ? undefined : landmark.trim(),
    },
    destination:
      destinationLabel.trim() === '' ? undefined : { label: destinationLabel.trim() },
    urgency,
    scheduledAt:
      scheduleMode === 'later' && scheduledAt !== '' ? new Date(scheduledAt) : undefined,
    preferredPrice:
      preferredPriceMinor === null
        ? undefined
        : { amountMinor: preferredPriceMinor, currency },
    itemFloat:
      itemFloatMinor === null ? undefined : { amountMinor: itemFloatMinor, currency },
    declaredValue:
      declaredValueMinor === null
        ? undefined
        : { amountMinor: declaredValueMinor, currency },
    mediaPaths: photos.flatMap((p) => (p.status === 'uploaded' && p.path ? [p.path] : [])),
  });

  const fingerprint = () => JSON.stringify(buildInput());

  const businessDetails = () => ({
    organizationId,
    poReference,
    costCenter,
    onsiteContactName: onsiteName,
    onsiteContactPhone: onsitePhone,
    invoiceRequired,
  });
  const draftBusinessIntent = useIntentKey();
  const publishBusinessIntent = useIntentKey();
  /** Names the business on a draft; a personal request skips the step. */
  const attachBusiness = async (requestId: string, intent: ReturnType<typeof useIntentKey>) => {
    if (!isBusiness) return;
    const details = businessDetails();
    await requestRepository.setRequestBusinessDetails(
      { requestId, ...details },
      intent.keyFor(JSON.stringify({ requestId, ...details })),
    );
  };

  const saveDraft = useMutation({
    mutationFn: async () => {
      const draft = await requestRepository.createRequest(
        buildInput(),
        draftIntent.keyFor(fingerprint()),
      );
      await attachBusiness(draft.id, draftBusinessIntent);
      return draft;
    },
    onSuccess: (draft) => {
      draftIntent.reset();
      draftBusinessIntent.reset();
      router.push(`/${locale}/requests/${draft.id}`);
    },
  });

  const publish = useMutation({
    mutationFn: async () => {
      setVerificationRequired(false);
      // One intent = create the draft, then publish it, each under its own key.
      const fp = fingerprint();
      const draft = await requestRepository.createRequest(buildInput(), publishIntent.keyFor(fp));
      await attachBusiness(draft.id, publishBusinessIntent);
      return requestRepository.publishRequest(draft.id, publishStepIntent.keyFor(fp));
    },
    onSuccess: (published) => {
      publishIntent.reset();
      publishBusinessIntent.reset();
      publishStepIntent.reset();
      router.push(`/${locale}/requests/${published.id}`);
    },
    onError: (error) => {
      if (isAppError(error, 'ERR_VERIFICATION_REQUIRED')) {
        setVerificationRequired(true);
      }
    },
  });

  const photosUploading = photos.filter((p) => p.status === 'uploading').length;
  const photosFailed = photos.some((p) => p.status === 'failed');
  const photosDone = photos.filter((p) => p.status === 'uploaded').length;

  const canSubmit =
    photosUploading === 0 &&
    !photosFailed &&
    categoryId !== '' &&
    (!isCustom || customLabel.trim().length >= 2) &&
    description.trim() !== '' &&
    pickupLabel.trim() !== '' &&
    pickupPoint !== undefined &&
    (!isBusiness || (selectedBusiness !== undefined && !selectedBusiness.suspended));
  const busy = saveDraft.isPending || publish.isPending;
  const actionError = saveDraft.error ?? publish.error;
  const band = priceBandQuery.data;

  const updatePhoto = (id: number, patch: Partial<PhotoUpload>) =>
    setPhotos((prev) => prev.map((p) => (p.id === id ? { ...p, ...patch } : p)));

  const uploadPhoto = async (id: number, file: File) => {
    updatePhoto(id, { status: 'uploading', error: undefined });
    try {
      const path = await mediaUploadRepository.upload({ bucket: 'request-media', file });
      updatePhoto(id, { status: 'uploaded', path });
    } catch (error) {
      updatePhoto(id, { status: 'failed', error: errorText(dict, error), retryable: true });
    }
  };

  // Each photo starts uploading as soon as it is picked: re-encoded first (no location or other
  // metadata reaches storage, and a phone photo shrinks well under the bucket's 10 MB), then sent.
  const onPhotos = async (e: ChangeEvent<HTMLInputElement>) => {
    const picked = Array.from(e.target.files ?? []);
    e.target.value = '';
    for (const original of picked) {
      photoIds.current += 1;
      const id = photoIds.current;
      setPhotos((prev) => [
        ...prev,
        { id, name: original.name, file: original, status: 'uploading', retryable: true },
      ]);
      const file = await prepareImageForUpload(original);
      if (!isUploadableImage(file)) {
        updatePhoto(id, { file, status: 'failed', error: dict.newRequest.photoType, retryable: false });
        continue;
      }
      updatePhoto(id, { file });
      void uploadPhoto(id, file);
    }
  };

  if (categoriesQuery.isPending || bootstrapQuery.isPending) {
    return (
      <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
        <StateBlock variant="loading" />
      </div>
    );
  }
  if (categoriesQuery.isError || bootstrapQuery.isError) {
    return (
      <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
        <StateBlock
          variant="error"
          errorMessage={errorText(dict, categoriesQuery.error ?? bootstrapQuery.error)}
          retryLabel={dict.common.retry}
          onRetry={() => {
            void categoriesQuery.refetch();
            void bootstrapQuery.refetch();
          }}
        />
      </div>
    );
  }

  const categories = categoriesQuery.data;
  const words = serviceQuery.trim().toLowerCase().split(/\s+/).filter((w) => w !== '');
  // The chosen service stays listed whatever the search, so the dropdown never loses it.
  const shownServices = categories.filter((c) => {
    if (c.id === categoryId || words.length === 0) return true;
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
  const selectedService = categories.find((c) => c.id === categoryId);

  return (
    <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
      <h1 className="text-headline-medium text-ink-primary dark:text-ink-dark-primary">
        {dict.newRequest.title}
      </h1>

      <form
        className="mt-xxl flex flex-col gap-xl"
        onSubmit={(e) => {
          e.preventDefault();
          if (canSubmit && !busy) publish.mutate();
        }}
      >
        <fieldset className="flex flex-col gap-xs" data-testid="new-request-account-type">
          <legend className={labelClasses}>{dict.newRequest.accountType}</legend>
          <div className="flex flex-wrap gap-sm">
            {(['individual', 'business'] as const).map((type) => (
              <button
                key={type}
                type="button"
                data-testid={`new-request-account-${type}`}
                onClick={() => setAccountType(type)}
                aria-pressed={accountType === type}
                className={`rounded-pill px-lg py-sm text-label-large transition-colors duration-normal ease-standard ${
                  accountType === type
                    ? 'bg-brand-primary text-brand-on-primary'
                    : 'border border-outline text-ink-primary hover:bg-surface-muted dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted'
                }`}
              >
                {type === 'individual' ? dict.newRequest.accountIndividual : dict.newRequest.accountBusiness}
              </button>
            ))}
          </div>
        </fieldset>

        {isBusiness ? (
          <section
            data-testid="new-request-business"
            className="flex flex-col gap-md rounded-md border border-outline p-lg dark:border-outline-dark"
          >
            {businessQuery.isPending ? (
              <StateBlock variant="loading" />
            ) : businessQuery.isError ? (
              <p role="alert" className="text-body-medium text-error dark:text-error-dark">
                {errorText(dict, businessQuery.error)}
              </p>
            ) : businessQuery.data.length === 0 ? (
              <div className="flex flex-col gap-md" data-testid="new-request-register-business">
                <div>
                  <h2 className="text-title-medium text-ink-primary dark:text-ink-dark-primary">
                    {dict.newRequest.registerTitle}
                  </h2>
                  <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                    {dict.newRequest.registerBody}
                  </p>
                </div>
                <BusinessFields
                  dict={dict}
                  value={businessFields}
                  onChange={setBusinessFields}
                  inputClassName={inputClasses}
                  labelClassName={labelClasses}
                  idPrefix="new-request-business"
                />
                {register.error ? (
                  <p role="alert" className="text-body-medium text-error dark:text-error-dark">
                    {errorText(dict, register.error)}
                  </p>
                ) : null}
                <button
                  type="button"
                  data-testid="new-request-register-save"
                  disabled={!businessFieldsComplete(businessFields) || register.isPending}
                  onClick={() => register.mutate()}
                  className="w-fit rounded-md bg-brand-primary px-lg py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50"
                >
                  {dict.newRequest.registerSave}
                </button>
              </div>
            ) : (
              <>
                <div className="flex flex-col gap-xs">
                  <label htmlFor="business-org" className={labelClasses}>
                    {dict.newRequest.businessPick}
                  </label>
                  <select
                    id="business-org"
                    data-testid="new-request-business-org"
                    value={organizationId}
                    onChange={(e) => setOrganizationId(e.target.value)}
                    className={inputClasses}
                  >
                    {businessQuery.data.map((b) => (
                      <option key={b.organizationId} value={b.organizationId} disabled={b.suspended}>
                        {b.legalName}
                        {b.suspended ? ` ${dict.newRequest.businessSuspended}` : ''}
                      </option>
                    ))}
                  </select>
                  {selectedBusiness ? (
                    <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                      {dict.businessForm.status[selectedBusiness.verificationStatus]}
                    </p>
                  ) : null}
                </div>
                <div className="grid gap-md sm:grid-cols-2">
                  {(
                    [
                      ['po', dict.newRequest.poReference, poReference, setPoReference, 60, 'text'],
                      ['cost-centre', dict.newRequest.costCenter, costCenter, setCostCenter, 60, 'text'],
                      ['onsite-name', dict.newRequest.onsiteName, onsiteName, setOnsiteName, 80, 'text'],
                      ['onsite-phone', dict.newRequest.onsitePhone, onsitePhone, setOnsitePhone, 20, 'tel'],
                    ] as const
                  ).map(([id, label, value, set, max, type]) => (
                    <label key={id} className="flex flex-col gap-xs">
                      <span className={labelClasses}>{label}</span>
                      <input
                        data-testid={`new-request-business-${id}`}
                        type={type}
                        value={value}
                        maxLength={max}
                        onChange={(e) => set(e.target.value)}
                        className={inputClasses}
                      />
                    </label>
                  ))}
                </div>
                <label className="flex items-center gap-sm text-body-medium text-ink-primary dark:text-ink-dark-primary">
                  <input
                    type="checkbox"
                    data-testid="new-request-business-invoice"
                    checked={invoiceRequired}
                    onChange={(e) => setInvoiceRequired(e.target.checked)}
                  />
                  {dict.newRequest.invoiceRequired}
                </label>
              </>
            )}
          </section>
        ) : null}

        {/* One searchable list of every service (2026-11-03), as the app's picker: the search
            narrows the dropdown, and the chosen service shows its description. */}
        <div className="flex flex-col gap-xs" data-testid="service-picker">
          <label htmlFor="category" className={labelClasses}>
            {dict.servicePicker.heading}
          </label>
          <input
            id="service-search"
            type="search"
            aria-label={dict.servicePicker.search}
            placeholder={dict.servicePicker.search}
            value={serviceQuery}
            onChange={(e) => setServiceQuery(e.target.value)}
            className={inputClasses}
          />
          <select
            id="category"
            value={categoryId}
            onChange={(e) => setCategoryId(e.target.value)}
            className={inputClasses}
          >
            <option value="" disabled>
              {shownServices.length === 0 ? dict.servicePicker.empty : dict.servicePicker.placeholder}
            </option>
            {shownServices.map((c) => (
              <option key={c.id} value={c.id}>
                {categoryLabel(dict, categories, c.id)}
              </option>
            ))}
          </select>
          {selectedService && categoryDescription(dict, selectedService) ? (
            <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
              {categoryDescription(dict, selectedService)}
            </p>
          ) : null}
        </div>

        {isCustom ? (
          <div className="flex flex-col gap-xs">
            <label htmlFor="custom-label" className={labelClasses}>
              {dict.newRequest.customLabel}
            </label>
            <input
              id="custom-label"
              data-testid="new-request-custom-label"
              value={customLabel}
              maxLength={80}
              onChange={(e) => setCustomLabel(e.target.value)}
              className={inputClasses}
            />
          </div>
        ) : null}

        <div className="flex flex-col gap-xs">
          <label htmlFor="description" className={labelClasses}>
            {dict.newRequest.descriptionLabel}
          </label>
          <textarea
            id="description"
            rows={4}
            value={description}
            onChange={(e) => setDescription(e.target.value)}
            placeholder={dict.newRequest.descriptionHint}
            className={inputClasses}
          />
        </div>

        <div className="flex flex-col gap-xs">
          <label htmlFor="pickup" className={labelClasses}>
            {dict.newRequest.pickupLabel}
          </label>
          <input
            id="pickup"
            type="text"
            value={pickupLabel}
            onChange={(e) => setPickupLabel(e.target.value)}
            placeholder={dict.newRequest.pickupHint}
            className={inputClasses}
          />
        </div>

        <div className="flex flex-col gap-xs">
          <span className={labelClasses}>{dict.map.pickupTitle}</span>
          <PickupMap
            dict={dict}
            point={pickupPoint}
            areas={nearbyQuery.data?.areas ?? []}
            onChange={setPickupPoint}
            onAddress={fillPickupLabel}
            startFromLastKnown={homeQuery.isSuccess && homeQuery.data == null}
          />
          {nearbyQuery.data ? (
            <p data-testid="create-nearby" className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
              {nearbyQuery.data.total === 0
                ? dict.map.nearbyNone
                : (nearbyQuery.data.total === 1 ? dict.map.nearbyOne : dict.map.nearbyMany).replace(
                    '{count}',
                    String(nearbyQuery.data.total),
                  )}
            </p>
          ) : null}
        </div>

        <div className="flex flex-col gap-xs">
          <label htmlFor="landmark" className={labelClasses}>
            {dict.newRequest.landmarkLabel}
          </label>
          <input
            id="landmark"
            type="text"
            value={landmark}
            onChange={(e) => setLandmark(e.target.value)}
            className={inputClasses}
          />
        </div>

        <div className="flex flex-col gap-xs">
          <label htmlFor="destination" className={labelClasses}>
            {dict.newRequest.destinationLabel}
          </label>
          <input
            id="destination"
            type="text"
            value={destinationLabel}
            onChange={(e) => setDestinationLabel(e.target.value)}
            className={inputClasses}
          />
        </div>

        <fieldset className="flex flex-col gap-xs">
          <legend className={labelClasses}>{dict.newRequest.urgencyLabel}</legend>
          <div className="flex flex-wrap gap-sm">
            {URGENCY_LEVELS.map((level) => (
              <button
                key={level}
                type="button"
                onClick={() => setUrgency(level)}
                aria-pressed={urgency === level}
                className={`rounded-pill px-lg py-sm text-label-large transition-colors duration-normal ease-standard ${
                  urgency === level
                    ? 'bg-brand-primary text-brand-on-primary'
                    : 'border border-outline text-ink-primary hover:bg-surface-muted dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted'
                }`}
              >
                {dict.newRequest.urgencyLevels[level]}
              </button>
            ))}
          </div>
        </fieldset>

        <fieldset className="flex flex-col gap-xs">
          <legend className={labelClasses}>{dict.newRequest.scheduleLabel}</legend>
          <div className="flex flex-wrap gap-sm">
            {(['now', 'later'] as const).map((mode) => (
              <button
                key={mode}
                type="button"
                onClick={() => setScheduleMode(mode)}
                aria-pressed={scheduleMode === mode}
                className={`rounded-pill px-lg py-sm text-label-large transition-colors duration-normal ease-standard ${
                  scheduleMode === mode
                    ? 'bg-brand-primary text-brand-on-primary'
                    : 'border border-outline text-ink-primary hover:bg-surface-muted dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted'
                }`}
              >
                {mode === 'now' ? dict.newRequest.scheduleNow : dict.newRequest.scheduleLater}
              </button>
            ))}
          </div>
          {scheduleMode === 'later' ? (
            <input
              type="datetime-local"
              value={scheduledAt}
              onChange={(e) => setScheduledAt(e.target.value)}
              className={`${inputClasses} mt-sm`}
            />
          ) : null}
        </fieldset>

        <div className="flex flex-col gap-xs">
          <MoneyField
            label={dict.newRequest.preferredPriceLabel}
            currency={currency}
            valueMinor={preferredPriceMinor}
            onChange={setPreferredPriceMinor}
          />
          {band ? (
            <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
              {band.basis === 'history'
                ? dict.newRequest.priceBand.sampledHint
                : dict.newRequest.priceBand.typicalHint}
              {': '}
              <MoneyText
                amountMinor={band.p25.amountMinor}
                currency={band.p25.currency}
              />
              {' to '}
              <MoneyText
                amountMinor={band.p75.amountMinor}
                currency={band.p75.currency}
              />
            </p>
          ) : null}
        </div>

        <MoneyField
          label={dict.newRequest.itemFloatLabel}
          currency={currency}
          valueMinor={itemFloatMinor}
          onChange={setItemFloatMinor}
          hint={dict.newRequest.itemFloatHint}
        />

        <MoneyField
          label={dict.newRequest.declaredValueLabel}
          currency={currency}
          valueMinor={declaredValueMinor}
          onChange={setDeclaredValueMinor}
        />

        <div className="flex flex-col gap-xs">
          <span className={labelClasses}>{dict.requests.detail.photos}</span>
          {photos.length > 0 ? (
            <ul className="flex flex-col gap-xs" data-testid="new-request-photos">
              {photos.map((photo) => (
                <li
                  key={photo.id}
                  data-testid={`new-request-photo-${photo.status}`}
                  className="flex flex-wrap items-center gap-sm rounded-md border border-outline px-md py-xs text-body-small text-ink-primary dark:border-outline-dark dark:text-ink-dark-primary"
                >
                  <span className="min-w-0 max-w-[16rem] truncate">{photo.name}</span>
                  <span
                    role={photo.status === 'failed' ? 'alert' : undefined}
                    className={
                      photo.status === 'failed'
                        ? 'text-error dark:text-error-dark'
                        : photo.status === 'uploaded'
                          ? 'text-success dark:text-success-dark'
                          : 'text-ink-secondary dark:text-ink-dark-secondary'
                    }
                  >
                    {photo.status === 'uploading'
                      ? dict.newRequest.photoUploading
                      : photo.status === 'uploaded'
                        ? dict.newRequest.photoUploaded
                        : photo.error
                          ? `${dict.newRequest.photoFailed}: ${photo.error}`
                          : dict.newRequest.photoFailed}
                  </span>
                  {photo.status === 'failed' && photo.retryable ? (
                    <button
                      type="button"
                      onClick={() => void uploadPhoto(photo.id, photo.file)}
                      className="text-label-medium text-brand-primary hover:underline dark:text-brand-secondary"
                    >
                      {dict.newRequest.photoRetry}
                    </button>
                  ) : null}
                  <button
                    type="button"
                    aria-label={dict.newRequest.photoRemove}
                    onClick={() => setPhotos((prev) => prev.filter((p) => p.id !== photo.id))}
                    className="ml-auto text-ink-secondary transition-colors duration-normal ease-standard hover:text-ink-primary dark:text-ink-dark-secondary dark:hover:text-ink-dark-primary"
                  >
                    ✕
                  </button>
                </li>
              ))}
            </ul>
          ) : null}
          {photosUploading > 0 ? (
            <p role="status" className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
              {dict.newRequest.photosProgress
                .replace('{done}', String(photosDone))
                .replace('{total}', String(photos.length))}
            </p>
          ) : null}
          <label className="w-fit cursor-pointer rounded-md border border-outline px-md py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted">
            {dict.newRequest.photosAdd}
            <input
              type="file"
              multiple
              accept="image/*"
              className="hidden"
              data-testid="new-request-photo-input"
              onChange={(e) => void onPhotos(e)}
            />
          </label>
          {photosUploading > 0 ? (
            <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
              {dict.newRequest.photosWait}
            </p>
          ) : photosFailed ? (
            <p className="text-body-small text-error dark:text-error-dark">{dict.newRequest.photosFix}</p>
          ) : null}
        </div>

        {verificationRequired ? (
          <div className="rounded-md border border-warning bg-warning/10 p-lg dark:border-warning-dark dark:bg-warning-dark/20">
            <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
              {dict.newRequest.verificationRequiredNotice}
            </p>
            <Link
              href={`/${locale}/verify`}
              className="mt-sm inline-block rounded-md bg-brand-primary px-lg py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong"
            >
              {dict.verify.title}
            </Link>
          </div>
        ) : null}

        {actionError && !verificationRequired ? (
          <p role="alert" className="text-body-medium text-error dark:text-error-dark">
            {errorText(dict, actionError)}
          </p>
        ) : null}

        <div className="flex flex-wrap gap-md">
          <button
            type="button"
            disabled={!canSubmit || busy}
            onClick={() => saveDraft.mutate()}
            className="rounded-md border border-outline px-xl py-md text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted disabled:opacity-50 dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted"
          >
            {dict.newRequest.saveDraft}
          </button>
          <button
            type="submit"
            disabled={!canSubmit || busy}
            className="rounded-md bg-brand-primary px-xl py-md text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50"
          >
            {dict.newRequest.publish}
          </button>
        </div>
      </form>
    </div>
  );
}
