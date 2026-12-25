'use client';

import { useState } from 'react';
import Link from 'next/link';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import {
  canonicalPayoutAccountNumber,
  isValidPayoutHolderName,
  payoutAccountStatus,
} from '@/lib/payoutAccounts';
import {
  bootstrapRepository,
  isAppError,
  payoutAccountRepository,
} from '@/lib/repositories';
import type {
  PayoutAccount,
  PayoutAccountStatus,
  PayoutInstitution,
  PayoutRail,
} from '@/mocks/types';
import { Modal } from '@/components/Modal';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import { PAYOUT_ACCOUNTS_KEY, errorText } from '../_shared';

const STATUS_TONE: Record<PayoutAccountStatus, 'neutral' | 'success' | 'info' | 'error'> = {
  checking: 'neutral',
  verified: 'success',
  verified_name_unchecked: 'info',
  failed: 'error',
};

const primaryButton =
  'rounded-md bg-brand-primary px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50';
const outlinedButton =
  'rounded-md border border-outline px-lg py-xs text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted disabled:opacity-50 dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted';
const fieldClass =
  'w-full rounded-md border border-outline bg-surface px-md py-sm text-body-medium text-ink-primary dark:border-outline-dark dark:bg-surface-dark dark:text-ink-dark-primary';

/** The country payouts are made in: the profile's, else the pack's. */
function usePayoutCountry(): string | undefined {
  const boot = useQuery({ queryKey: ['bootstrap'], queryFn: () => bootstrapRepository.getBootstrap() });
  if (!boot.data) return undefined;
  return (boot.data.user?.countryCode ?? boot.data.countryPack.countryCode ?? 'NG').toUpperCase();
}

/**
 * Where the signed-in person is paid (either mode: providers are paid
 * earnings, anybody can withdraw referral money). Verification is the
 * gateway's and arrives asynchronously, so while an account is still being
 * checked the list refreshes itself.
 */
export function PayoutAccountsClient({ locale, dict }: { locale: Locale; dict: Dictionary }) {
  const t = dict.payout;
  const queryClient = useQueryClient();
  const country = usePayoutCountry();
  const accounts = useQuery({
    queryKey: PAYOUT_ACCOUNTS_KEY,
    queryFn: () => payoutAccountRepository.getMyAccounts(),
    refetchInterval: (query) =>
      query.state.data?.some((a) => payoutAccountStatus(a) === 'checking') ? 10_000 : false,
  });
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState<{ text: string; error: boolean } | null>(null);
  const [adding, setAdding] = useState(false);
  const [removing, setRemoving] = useState<PayoutAccount | null>(null);

  const refresh = () => queryClient.invalidateQueries({ queryKey: PAYOUT_ACCOUNTS_KEY });

  const run = async (action: () => Promise<void>, done: string) => {
    setBusy(true);
    setNotice(null);
    try {
      await action();
      await refresh();
      setNotice({ text: done, error: false });
    } catch (e) {
      setNotice({ text: errorText(dict, e), error: true });
    } finally {
      setBusy(false);
    }
  };

  const confirmRemove = async () => {
    const account = removing;
    setRemoving(null);
    if (account) {
      await run(() => payoutAccountRepository.archiveAccount(account.id), t.removed);
    }
  };

  return (
    <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
      <Link
        href={`/${locale}/wallet`}
        className="text-label-large text-brand-primary hover:underline dark:text-brand-secondary"
      >
        {t.back}
      </Link>
      <div className="mt-md flex flex-wrap items-center justify-between gap-md">
        <div>
          <h1 className="text-headline-medium text-ink-primary dark:text-ink-dark-primary">{t.title}</h1>
          <p className="mt-xs text-body-medium text-ink-secondary dark:text-ink-dark-secondary">{t.subtitle}</p>
        </div>
        <button
          type="button"
          onClick={() => {
            setNotice(null);
            setAdding(true);
          }}
          disabled={busy || country === undefined}
          className={primaryButton}
          data-testid="payout-add"
        >
          {t.add}
        </button>
      </div>

      {notice ? (
        <p
          role={notice.error ? 'alert' : 'status'}
          className={`mt-lg text-body-medium ${
            notice.error ? 'text-error dark:text-error-dark' : 'text-success dark:text-success-dark'
          }`}
        >
          {notice.text}
        </p>
      ) : null}

      <section className="mt-xl">
        {accounts.isPending ? (
          <StateBlock variant="loading" />
        ) : accounts.isLoadingError ? (
          <StateBlock
            variant="error"
            errorMessage={errorText(dict, accounts.error)}
            retryLabel={dict.common.retry}
            onRetry={() => void accounts.refetch()}
          />
        ) : accounts.data.length === 0 ? (
          <StateBlock variant="empty" emptyTitle={t.empty} emptyBody={t.emptyBody} />
        ) : (
          <ul className="flex flex-col gap-md">
            {accounts.data.map((account) => (
              <AccountCard
                key={account.id}
                dict={dict}
                account={account}
                busy={busy}
                onMakeDefault={() =>
                  void run(() => payoutAccountRepository.setDefaultAccount(account.id), t.defaultSet)
                }
                onRemove={() => setRemoving(account)}
              />
            ))}
          </ul>
        )}
      </section>

      <Modal open={adding} onClose={() => setAdding(false)} title={t.addTitle} closeLabel={dict.common.close}>
        {adding && country ? (
          <AddPayoutAccountForm
            dict={dict}
            countryCode={country}
            onAdded={() => {
              setAdding(false);
              setNotice({ text: t.added, error: false });
              void refresh();
            }}
          />
        ) : null}
      </Modal>

      <Modal
        open={removing !== null}
        onClose={() => setRemoving(null)}
        title={t.removeTitle}
        closeLabel={dict.common.close}
      >
        <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary">{t.removeBody}</p>
        <div className="mt-lg flex justify-end gap-md">
          <button type="button" onClick={() => setRemoving(null)} className={outlinedButton}>
            {dict.common.cancel}
          </button>
          <button
            type="button"
            onClick={() => void confirmRemove()}
            className="rounded-md bg-error px-xl py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:opacity-90 dark:bg-error-dark"
            data-testid="payout-remove-confirm"
          >
            {t.remove}
          </button>
        </div>
      </Modal>
    </div>
  );
}

