'use client';

import { useEffect, useState } from 'react';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { errorText } from '@/lib/errorText';
import type { Dictionary } from '@/lib/i18n/en';
import { newIdempotencyKey } from '@/lib/idempotency';
import {
  meetAccessRepository,
  settingsRepository,
  userRepository,
} from '@/lib/repositories';
import type { NotificationPreferences } from '@/mocks/types';
import { ContactPhoneForm } from '@/components/ContactPhoneForm';
import { HomeAddressCard } from '@/components/HomeAddressCard';
import { MeetPlanNote } from '@/components/MeetPlanNote';
import { Modal } from '@/components/Modal';
import { PhoneNumberField, usePhoneNumber } from '@/components/PhoneNumberField';
import { StateBlock } from '@/components/StateBlock';

/** Fallback for dict keys not yet added — renders the key path (reported missing). */
function missingKey(dict: Dictionary, path: string): string {
  const value = path.split('.').reduce<unknown>(
    (acc, part) => (acc && typeof acc === 'object' ? (acc as Record<string, unknown>)[part] : undefined),
    dict,
  );
  return typeof value === 'string' ? value : path;
}

/** Dates in en-NG, the same format on every screen. */
function formatDate(date: Date): string {
  return new Intl.DateTimeFormat('en-NG', { dateStyle: 'long' }).format(date);
}

/** 'HH:MM' → minutes since midnight (quiet hours wire format). Undefined for an emptied field. */
function toMinutes(hhmm: string): number | undefined {
  const [h, m] = hhmm.split(':').map(Number);
  return hhmm === '' ? undefined : h * 60 + m;
}

function toHhmm(minutes: number | undefined): string {
  if (minutes === undefined) return '';
  const h = Math.floor(minutes / 60);
  const m = minutes % 60;
  return `${String(h).padStart(2, '0')}:${String(m).padStart(2, '0')}`;
}

const inputClass =
  'rounded-md border border-outline bg-surface-raised px-md py-sm text-body-large text-ink-primary outline-none transition-colors duration-normal ease-standard focus:border-brand-primary dark:border-outline-dark dark:bg-surface-dark-raised dark:text-ink-dark-primary';

const labelClass = 'text-label-large text-ink-primary dark:text-ink-dark-primary';

const sectionClass =
  'rounded-lg border border-outline bg-surface-raised p-xl dark:border-outline-dark dark:bg-surface-dark-raised';

function Toggle({
  id,
  label,
  checked,
  onChange,
}: {
  id: string;
  label: string;
  checked: boolean;
  onChange: (checked: boolean) => void;
}) {
  return (
    <label
      htmlFor={id}
      className="flex items-center justify-between gap-md text-body-large text-ink-primary dark:text-ink-dark-primary"
    >
      {label}
      <input
        id={id}
        type="checkbox"
        role="switch"
        checked={checked}
        onChange={(e) => onChange(e.target.checked)}
        className="h-5 w-5 accent-brand-primary"
      />
    </label>
  );
}

