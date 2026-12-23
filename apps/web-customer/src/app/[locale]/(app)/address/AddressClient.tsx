'use client';

// The home address, right after sign in and from settings (owner briefs
// 2026-12-01 and 2026-12-22). The page opens on the map: the pin goes where the
// person says, by searching for the address, by their own position or by moving
// the map, and the address there is theirs to correct before it is saved.
// Nothing here gates the site: "Not now" leads on, to the page the person signed
// in from, or home.
// Mirrors apps/mobile/lib/features/onboarding/address_setup_page.dart.

import { useEffect, useRef, useState } from 'react';
import { useRouter } from 'next/navigation';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { markAddressPromptSeen } from '@/lib/addressLookup';
import { newIdempotencyKey } from '@/lib/idempotency';
import { placesRepository } from '@/lib/repositories';
import { signInReturn } from '@/lib/signInReturn';
import { useAddressText } from '@/lib/useAddressText';
import type { GeoPoint } from '@/mocks/types';
import { PickupMap } from '@/components/PickupMap';
import { errorText } from '../requests/_shared';

const btnPrimary =
  'w-full rounded-md bg-brand-primary px-lg py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50';
const muted = 'text-body-medium text-ink-secondary dark:text-ink-dark-secondary';

export function AddressClient({ locale, dict }: { locale: Locale; dict: Dictionary }) {
  const t = dict.address;
  const router = useRouter();
  const queryClient = useQueryClient();
  const home = useQuery({ queryKey: ['homePlace'], queryFn: () => placesRepository.getHomePlace() });
  const [label, setLabel, fillLabel, pin] = useAddressText();
  // Where the pin is, once somebody has put it anywhere: the map's opening view is not a choice,
  // and there is nothing to save until there is one.
  const [point, setPoint] = useState<GeoPoint>();
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState<string>();
  // One key per save intent: kept on failure so a retry replays it, dropped on a change.
  const saveKey = useRef<string | undefined>(undefined);
  const canSave = point !== undefined && label.trim().length >= 2 && !saving && !pin.waiting;

  // An address already saved: start from it.
  useEffect(() => {
    if (home.data && point === undefined) {
      fillLabel(home.data.label, { saved: true });
      setPoint(home.data.point);
    }
    // Only when the saved address first arrives.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [home.data]);

  function fill(found: string, how?: { overTyped: boolean }) {
    fillLabel(found, how);
    saveKey.current = undefined;
  }

  function finish() {
    markAddressPromptSeen();
    router.push(signInReturn(locale) ?? `/${locale}`);
  }

  async function save() {
    if (!canSave) return;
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
      <h1 className="text-headline-small text-ink-primary dark:text-ink-dark-primary">{t.title}</h1>
      <p className={muted}>{t.body}</p>

      <PickupMap
        dict={dict}
        words={dict.map.home}
        showSearch
        point={point}
        onChange={(p) => {
          setPoint(p);
          saveKey.current = undefined;
        }}
        // Searched for by name, so it is the address now, whatever the field said of the last pin.
        onFound={(found) => fill(found, { overTyped: true })}
        onAddress={(found) => fill(found)}
        onWaiting={pin.onWaiting}
        onNoAddress={pin.onNoAddress}
      />
      {point ? (
        <div className="flex flex-col gap-xs">
          <label htmlFor="home-address" className="text-label-large text-ink-primary dark:text-ink-dark-primary">
            {t.fieldLabel}
          </label>
          <input
            id="home-address"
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
          {pin.missing ? (
            <p role="status" className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
              {t.noStreet}
            </p>
          ) : null}
          {/* Every errand from home starts at the pin. */}
          {pin.elsewhere ? (
            <p
              role="status"
              data-testid="pin-notice"
              className="text-body-small text-brand-primary dark:text-brand-secondary"
            >
              {pin.elsewhere.at ? t.pinIsAt.replace('{address}', pin.elsewhere.at) : t.pinCheck}
            </p>
          ) : null}
        </div>
      ) : null}
      {error ? (
        <p role="alert" className="text-body-small text-error dark:text-error-dark">
          {error}
        </p>
      ) : null}
      <button
        type="button"
        data-testid="address-save"
        className={btnPrimary}
        disabled={!canSave}
        onClick={() => void save()}
      >
        {saving ? t.saving : t.save}
      </button>
      <button type="button" data-testid="address-skip" className="text-label-large text-brand-primary hover:underline" onClick={finish}>
        {t.skip}
      </button>
    </div>
  );
}
