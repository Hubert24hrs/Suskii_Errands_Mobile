'use client';

// The home address, right after sign in and from settings (owner brief
// 2026-12-01). The position comes from the browser and the address from
// Google's geocoder through the `geocode` function; the customer always sees it
// and can correct it before it is saved. A location signs nobody in, so nothing
// here gates the site: "Not now" and a refused permission both lead home.
// Mirrors apps/mobile/lib/features/onboarding/address_setup_page.dart.

import { useEffect, useRef, useState } from 'react';
import { useRouter } from 'next/navigation';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { lookUpMyAddress, markAddressPromptSeen } from '@/lib/addressLookup';
import { newIdempotencyKey } from '@/lib/idempotency';
import { placesRepository } from '@/lib/repositories';
import type { GeoPoint } from '@/mocks/types';
import { PickupMap } from '@/components/PickupMap';
import { errorText } from '../requests/_shared';

const btnPrimary =
  'w-full rounded-md bg-brand-primary px-lg py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50';
const btnSecondary =
  'w-full rounded-md border border-outline px-lg py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted disabled:opacity-50 dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted';
const muted = 'text-body-medium text-ink-secondary dark:text-ink-dark-secondary';

export function AddressClient({ locale, dict }: { locale: Locale; dict: Dictionary }) {
  const t = dict.address;
  const router = useRouter();
  const queryClient = useQueryClient();
  const home = useQuery({ queryKey: ['homePlace'], queryFn: () => placesRepository.getHomePlace() });
  const [editing, setEditing] = useState(false);
  const [label, setLabel] = useState('');
  const [point, setPoint] = useState<GeoPoint>();
  const [locating, setLocating] = useState(false);
  const [saving, setSaving] = useState(false);
  const [denied, setDenied] = useState(false);
  const [noStreet, setNoStreet] = useState(false);
  const [error, setError] = useState<string>();
  // One key per save intent: kept on failure so a retry replays it, dropped on a change.
  const saveKey = useRef<string | undefined>(undefined);

  // An address already saved: start from it.
  useEffect(() => {
    if (home.data && !editing) {
      setLabel(home.data.label);
      setPoint(home.data.point);
      setEditing(true);
    }
    // Only when the saved address first arrives.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [home.data]);

  async function locate() {
    setLocating(true);
    setDenied(false);
    setNoStreet(false);
    const lookup = await lookUpMyAddress(locale);
    setLocating(false);
    setEditing(true);
    saveKey.current = undefined;
    if (!lookup.point) {
      setDenied(true);
      return;
    }
    setPoint(lookup.point);
    if (lookup.label) setLabel(lookup.label);
    else setNoStreet(true);
  }

  function finish() {
    markAddressPromptSeen();
    router.push(`/${locale}`);
  }

  async function save() {
    if (!point || label.trim().length < 2 || saving) return;
    setSaving(true);
    setError(undefined);
    saveKey.current ??= newIdempotencyKey();
    try {
      await placesRepository.setHomePlace(label, point, saveKey.current);
      await queryClient.invalidateQueries({ queryKey: ['homePlace'] });
      finish();
    } catch (e) {
      setError(errorText(dict, e));
    } finally {
      setSaving(false);
    }
  }

  return (
    <div className="mx-auto mt-xl flex w-full max-w-lg flex-col gap-md px-lg pb-xxl" data-testid="address-setup">
      <h1 className="text-headline-small text-ink-primary dark:text-ink-dark-primary">
        {editing ? t.confirmTitle : t.title}
      </h1>
      <p className={muted}>{t.body}</p>

      {!editing ? (
        <>
          <button type="button" data-testid="address-allow" className={btnPrimary} disabled={locating} onClick={() => void locate()}>
            {t.allow}
          </button>
          <button type="button" data-testid="address-manual" className={btnSecondary} disabled={locating} onClick={() => setEditing(true)}>
            {t.manual}
          </button>
        </>
      ) : (
        <>
          {denied ? (
            <p role="status" data-testid="address-denied" className="rounded-md border border-outline p-md text-body-medium text-ink-primary dark:border-outline-dark dark:text-ink-dark-primary">
              {t.denied}
            </p>
          ) : null}
          {noStreet ? (
            <p role="status" className="rounded-md border border-outline p-md text-body-medium text-ink-primary dark:border-outline-dark dark:text-ink-dark-primary">
              {t.noStreet}
            </p>
          ) : null}
          <label className="flex flex-col gap-xs">
            <span className="text-label-large text-ink-primary dark:text-ink-dark-primary">{t.fieldLabel}</span>
            <input
              data-testid="address-label"
              className="w-full rounded-md border border-outline bg-surface-raised px-md py-sm text-body-large text-ink-primary outline-none focus:border-brand-primary dark:border-outline-dark dark:bg-surface-dark-raised dark:text-ink-dark-primary"
              value={label}
              maxLength={200}
              placeholder={t.fieldHint}
              onChange={(e) => {
                setLabel(e.target.value);
                saveKey.current = undefined;
              }}
            />
          </label>
          <PickupMap
            dict={dict}
            point={point}
            areas={[]}
            onChange={(p) => {
              setPoint(p);
              saveKey.current = undefined;
            }}
            onAddress={(found) => {
              setLabel((current) => (current.trim() === '' ? found : current));
              setNoStreet(false);
              setDenied(false);
            }}
          />
          {error ? (
            <p role="alert" className="text-body-small text-error dark:text-error-dark">
              {error}
            </p>
          ) : null}
          <button
            type="button"
            data-testid="address-save"
            className={btnPrimary}
            disabled={!point || label.trim().length < 2 || saving}
            onClick={() => void save()}
          >
            {saving ? t.saving : t.save}
          </button>
        </>
      )}
      <button type="button" data-testid="address-skip" className="text-label-large text-brand-primary hover:underline" onClick={finish}>
        {t.skip}
      </button>
    </div>
  );
}