function NotificationsSection({ dict }: { dict: Dictionary }) {
  const queryClient = useQueryClient();
  const query = useQuery({
    queryKey: ['settings', 'notificationPrefs'],
    queryFn: () => settingsRepository.getNotificationPreferences(),
  });
  const [prefs, setPrefs] = useState<NotificationPreferences | null>(null);
  // Its own state: while somebody picks another time the field is empty, and quiet hours still on.
  const [quietOn, setQuietOn] = useState(false);
  useEffect(() => {
    if (!query.data) return;
    setPrefs(query.data);
    setQuietOn(query.data.quietStartMinutes !== undefined);
  }, [query.data]);

  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  // One key per save intent; reset after success or when the prefs change.
  const [intent, setIntent] = useState<{ key: string; fingerprint: string } | null>(null);

  const quietIncomplete =
    quietOn && (prefs?.quietStartMinutes === undefined || prefs.quietEndMinutes === undefined);
  // Meet's categories, shown only to accounts Meet v5 is on for (as in the app's
  // Meet notification settings). Until set they follow the push setting.
  const meet = useQuery({
    queryKey: ['meetV5', 'state'],
    queryFn: () => meetAccessRepository.getState(),
    retry: false,
  });

  const update = (patch: Partial<NotificationPreferences>) => {
    setPrefs((current) => (current ? { ...current, ...patch } : current));
  };

  const save = async () => {
    if (!prefs) return;
    const fingerprint = JSON.stringify(prefs);
    const current =
      intent && intent.fingerprint === fingerprint
        ? intent
        : { key: newIdempotencyKey(), fingerprint };
    setIntent(current);
    setBusy(true);
    setError(null);
    try {
      await settingsRepository.updateNotificationPreferences(prefs, current.key);
      setIntent(null);
      queryClient.setQueryData(['settings', 'notificationPrefs'], prefs);
    } catch (e) {
      setError(errorText(dict, e));
    } finally {
      setBusy(false);
    }
  };

  return (
    <section className={sectionClass}>
      <h2 className="text-title-large text-ink-primary dark:text-ink-dark-primary">
        {dict.settings.notificationsTitle}
      </h2>
      {!prefs ? (
        query.isError ? (
          <StateBlock
            variant="error"
            errorMessage={errorText(dict, query.error)}
            retryLabel={dict.common.retry}
            onRetry={() => void query.refetch()}
          />
        ) : (
          <div className="mt-lg">
            <StateBlock variant="loading" />
          </div>
        )
      ) : (
        <div className="mt-lg flex flex-col gap-lg">
          <Toggle
            id="prefs-push"
            label={dict.settings.channels.push}
            checked={prefs.push}
            onChange={(push) => update({ push })}
          />
          {/* No Email or SMS switch while nothing sends either (C13); what is stored is kept. */}
          <Toggle
            id="prefs-marketing"
            label={dict.settings.channels.marketing}
            checked={prefs.marketing}
            onChange={(marketing) => update({ marketing })}
          />
          {meet.data?.v5 ? (
            <div className="flex flex-col gap-lg border-t border-outline pt-lg dark:border-outline-dark">
              <span className="text-title-medium text-ink-primary dark:text-ink-dark-primary">
                {dict.meetV5.notificationsTitle}
              </span>
              <Toggle
                id="prefs-meet-social"
                label={dict.meetV5.notifSocial}
                checked={prefs.meetSocial ?? prefs.push}
                onChange={(meetSocial) => update({ meetSocial })}
              />
              <Toggle
                id="prefs-meet-nudges"
                label={dict.meetV5.notifNudges}
                checked={prefs.meetNudges ?? prefs.push}
                onChange={(meetNudges) => update({ meetNudges })}
              />
              <span className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                {dict.meetV5.notifNote}
              </span>
            </div>
          ) : null}

          <div className="flex flex-col gap-sm border-t border-outline pt-lg dark:border-outline-dark">
            <Toggle
              id="prefs-quiet-enabled"
              label={dict.settings.quietHours}
              checked={quietOn}
              onChange={(enabled) => {
                setQuietOn(enabled);
                update(
                  enabled
                    ? { quietStartMinutes: 22 * 60, quietEndMinutes: 7 * 60 }
                    : { quietStartMinutes: undefined, quietEndMinutes: undefined },
                );
              }}
            />
            {!quietOn || quietIncomplete ? (
              <span role="status" className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                {quietOn ? dict.settings.quietBoth : dict.settings.quietOff}
              </span>
            ) : null}
            {quietOn ? (
              <div className="flex flex-wrap items-center gap-lg">
                <label htmlFor="quiet-from" className="flex items-center gap-sm text-body-medium text-ink-primary dark:text-ink-dark-primary">
                  {dict.settings.quietFrom}
                  <input
                    id="quiet-from"
                    type="time"
                    value={toHhmm(prefs.quietStartMinutes)}
                    onChange={(e) => update({ quietStartMinutes: toMinutes(e.target.value) })}
                    className={inputClass}
                  />
                </label>
                <label htmlFor="quiet-to" className="flex items-center gap-sm text-body-medium text-ink-primary dark:text-ink-dark-primary">
                  {dict.settings.quietTo}
                  <input
                    id="quiet-to"
                    type="time"
                    value={toHhmm(prefs.quietEndMinutes)}
                    onChange={(e) => update({ quietEndMinutes: toMinutes(e.target.value) })}
                    className={inputClass}
                  />
                </label>
              </div>
            ) : null}
          </div>

          {error ? (
            <p role="alert" className="text-body-small text-error dark:text-error-dark">
              {error}
            </p>
          ) : null}
          <div>
            <button
              type="button"
              disabled={busy || quietIncomplete}
              onClick={() => void save()}
              className="rounded-md bg-brand-primary px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50"
            >
              {dict.common.save}
            </button>
          </div>
        </div>
      )}
    </section>
  );
}