function AccountCard({
  dict,
  account,
  busy,
  onMakeDefault,
  onRemove,
}: {
  dict: Dictionary;
  account: PayoutAccount;
  busy: boolean;
  onMakeDefault: () => void;
  onRemove: () => void;
}) {
  const t = dict.payout;
  const status = payoutAccountStatus(account);
  const hint = status === 'verified' ? undefined : t.hints[status];
  return (
    <li className="flex flex-wrap items-start justify-between gap-md rounded-lg border border-outline bg-surface-raised p-lg dark:border-outline-dark dark:bg-surface-dark-raised">
      <div className="min-w-0 flex-1">
        <p className="text-title-medium text-ink-primary dark:text-ink-dark-primary">
          {account.institutionName ?? account.institutionCode}
        </p>
        {account.accountMasked ? (
          <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary">{account.accountMasked}</p>
        ) : null}
        <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
          {account.rail === 'mobile_money' ? t.railMobileMoney : t.railBank} · {account.holderName}
        </p>
        <div className="mt-xs flex flex-wrap gap-xs">
          {account.isDefault ? <StatusChip label={t.defaultBadge} tone="info" /> : null}
          <StatusChip label={t.statuses[status]} tone={STATUS_TONE[status]} />
        </div>
        {hint ? (
          <p className="mt-xs text-body-small text-ink-secondary dark:text-ink-dark-secondary">{hint}</p>
        ) : null}
      </div>
      <div className="flex gap-sm">
        {account.isDefault ? null : (
          <button type="button" disabled={busy} onClick={onMakeDefault} className={outlinedButton}>
            {t.setDefault}
          </button>
        )}
        <button type="button" disabled={busy} onClick={onRemove} className={outlinedButton}>
          {t.remove}
        </button>
      </div>
    </li>
  );
}

/**
 * The add-account form. Validation mirrors `add_payout_account` to spare a
 * round trip; the server stays authoritative and verifies the account with
 * the gateway after it is saved.
 */