function TrustedContactsSection({ dict }: { dict: Dictionary }) {
  const queryClient = useQueryClient();
  const query = useQuery({
    queryKey: ['settings', 'trustedContacts'],
    queryFn: () => settingsRepository.getTrustedContacts(),
  });

  const [name, setName] = useState('');
  const phone = usePhoneNumber();
  const [phoneError, setPhoneError] = useState<string>();
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  // One key per add intent; reset after success or when the inputs change.
  const [addIntent, setAddIntent] = useState<{ key: string; fingerprint: string } | null>(null);
  // One key per remove intent, so a failed remove retries with the same key.
  const [removeIntent, setRemoveIntent] = useState<{
    contactId: string;
    key: string;
  } | null>(null);

  const contacts = query.data ?? [];

  const add = async () => {
    const { e164 } = phone;
    if (e164 === null) {
      setPhoneError(dict.contactPhone.invalid);
      return;
    }
    const fingerprint = `${name}|${e164}`;
    const current =
      addIntent && addIntent.fingerprint === fingerprint
        ? addIntent
        : { key: newIdempotencyKey(), fingerprint };
    setAddIntent(current);
    setBusy(true);
    setError(null);
    try {
      await settingsRepository.addTrustedContact({
        name: name.trim(),
        phoneE164: e164,
        idempotencyKey: current.key,
      });
      setAddIntent(null);
      setName('');
      phone.setNumber('');
      await queryClient.invalidateQueries({ queryKey: ['settings', 'trustedContacts'] });
    } catch (e) {
      setError(errorText(dict, e));
    } finally {
      setBusy(false);
    }
  };

  const remove = async (contactId: string) => {
    const current =
      removeIntent && removeIntent.contactId === contactId
        ? removeIntent
        : { contactId, key: newIdempotencyKey() };
    setRemoveIntent(current);
    setError(null);
    try {
      await settingsRepository.removeTrustedContact(contactId, current.key);
      setRemoveIntent(null);
      await queryClient.invalidateQueries({ queryKey: ['settings', 'trustedContacts'] });
    } catch (e) {
      setError(errorText(dict, e));
    }
  };

  return (
    <section className={sectionClass}>
      <h2 className="text-title-large text-ink-primary dark:text-ink-dark-primary">
        {dict.settings.trustedContactsTitle}
      </h2>
      {/* Above the list and outside its states: a customer who already saved contacts must
          read this too, not only one whose list is empty. */}
      <p
        data-testid="trusted-contacts-note"
        className="mt-sm text-body-medium text-ink-secondary dark:text-ink-dark-secondary"
      >
        {dict.settings.trustedContactsNote}
      </p>
      {query.isPending ? (
        <div className="mt-lg">
          <StateBlock variant="loading" />
        </div>
      ) : query.isLoadingError ? (
        <StateBlock
          variant="error"
          errorMessage={errorText(dict, query.error)}
          retryLabel={dict.common.retry}
          onRetry={() => void query.refetch()}
        />
      ) : (
        <div className="mt-lg flex flex-col gap-lg">
          {contacts.length === 0 ? (
            <p className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
              {dict.settings.trustedContactsEmpty}
            </p>
          ) : (
            <ul className="flex flex-col gap-md">
              {contacts.map((contact) => (
                <li
                  key={contact.id}
                  className="flex flex-wrap items-center justify-between gap-md rounded-md border border-outline px-lg py-md dark:border-outline-dark"
                >
                  <div>
                    <p className="text-body-large text-ink-primary dark:text-ink-dark-primary">
                      {contact.name}
                    </p>
                    <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                      {contact.phoneE164}
                    </p>
                  </div>
                  <button
                    type="button"
                    onClick={() => void remove(contact.id)}
                    aria-label={missingKey(dict, 'common.remove')}
                    className="rounded-md border border-outline px-lg py-sm text-label-large text-error transition-colors duration-normal ease-standard hover:bg-surface-muted dark:border-outline-dark dark:text-error-dark dark:hover:bg-surface-dark-muted"
                  >
                    {missingKey(dict, 'common.remove')}
                  </button>
                </li>
              ))}
            </ul>
          )}

          <div className="flex flex-col gap-md border-t border-outline pt-lg dark:border-outline-dark">
            <div className="flex flex-col gap-xs">
              <label htmlFor="contact-name" className={labelClass}>
                {dict.settings.contactName}
              </label>
              <input
                id="contact-name"
                type="text"
                maxLength={80}
                value={name}
                onChange={(e) => setName(e.target.value)}
                className={inputClass}
              />
            </div>
            <PhoneNumberField
              dict={dict}
              phone={phone}
              label={dict.settings.contactPhone}
              error={phoneError}
              onEdit={() => setPhoneError(undefined)}
              testId="trusted-contact-phone"
            />
            {error ? (
              <p role="alert" className="text-body-small text-error dark:text-error-dark">
                {error}
              </p>
            ) : null}
            <div>
              <button
                type="button"
                disabled={busy || name.trim() === '' || phone.number.trim() === ''}
                onClick={() => void add()}
                className="rounded-md bg-brand-primary px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50"
              >
                {dict.settings.addContact}
              </button>
            </div>
          </div>
        </div>
      )}
    </section>
  );
}

function DataSection({ dict }: { dict: Dictionary }) {
  const [exportRef, setExportRef] = useState<string | null>(null);
  const [exportKey, setExportKey] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const requestExport = async () => {
    // A successful export starts a new intent for the next click; a failed
    // one retries with the same key.
    const key = exportRef === null && exportKey !== null ? exportKey : newIdempotencyKey();
    setExportKey(key);
    setBusy(true);
    setError(null);
    try {
      const reference = await settingsRepository.requestDataExport(key);
      setExportRef(reference);
    } catch (e) {
      setError(errorText(dict, e));
    } finally {
      setBusy(false);
    }
  };

  return (
    <section className={sectionClass}>
      <div className="flex flex-col gap-md">
        <div>
          <button
            type="button"
            disabled={busy}
            onClick={() => void requestExport()}
            className="rounded-md border border-outline px-lg py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted disabled:opacity-50 dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted"
          >
            {dict.settings.dataExport}
          </button>
        </div>
        {exportRef ? (
          <div
            role="status"
            className="flex flex-col gap-xs rounded-md bg-surface-muted px-md py-sm text-body-small text-ink-secondary dark:bg-surface-dark-muted dark:text-ink-dark-secondary"
          >
            <p>
              {dict.settings.dataExportReferenceLabel}{' '}
              <span className="break-all font-mono">{exportRef}</span>
            </p>
            <p>{dict.settings.dataExportNote}</p>
          </div>
        ) : null}
        {error ? (
          <p role="alert" className="text-body-small text-error dark:text-error-dark">
            {error}
          </p>
        ) : null}
      </div>
    </section>
  );
}