function AddPayoutAccountForm({
  dict,
  countryCode,
  onAdded,
}: {
  dict: Dictionary;
  countryCode: string;
  onAdded: () => void;
}) {
  const t = dict.payout;
  const institutions = useQuery({
    queryKey: ['payoutInstitutions', countryCode],
    queryFn: () => payoutAccountRepository.getInstitutions(countryCode),
  });
  const [rail, setRail] = useState<PayoutRail | null>(null);
  const [institutionCode, setInstitutionCode] = useState<string | null>(null);
  const [number, setNumber] = useState('');
  const [holder, setHolder] = useState('');
  const [submitted, setSubmitted] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  // One key per account being added. Any edit is a different intent, so it
  // drops the key; a retry of the same details replays the first attempt.
  const [addKey, setAddKey] = useState<string | null>(null);

  const changed = () => {
    setAddKey(null);
    setError(null);
  };

  if (institutions.isPending) return <StateBlock variant="loading" />;
  if (institutions.isLoadingError) {
    return (
      <StateBlock
        variant="error"
        errorMessage={errorText(dict, institutions.error)}
        retryLabel={dict.common.retry}
        onRetry={() => void institutions.refetch()}
      />
    );
  }
  const all = institutions.data;
  if (all.length === 0) return <StateBlock variant="empty" emptyTitle={t.institutionsEmpty} />;

  const rails = new Set<PayoutRail>(all.map((i) => i.rail));
  const currentRail: PayoutRail = rail !== null && rails.has(rail) ? rail : all[0].rail;
  const options = all.filter((i) => i.rail === currentRail);
  // Nobody's bank is guessed: the first in the list was saved for whoever overlooked the box, and
  // their money would have gone there. One choice only is no guess.
  const institution: PayoutInstitution | undefined =
    options.find((i) => i.code === institutionCode) ?? (options.length === 1 ? options[0] : undefined);
  const mobile = currentRail === 'mobile_money';
  const numberOk =
    canonicalPayoutAccountNumber({ countryCode, rail: currentRail, input: number }) !== null;
  const holderOk = isValidPayoutHolderName(holder);
  const numberHint =
    countryCode === 'NG' && !mobile
      ? t.accountNumberHintNg
      : countryCode === 'RW' && mobile
        ? t.mobileNumberHintRw
        : countryCode === 'KE' && mobile
          ? t.mobileNumberHintKe
          : undefined;

  const submit = async () => {
    setSubmitted(true);
    if (!institution || !numberOk || !holderOk) return;
    const key = addKey ?? newIdempotencyKey();
    setAddKey(key);
    setBusy(true);
    setError(null);
    try {
      await payoutAccountRepository.addAccount(
        {
          rail: currentRail,
          institutionCode: institution.code,
          institutionName: institution.name,
          accountNumber: number,
          holderName: holder.trim(),
        },
        key,
      );
      setAddKey(null);
      onAdded();
    } catch (e) {
      setError(
        isAppError(e, 'ERR_INVALID_ARGUMENT')
          ? t.addRejected
          : isAppError(e, 'ERR_RATE_LIMITED')
            ? t.addLimit
            : errorText(dict, e),
      );
    } finally {
      setBusy(false);
    }
  };

  return (
    <form
      className="flex flex-col gap-lg"
      onSubmit={(e) => {
        e.preventDefault();
        void submit();
      }}
    >
      {rails.size > 1 ? (
        <fieldset>
          <legend className="text-label-large text-ink-secondary dark:text-ink-dark-secondary">{t.railLabel}</legend>
          <div className="mt-xs grid grid-cols-2 gap-sm">
            {(['mobile_money', 'bank'] as const)
              .filter((r) => rails.has(r))
              .map((r) => (
                <label
                  key={r}
                  className={`flex cursor-pointer items-center gap-sm rounded-md border px-md py-sm text-body-medium ${
                    currentRail === r
                      ? 'border-brand-primary bg-brand-primary/10 text-ink-primary dark:border-brand-secondary dark:text-ink-dark-primary'
                      : 'border-outline text-ink-primary dark:border-outline-dark dark:text-ink-dark-primary'
                  }`}
                >
                  <input
                    type="radio"
                    name="payout-rail"
                    value={r}
                    checked={currentRail === r}
                    disabled={busy}
                    onChange={() => {
                      setRail(r);
                      setInstitutionCode(null);
                      changed();
                    }}
                    className="accent-brand-primary"
                  />
                  {r === 'mobile_money' ? t.railMobileMoney : t.railBank}
                </label>
              ))}
          </div>
        </fieldset>
      ) : null}

      <label className="flex flex-col gap-xs">
        <span className="text-label-medium text-ink-secondary dark:text-ink-dark-secondary">
          {mobile ? t.institutionOperator : t.institutionBank}
        </span>
        <select
          value={institution?.code ?? ''}
          disabled={busy}
          aria-invalid={submitted && !institution}
          onChange={(e) => {
            setInstitutionCode(e.target.value);
            changed();
          }}
          className={fieldClass}
          data-testid="payout-institution"
        >
          {institution ? null : (
            <option value="" disabled>
              {mobile ? t.chooseOperator : t.chooseBank}
            </option>
          )}
          {options.map((i) => (
            <option key={i.code} value={i.code}>
              {i.name}
            </option>
          ))}
        </select>
        {submitted && !institution ? (
          <span className="text-body-small text-error dark:text-error-dark">
            {mobile ? t.chooseOperator : t.chooseBank}
          </span>
        ) : null}
      </label>

      <label className="flex flex-col gap-xs">
        <span className="text-label-medium text-ink-secondary dark:text-ink-dark-secondary">
          {mobile ? t.mobileNumberLabel : t.accountNumberLabel}
        </span>
        <input
          value={number}
          inputMode="tel"
          autoComplete="off"
          placeholder={numberHint}
          disabled={busy}
          onChange={(e) => {
            setNumber(e.target.value);
            changed();
          }}
          aria-invalid={submitted && !numberOk}
          className={fieldClass}
        />
        {submitted && !numberOk ? (
          <span className="text-body-small text-error dark:text-error-dark">{t.accountNumberInvalid}</span>
        ) : null}
      </label>

      <label className="flex flex-col gap-xs">
        <span className="text-label-medium text-ink-secondary dark:text-ink-dark-secondary">{t.holderNameLabel}</span>
        <input
          value={holder}
          autoComplete="name"
          disabled={busy}
          onChange={(e) => {
            setHolder(e.target.value);
            changed();
          }}
          aria-invalid={submitted && !holderOk}
          className={fieldClass}
        />
        {submitted && !holderOk ? (
          <span className="text-body-small text-error dark:text-error-dark">{t.holderNameInvalid}</span>
        ) : null}
      </label>

      {error ? (
        <p role="alert" className="text-body-small text-error dark:text-error-dark">
          {error}
        </p>
      ) : null}

      <button type="submit" disabled={busy} className={primaryButton} data-testid="payout-save">
        {busy ? dict.common.loading : t.addCta}
      </button>
    </form>
  );
}