function DeleteAccountSection({ dict }: { dict: Dictionary }) {
  const queryClient = useQueryClient();
  const [open, setOpen] = useState(false);
  const [scheduledAt, setScheduledAt] = useState<Date | null>(null);
  const [key, setKey] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const confirm = async () => {
    // One key per deletion intent; a retry after failure reuses it.
    const current = key ?? newIdempotencyKey();
    setKey(current);
    setBusy(true);
    setError(null);
    try {
      const date = await settingsRepository.requestAccountDeletion(current);
      setScheduledAt(date);
      setKey(null);
      setOpen(false);
      // The page-wide notice offers to keep the account from here on.
      void queryClient.invalidateQueries({ queryKey: ['bootstrap'] });
    } catch (e) {
      setError(errorText(dict, e));
    } finally {
      setBusy(false);
    }
  };

  return (
    <section className={`${sectionClass} border-error/40 dark:border-error-dark/40`}>
      {scheduledAt ? (
        <div className="flex flex-col gap-sm">
          <p className="text-body-large text-ink-primary dark:text-ink-dark-primary">
            {dict.settings.deleteConfirmBody}
          </p>
          <p className="text-body-large text-error dark:text-error-dark">
            {formatDate(scheduledAt)}
          </p>
        </div>
      ) : (
        <button
          type="button"
          onClick={() => {
            setError(null);
            setOpen(true);
          }}
          className="rounded-md bg-error px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:opacity-90 dark:bg-error-dark"
        >
          {dict.settings.deleteAccount}
        </button>
      )}

      <Modal
        open={open}
        onClose={() => setOpen(false)}
        title={dict.settings.deleteConfirmTitle}
        closeLabel={dict.common.close}
      >
        <div className="flex flex-col gap-lg">
          <p className="text-body-large text-ink-primary dark:text-ink-dark-primary">
            {dict.settings.deleteConfirmBody}
          </p>
          <MeetPlanNote dict={dict} />
          {error ? (
            <p role="alert" className="text-body-small text-error dark:text-error-dark">
              {error}
            </p>
          ) : null}
          <div className="flex flex-wrap gap-md">
            <button
              type="button"
              disabled={busy}
              onClick={() => void confirm()}
              className="rounded-md bg-error px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:opacity-90 disabled:opacity-50 dark:bg-error-dark"
            >
              {dict.settings.deleteConfirmCta}
            </button>
            <button
              type="button"
              onClick={() => setOpen(false)}
              className="rounded-md border border-outline px-lg py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted"
            >
              {dict.common.cancel}
            </button>
          </div>
        </div>
      </Modal>
    </section>
  );
}

type Theme = 'system' | 'light' | 'dark';
const THEME_KEY = 'suskii-theme';

function readTheme(): Theme {
  try {
    const saved = localStorage.getItem(THEME_KEY);
    return saved === 'light' || saved === 'dark' ? saved : 'system';
  } catch {
    return 'system';
  }
}

/** Pins the theme with a class on <html>; "system" removes it and follows the device. */
function applyTheme(theme: Theme): void {
  const root = document.documentElement;
  root.classList.remove('light', 'dark');
  if (theme !== 'system') root.classList.add(theme);
  try {
    if (theme === 'system') localStorage.removeItem(THEME_KEY);
    else localStorage.setItem(THEME_KEY, theme);
  } catch {
    // Storage blocked: the choice lasts for this page only.
  }
}

function ProfileSection({ dict }: { dict: Dictionary }) {
  const queryClient = useQueryClient();
  const profile = useQuery({ queryKey: ['user', 'me'], queryFn: () => userRepository.getProfile() });
  const [name, setName] = useState<string>();
  const [theme, setTheme] = useState<Theme>('system');
  const [busy, setBusy] = useState(false);
  const [note, setNote] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => setTheme(readTheme()), []);
  const value = name ?? profile.data?.displayName ?? '';

  const saveName = async () => {
    setBusy(true);
    setError(null);
    setNote(null);
    try {
      const updated = await userRepository.updateDisplayName(value);
      queryClient.setQueryData(['user', 'me'], updated);
      setName(undefined);
      setNote(dict.settings.nameSaved);
    } catch (e) {
      setError(errorText(dict, e));
    } finally {
      setBusy(false);
    }
  };

  return (
    <section className={sectionClass}>
      <h2 className="text-title-large text-ink-primary dark:text-ink-dark-primary">{dict.settings.profileTitle}</h2>
      <div className="mt-lg flex flex-col gap-lg">
        <div className="flex flex-wrap items-end gap-sm">
          <label className="flex min-w-0 flex-1 flex-col gap-xs">
            <span className="text-label-large text-ink-primary dark:text-ink-dark-primary">{dict.settings.nameLabel}</span>
            <input
              data-testid="settings-name"
              value={value}
              maxLength={80}
              onChange={(e) => setName(e.target.value)}
              className="w-full rounded-md border border-outline bg-surface-raised px-md py-sm text-body-large text-ink-primary dark:border-outline-dark dark:bg-surface-dark-raised dark:text-ink-dark-primary"
            />
          </label>
          <button
            type="button"
            data-testid="settings-name-save"
            disabled={busy || value.trim().length === 0}
            onClick={() => void saveName()}
            className="rounded-md bg-brand-primary px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50"
          >
            {dict.settings.nameSave}
          </button>
        </div>
        {note ? <p role="status" className="text-body-small text-success dark:text-success-dark">{note}</p> : null}
        {error ? <p role="alert" className="text-body-small text-error dark:text-error-dark">{error}</p> : null}
        <fieldset className="flex flex-col gap-xs">
          <legend className="text-label-large text-ink-primary dark:text-ink-dark-primary">{dict.settings.themeTitle}</legend>
          <div className="flex flex-wrap gap-lg">
            {(['system', 'light', 'dark'] as const).map((option) => (
              <label key={option} className="flex items-center gap-xs text-body-medium text-ink-primary dark:text-ink-dark-primary">
                <input
                  type="radio"
                  name="theme"
                  data-testid={`theme-${option}`}
                  checked={theme === option}
                  onChange={() => {
                    setTheme(option);
                    applyTheme(option);
                  }}
                />
                {option === 'system' ? dict.settings.themeSystem : option === 'light' ? dict.settings.themeLight : dict.settings.themeDark}
              </label>
            ))}
          </div>
        </fieldset>
      </div>
    </section>
  );
}

/**
 * The account's own phone number (OD-79), masked as the server shows it back, and the way to
 * change it. Mirrors the app's "Phone number" row in Settings.
 */
function PhoneNumberSection({ dict }: { dict: Dictionary }) {
  const queryClient = useQueryClient();
  const phone = useQuery({ queryKey: ['contactPhone'], queryFn: () => userRepository.myContactPhone() });
  const [open, setOpen] = useState(false);
  const [saved, setSaved] = useState(false);

  let value: string;
  if (phone.isPending) value = dict.common.loading;
  else if (phone.isLoadingError) value = errorText(dict, phone.error);
  else value = phone.data?.masked ?? dict.settings.phoneNumberNone;

  return (
    <section
      data-testid="settings-phone-number"
      className="flex flex-wrap items-center justify-between gap-md rounded-lg border border-outline bg-surface-raised p-xl dark:border-outline-dark dark:bg-surface-dark-raised"
    >
      <div className="flex min-w-0 flex-col gap-xs">
        <h2 className="text-title-large text-ink-primary dark:text-ink-dark-primary">{dict.settings.phoneNumber}</h2>
        <p data-testid="settings-phone-number-value" className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
          {value}
        </p>
        {saved ? <p role="status" className="text-body-small text-success dark:text-success-dark">{dict.settings.savedNote}</p> : null}
      </div>
      <button
        type="button"
        data-testid="settings-phone-change"
        onClick={() => {
          setSaved(false);
          setOpen(true);
        }}
        className="text-label-large text-brand-primary hover:underline dark:text-brand-secondary"
      >
        {dict.settings.phoneNumberChange}
      </button>
      <Modal open={open} onClose={() => setOpen(false)} title={dict.contactPhone.title} closeLabel={dict.common.close}>
        <div className="flex flex-col gap-lg">
          <p className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">{dict.contactPhone.body}</p>
          <ContactPhoneForm
            dict={dict}
            submitLabel={dict.common.save}
            onSaved={async (updated) => {
              queryClient.setQueryData(['contactPhone'], updated);
              setOpen(false);
              setSaved(true);
              await Promise.all([
                queryClient.invalidateQueries({ queryKey: ['bootstrap'] }),
                queryClient.invalidateQueries({ queryKey: ['user', 'me'] }),
              ]);
            }}
          />
        </div>
      </Modal>
    </section>
  );
}

export function SettingsClient({ dict }: { dict: Dictionary }) {
  return (
    <div className="mx-auto w-full max-w-5xl px-lg py-xxxl">
      <h1 className="text-headline-medium text-ink-primary dark:text-ink-dark-primary">
        {dict.settings.title}
      </h1>
      <div className="mt-xxl flex flex-col gap-xxl">
        <ProfileSection dict={dict} />
        <PhoneNumberSection dict={dict} />
        <HomeAddressCard dict={dict} />
        <NotificationsSection dict={dict} />
        <TrustedContactsSection dict={dict} />
        <DataSection dict={dict} />
        <DeleteAccountSection dict={dict} />
      </div>
    </div>
  );
}
