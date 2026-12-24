'use client';

// Paying providers by hand while the gateway may not send money (ADR-0066). The server says which
// payouts are waiting, gives one person at a time the account number, and takes down what the bank
// answered. A number lives only in this page's own state, for five minutes, never in a cache.

import { useCallback, useEffect, useRef, useState, type ReactNode } from 'react';
import { useRouter } from 'next/navigation';
import { keepPreviousData, useQuery, useQueryClient } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import {
  chargeMinor,
  cleanReference,
  looksLikeAccountNumber,
  looksLikeWords,
  NAME_SEEN_MAX,
  NAME_SEEN_MIN,
  NOTE_MAX,
  NOTE_MIN,
  NUMBER_SHOWN_MS,
  numberAtHome,
  payState,
  plainAmount,
  referenceOk,
} from '@/lib/manualPayouts';
import { exponentOf } from '@/lib/money';
import { isAppError, manualPayoutsRepository } from '@/lib/repositories';
import type {
  ManualPayout,
  ManualPayoutOutcome,
  ManualPayoutTotals,
  PayoutAccountNumber,
  UncheckedPayoutAccount,
} from '@/mocks/types';
import { CopyButton } from '@/components/CopyButton';
import { DataTable, type Column } from '@/components/DataTable';
import { Modal } from '@/components/Modal';
import { formatMoney, MoneyText } from '@/components/MoneyText';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import { Field, inputClass, panelClass, primaryButton, secondaryButton } from '../_form';
import {
  adminRoles,
  can,
  errorText,
  formatDateTime,
  isSessionError,
  useAdminSession,
} from '../_shared';
import { useSensitiveAction, type SensitiveResult } from '../config/useSensitiveAction';

const t = dict.payments.byHand;
const mutedClass = 'text-body-small text-ink-secondary dark:text-ink-dark-secondary';
const bodyClass = 'text-body-medium text-ink-primary dark:text-ink-dark-primary';
const titleClass = 'text-title-medium text-ink-primary dark:text-ink-dark-primary';
const errorClass = 'text-body-small text-error dark:text-error-dark';

const OUT_OF_DATE: readonly string[] = [
  'ERR_PAYOUT_TAKEN',
  'ERR_PAYOUT_BLOCKED',
  'ERR_PAYOUT_NOT_FOUND',
  'ERR_PAYOUT_ACCOUNT_NOT_FOUND',
  'ERR_ILLEGAL_TRANSITION',
];

/** What is on screen is old: the list is read again, and says what is true now. */
function isOutOfDate(error: unknown): boolean {
  return isAppError(error) && OUT_OF_DATE.includes(error.code);
}

/** The person can put these right in the form, so the box stays open and says what is wrong. */
const TO_CORRECT: readonly string[] = ['ERR_BANK_REFERENCE_USED', 'ERR_INVALID_ARGUMENT'];

/** No answer from the server: it may have been recorded all the same. */
function isUnanswered(error: unknown): boolean {
  return (
    !isAppError(error) || ['ERR_NETWORK', 'ERR_UNKNOWN', 'ERR_INTERNAL'].includes(error.code)
  );
}

const OPEN_KEY = ['payments', 'by-hand', 'open'];
/** Somebody pays from the phone beside the screen, so the tab never hides and never reads again. */
const READ_AGAIN_MS = 60_000;
const DONE_FIRST = 50;
/** The most the server gives at once. */
const DONE_ALL = 200;

type Run = (fn: () => Promise<unknown>) => Promise<SensitiveResult>;
interface Notice {
  text: string;
  bad: boolean;
}

function fill(text: string, values: Record<string, string>): string {
  return text.replace(/\{(\w+)\}/g, (whole, name: string) => values[name] ?? whole);
}

function amountText(payout: Pick<ManualPayout, 'amount'>): string {
  return formatMoney(payout.amount.amountMinor, payout.amount.currency);
}

function timeText(date: Date): string {
  return new Intl.DateTimeFormat('en-GB', { timeStyle: 'short' }).format(date);
}

type IntentKey = ReturnType<typeof useIntentKey>;

/** One key per intent: a failed attempt repeated unchanged is the same one, anything else is new. */
function useIntentKey() {
  const last = useRef<{ intent: string; key: string } | null>(null);
  return {
    of(intent: string): string {
      if (last.current?.intent !== intent) last.current = { intent, key: newIdempotencyKey() };
      return last.current.key;
    },
    done() {
      last.current = null;
    },
  };
}

function useShownNumber() {
  const [shown, setShown] = useState<{ account: PayoutAccountNumber; until: number } | null>(null);
  useEffect(() => {
    if (!shown) return;
    const timer = setTimeout(() => setShown(null), Math.max(0, shown.until - Date.now()));
    return () => clearTimeout(timer);
  }, [shown]);
  const show = useCallback(
    (account: PayoutAccountNumber) => setShown({ account, until: Date.now() + NUMBER_SHOWN_MS }),
    [],
  );
  const hide = useCallback(() => setShown(null), []);
  return { shown, show, hide };
}

function Fact({ label, copy, children }: { label: string; copy?: string; children: ReactNode }) {
  return (
    <div className="flex flex-wrap items-center gap-sm">
      <span className={mutedClass}>{label}</span>
      <span className={bodyClass}>{children}</span>
      {copy ? (
        <CopyButton
          text={copy}
          label={dict.common.copy}
          copiedLabel={dict.common.copied}
          what={label}
        />
      ) : null}
    </div>
  );
}

function AccountNumber({
  account,
  country,
  until,
}: {
  account: PayoutAccountNumber;
  country: string;
  until: number;
}) {
  const typed = numberAtHome(account.rail, country, account.accountNumber);
  return (
    <>
      <Fact label={t.numbers[account.rail]} copy={typed}>
        <strong className="text-title-large tracking-wide">{typed}</strong>
      </Fact>
      {typed !== account.accountNumber ? (
        <p className={mutedClass}>{fill(t.withCountryCode, { number: account.accountNumber })}</p>
      ) : null}
      <Fact label={t.institution}>{account.institutionName}</Fact>
      <Fact label={t.name}>{account.holderName}</Fact>
      <p className={mutedClass}>{fill(t.hidesAt, { time: timeText(new Date(until)) })}</p>
    </>
  );
}

/** Whoever took the payout is the one to ask, before somebody else says what happened to it. */
function askFirst(payout: ManualPayout, selfId: string): string | null {
  if (payout.status !== 'submitted' || payout.takenById === selfId) return null;
  return fill(t.askFirst, {
    name: payout.takenByName ?? t.somebody,
    time: payout.takenAt ? formatDateTime(payout.takenAt) : '',
  });
}

function OutcomeDialog({
  payout,
  outcome,
  reference,
  feeMinor,
  selfId,
  recordKey,
  run,
  onClose,
  onDone,
}: {
  payout: ManualPayout;
  outcome: ManualPayoutOutcome;
  reference?: string;
  feeMinor?: number;
  selfId: string;
  /** Kept by whoever opens this box: closed and opened again it is still the same attempt. */
  recordKey: IntentKey;
  run: Run;
  onClose: () => void;
  onDone: (notice: Notice) => void;
}) {
  const [note, setNote] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const words = t.outcomes[outcome];
  const values = {
    amount: amountText(payout),
    name: payout.providerName,
    reference: reference ?? '',
    fee: formatMoney(feeMinor ?? 0, payout.amount.currency),
  };
  const needsNote = outcome !== 'paid';
  const ask = outcome === 'not_sent' ? askFirst(payout, selfId) : null;

  const confirm = async () => {
    setBusy(true);
    setError(null);
    const input = {
      payoutId: payout.payoutId,
      outcome,
      bankReference: reference,
      feeMinor,
      note: needsNote ? note.trim() : undefined,
    };
    const answer: { status?: ManualPayout['status'] } = {};
    const result = await run(async () => {
      answer.status = await manualPayoutsRepository.record(input, recordKey.of(JSON.stringify(input)));
    });
    setBusy(false);
    if (result.ok) {
      recordKey.done();
      const ended = outcome === 'not_sent' && answer.status === 'failed';
      onDone({ text: fill(ended ? t.outcomes.not_sent.ended : words.done, values), bad: ended });
      return;
    }
    const { error: refusal } = result;
    if (refusal === null) return;
    if (isUnanswered(refusal)) {
      setError(outcome === 'paid' ? t.unansweredPaid : t.unanswered);
    } else if (isAppError(refusal) && TO_CORRECT.includes(refusal.code)) {
      setError(errorText(refusal));
    } else if (outcome === 'paid') {
      // The money may have left already, and nobody else would know.
      onDone({ text: fill(t.notSaved, values), bad: true });
    } else if (isOutOfDate(refusal)) {
      onDone({ text: errorText(refusal), bad: true });
    } else {
      setError(errorText(refusal));
    }
  };

  return (
    <Modal
      open
      onClose={() => {
        // Closing would not stop it, and its answer would be lost.
        if (!busy) onClose();
      }}
      title={words.title}
      closeLabel={dict.common.close}
    >
      <div className="flex flex-col gap-lg">
        <p className={bodyClass}>{fill(words.body, values)}</p>
        {ask ? <p className={bodyClass}>{ask}</p> : null}
        {needsNote ? (
          <Field label={t.note} hint={t.noteHint}>
            <textarea
              rows={3}
              maxLength={NOTE_MAX}
              value={note}
              onChange={(e) => setNote(e.target.value)}
              className={inputClass}
            />
          </Field>
        ) : null}
        {error ? (
          <p role="alert" className={errorClass}>
            {error}
          </p>
        ) : null}
        <div className="flex flex-wrap gap-md">
          <button
            type="button"
            disabled={busy || (needsNote && note.trim().length < NOTE_MIN)}
            onClick={() => void confirm()}
            className={primaryButton}
          >
            {busy ? t.saving : words.cta}
          </button>
          <button type="button" disabled={busy} onClick={onClose} className={secondaryButton}>
            {dict.common.cancel}
          </button>
        </div>
      </div>
    </Modal>
  );
}

function RecordForm({
  payout,
  selfId,
  onOutcome,
}: {
  payout: ManualPayout;
  selfId: string;
  onOutcome: (outcome: ManualPayoutOutcome, reference?: string, feeMinor?: number) => void;
}) {
  const [reference, setReference] = useState('');
  const [fee, setFee] = useState('');
  const [sent, setSent] = useState(false);
  const exponent = exponentOf(payout.amount.currency);
  const feeMinor = chargeMinor(fee, exponent);

  return (
    <div className="flex flex-col gap-md border-t border-outline pt-md dark:border-outline-dark">
      <h4 className={titleClass}>{t.after.title}</h4>
      <p className={mutedClass}>{askFirst(payout, selfId) ?? t.after.unsure}</p>
      <div className="grid gap-md sm:grid-cols-2">
        <Field label={t.after.reference} hint={t.after.referenceHint}>
          <input
            type="text"
            autoComplete="off"
            maxLength={100}
            value={reference}
            onChange={(e) => setReference(e.target.value)}
            className={inputClass}
          />
        </Field>
        <Field label={t.after.fee} hint={t.after.feeHint}>
          <input
            type="text"
            inputMode="decimal"
            autoComplete="off"
            maxLength={14}
            value={fee}
            onChange={(e) => setFee(e.target.value)}
            className={inputClass}
          />
        </Field>
      </div>
      {looksLikeAccountNumber(reference, payout) ? (
        <p role="alert" className="text-body-small text-warning dark:text-warning-dark">
          {t.after.referenceIsNumber}
        </p>
      ) : null}
      {looksLikeWords(reference) ? (
        <p role="alert" className="text-body-small text-warning dark:text-warning-dark">
          {t.after.referenceNoNumber}
        </p>
      ) : null}
      {feeMinor === null ? (
        <p role="alert" className={errorClass}>
          {fill(t.after.feeInvalid, { example: exponent === 0 ? '100' : '26.88' })}
        </p>
      ) : null}
      <label className={`flex items-start gap-sm ${bodyClass}`}>
        <input
          type="checkbox"
          checked={sent}
          onChange={(e) => setSent(e.target.checked)}
          className="mt-1"
        />
        {fill(t.after.sentTick, {
          amount: formatMoney(payout.amount.amountMinor, payout.amount.currency),
        })}
      </label>
      <div className="flex flex-wrap gap-md">
        <button
          type="button"
          disabled={!sent || !referenceOk(reference) || feeMinor === null}
          onClick={() => onOutcome('paid', cleanReference(reference), feeMinor ?? 0)}
          className={primaryButton}
        >
          {t.after.paidCta}
        </button>
        <button type="button" onClick={() => onOutcome('not_sent')} className={secondaryButton}>
          {t.after.notSentCta}
        </button>
        <button type="button" onClick={() => onOutcome('refused')} className={secondaryButton}>
          {t.after.refusedCta}
        </button>
      </div>
    </div>
  );
}

function PayoutCard({
  payout,
  selfId,
  mayFinishForOthers,
  run,
  onTaken,
  onChanged,
}: {
  payout: ManualPayout;
  selfId: string;
  mayFinishForOthers: boolean;
  run: Run;
  onTaken: (payoutId: string, takenAt: Date | undefined) => void;
  onChanged: (notice: Notice | null) => void;
}) {
  const number = useShownNumber();
  const numberRef = useRef<HTMLDivElement>(null);
  const takeKey = useIntentKey();
  const recordKey = useIntentKey();
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [finishing, setFinishing] = useState(false);
  const [asking, setAsking] = useState<{
    outcome: ManualPayoutOutcome;
    reference?: string;
    feeMinor?: number;
  } | null>(null);

  // Only the list says whose it is. Somebody may have put it back or taken it over meanwhile, and
  // a number that stays on the screen then is how a provider is paid twice.
  const state = payState(payout, selfId);
  const mayShow = state === 'mine' && !payout.blockedReason;
  const shown = mayShow ? number.shown : null;
  const { currency } = payout.amount;
  const since = payout.takenAt ? formatDateTime(payout.takenAt) : '';

  const { hide } = number;
  useEffect(() => {
    if (!mayShow) hide();
  }, [mayShow, hide]);

  // The button that was pressed is gone: go on where the number is.
  const isShown = shown !== null;
  useEffect(() => {
    if (isShown) numberRef.current?.focus();
  }, [isShown]);

  const take = async () => {
    setBusy(true);
    setError(null);
    const answer: { account?: PayoutAccountNumber } = {};
    const result = await run(async () => {
      answer.account = await manualPayoutsRepository.take(payout.payoutId, takeKey.of('take'));
    });
    setBusy(false);
    if (result.ok && answer.account) {
      takeKey.done();
      // Taken again, the same words are a new answer about a new attempt.
      recordKey.done();
      onTaken(payout.payoutId, answer.account.takenAt);
      number.show(answer.account);
    } else if (result.ok) {
      onChanged(null);
    } else if (isOutOfDate(result.error)) {
      // Nothing was recorded. The key may be of a take whose answer was lost, and the server refuses
      // that one for good once the payout has been put back.
      takeKey.done();
      onChanged({ text: errorText(result.error), bad: true });
    } else if (result.error !== null) {
      setError(errorText(result.error));
    }
  };

  return (
    <li className={panelClass} aria-label={`${payout.providerName}, ${amountText(payout)}`}>
      <div className="flex flex-wrap items-center gap-md">
        <span className={titleClass}>
          <MoneyText amountMinor={payout.amount.amountMinor} currency={currency} />
        </span>
        <span className={bodyClass}>{payout.providerName}</span>
        <span className={mutedClass}>
          {t.kinds[payout.kind]} · {payout.country}
        </span>
      </div>
      <Fact label={t.waitingSince}>{formatDateTime(payout.createdAt)}</Fact>

      {shown ? (
        <div
          ref={numberRef}
          tabIndex={-1}
          role="group"
          aria-label={t.toPay}
          className="flex flex-col gap-sm outline-none"
        >
          <Fact
            label={t.amount}
            copy={plainAmount(payout.amount.amountMinor, exponentOf(currency))}
          >
            <MoneyText amountMinor={payout.amount.amountMinor} currency={currency} />
          </Fact>
          <AccountNumber account={shown.account} country={payout.country} until={shown.until} />
          <Fact label={t.narration} copy={payout.narration}>
            {payout.narration}
          </Fact>
          <p className={bodyClass}>{t.compare}</p>
        </div>
      ) : (
        <Fact label={t.numbers[payout.rail]}>
          {payout.accountMasked} · {payout.institutionName} · {payout.holderName}
        </Fact>
      )}
      <p className={mutedClass}>{t.nameChecks[payout.nameCheck]}</p>
      {payout.note ? <Fact label={t.lastNote}>{payout.note}</Fact> : null}

      {/* Also for whoever has it open: the hold can come after they took it. */}
      {payout.blockedReason ? (
        <p className="text-body-medium text-warning dark:text-warning-dark">
          {t.blocked[payout.blockedReason]}
        </p>
      ) : null}
      {state === 'taken' ? (
        <p className={bodyClass}>
          {fill(t.takenBy, { name: payout.takenByName ?? t.somebody, time: since })}
        </p>
      ) : null}
      {state === 'mine' ? (
        <p className={bodyClass}>
          {payout.takenAt ? fill(t.mineSince, { time: since }) : null}{' '}
          {shown ? null : t.hidden}
        </p>
      ) : null}
      {error ? (
        <p role="alert" className={errorClass}>
          {error}
        </p>
      ) : null}

      {state === 'free' || state === 'mine' ? (
        <p className="text-body-small text-warning dark:text-warning-dark">{t.movesNothing}</p>
      ) : null}
      {state === 'free' ? (
        <div>
          <button
            type="button"
            disabled={busy}
            onClick={() => void take()}
            className={primaryButton}
          >
            {t.takeCta}
          </button>
        </div>
      ) : null}
      {mayShow && !shown ? (
        <div>
          <button
            type="button"
            disabled={busy}
            onClick={() => void take()}
            className={secondaryButton}
          >
            {t.showCta}
          </button>
        </div>
      ) : null}
      {state === 'taken' &&
      mayFinishForOthers &&
      payout.blockedReason !== 'own_payout' &&
      !finishing ? (
        <div>
          <button type="button" onClick={() => setFinishing(true)} className={secondaryButton}>
            {t.finishForCta}
          </button>
        </div>
      ) : null}

      {state === 'mine' || (state === 'taken' && finishing) ? (
        <RecordForm
          payout={payout}
          selfId={selfId}
          onOutcome={(outcome, reference, feeMinor) => setAsking({ outcome, reference, feeMinor })}
        />
      ) : null}
      {asking ? (
        <OutcomeDialog
          payout={payout}
          {...asking}
          selfId={selfId}
          recordKey={recordKey}
          run={run}
          onClose={() => setAsking(null)}
          onDone={(notice) => {
            setAsking(null);
            setFinishing(false);
            number.hide();
            onChanged(notice);
          }}
        />
      ) : null}
    </li>
  );
}

/** The answer cannot be taken back from here, so both names are read once more. */
function NameAnswerDialog({
  account,
  nameSeen,
  matches,
  busy,
  error,
  onClose,
  onConfirm,
}: {
  account: UncheckedPayoutAccount;
  nameSeen: string;
  matches: boolean;
  busy: boolean;
  error: string | null;
  onClose: () => void;
  onConfirm: () => void;
}) {
  const words = matches ? t.accounts.askSame : t.accounts.askOther;
  return (
    <Modal
      open
      onClose={() => {
        if (!busy) onClose();
      }}
      title={words.title}
      closeLabel={dict.common.close}
    >
      <div className="flex flex-col gap-lg">
        <Fact label={fill(t.accounts.belongsTo, { person: account.personName })}>
          {account.holderName}
        </Fact>
        <Fact label={t.accounts.nameSeen}>{nameSeen}</Fact>
        <p className={bodyClass}>{fill(words.body, { name: account.personName })}</p>
        {error ? (
          <p role="alert" className={errorClass}>
            {error}
          </p>
        ) : null}
        <div className="flex flex-wrap gap-md">
          <button type="button" disabled={busy} onClick={onConfirm} className={primaryButton}>
            {busy ? t.saving : words.cta}
          </button>
          <button type="button" disabled={busy} onClick={onClose} className={secondaryButton}>
            {dict.common.cancel}
          </button>
        </div>
      </div>
    </Modal>
  );
}

function UncheckedAccountCard({
  account,
  selfId,
  run,
  onChanged,
}: {
  account: UncheckedPayoutAccount;
  selfId: string;
  run: Run;
  onChanged: (notice: Notice | null) => void;
}) {
  const number = useShownNumber();
  const openKey = useIntentKey();
  const checkKey = useIntentKey();
  const [nameSeen, setNameSeen] = useState('');
  const [asking, setAsking] = useState<{ matches: boolean } | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const own = account.personId === selfId;

  const attempt = async (fn: () => Promise<unknown>): Promise<boolean> => {
    setBusy(true);
    setError(null);
    const result = await run(fn);
    setBusy(false);
    if (result.ok) return true;
    if (isOutOfDate(result.error)) {
      setAsking(null);
      onChanged({ text: errorText(result.error), bad: true });
    } else if (result.error !== null) {
      setError(errorText(result.error));
    }
    return false;
  };

  const open = async () => {
    const opened = await attempt(async () => {
      number.show(await manualPayoutsRepository.openAccount(account.accountId, openKey.of('open')));
    });
    if (opened) openKey.done();
  };

  const check = async (matches: boolean) => {
    const input = { accountId: account.accountId, matches, nameSeen: nameSeen.trim() };
    const checked = await attempt(() =>
      manualPayoutsRepository.checkAccountName(input, checkKey.of(JSON.stringify(input))),
    );
    if (!checked) return;
    checkKey.done();
    setAsking(null);
    setNameSeen('');
    number.hide();
    onChanged({
      text: fill(matches ? t.accounts.same : t.accounts.other, { name: account.personName }),
      bad: false,
    });
  };

  return (
    <li className={panelClass} aria-label={account.personName}>
      <Fact label={fill(t.accounts.belongsTo, { person: account.personName })}>
        {account.holderName}
      </Fact>
      {number.shown ? (
        <>
          <AccountNumber
            account={number.shown.account}
            country={account.country}
            until={number.shown.until}
          />
          <Field label={t.accounts.nameSeen}>
            <input
              type="text"
              autoComplete="off"
              maxLength={NAME_SEEN_MAX}
              value={nameSeen}
              onChange={(e) => setNameSeen(e.target.value)}
              className={inputClass}
            />
          </Field>
        </>
      ) : (
        <Fact label={t.numbers[account.rail]}>
          {account.accountMasked} · {account.institutionName} · {account.country}
        </Fact>
      )}
      {account.waiting.amountMinor > 0 ? (
        <Fact label={t.accounts.waiting}>
          {formatMoney(account.waiting.amountMinor, account.waiting.currency)}
        </Fact>
      ) : null}
      {account.nameCheck === 'failed' ? <p className={bodyClass}>{t.accounts.refused}</p> : null}
      {own ? <p className={bodyClass}>{t.accounts.own}</p> : null}
      {error && !asking ? (
        <p role="alert" className={errorClass}>
          {error}
        </p>
      ) : null}
      <div className="flex flex-wrap gap-md">
        {own ? null : number.shown ? (
          <>
            <button
              type="button"
              disabled={busy || nameSeen.trim().length < NAME_SEEN_MIN}
              onClick={() => setAsking({ matches: true })}
              className={primaryButton}
            >
              {t.accounts.sameCta}
            </button>
            <button
              type="button"
              disabled={busy || nameSeen.trim().length < NAME_SEEN_MIN}
              onClick={() => setAsking({ matches: false })}
              className={secondaryButton}
            >
              {t.accounts.otherCta}
            </button>
          </>
        ) : (
          <button
            type="button"
            disabled={busy}
            onClick={() => void open()}
            className={secondaryButton}
          >
            {t.accounts.openCta}
          </button>
        )}
      </div>
      {asking ? (
        <NameAnswerDialog
          account={account}
          nameSeen={nameSeen.trim()}
          matches={asking.matches}
          busy={busy}
          error={error}
          onClose={() => {
            setAsking(null);
            setError(null);
          }}
          onConfirm={() => void check(asking.matches)}
        />
      ) : null}
    </li>
  );
}

function FinishedPayouts({
  selfId,
  mayFinishForOthers,
  run,
  onChanged,
}: {
  selfId: string;
  mayFinishForOthers: boolean;
  run: Run;
  onChanged: (notice: Notice | null) => void;
}) {
  const [returned, setReturned] = useState<ManualPayout | null>(null);
  const [limit, setLimit] = useState(DONE_FIRST);
  const recordKey = useIntentKey();
  const doneQuery = useQuery({
    queryKey: ['payments', 'by-hand', 'done', limit],
    queryFn: () => manualPayoutsRepository.listDone(limit),
    placeholderData: keepPreviousData,
  });

  const columns: Column<ManualPayout>[] = [
    {
      key: 'when',
      label: t.done.when,
      render: (p) => (p.finishedAt ? formatDateTime(p.finishedAt) : '—'),
    },
    { key: 'provider', label: t.done.provider, render: (p) => p.providerName },
    { key: 'amount', label: t.done.amount, render: (p) => amountText(p) },
    { key: 'reference', label: t.done.reference, render: (p) => p.bankReference ?? '—' },
    {
      key: 'fee',
      label: t.done.fee,
      render: (p) => (p.fee ? formatMoney(p.fee.amountMinor, p.fee.currency) : '—'),
    },
    { key: 'by', label: t.done.by, render: (p) => p.finishedByName ?? '—' },
    {
      key: 'status',
      label: t.done.status,
      render: (p) => (
        <div className="flex flex-wrap items-center gap-sm">
          <StatusChip
            label={(t.done.statuses as Record<string, string>)[p.status] ?? p.status}
            tone={p.status === 'succeeded' ? 'success' : 'warning'}
          />
          {p.status === 'succeeded' && (mayFinishForOthers || p.takenById === selfId) ? (
            <button type="button" onClick={() => setReturned(p)} className={secondaryButton}>
              {t.done.returnedCta}
            </button>
          ) : null}
          {p.note ? <span className={mutedClass}>{p.note}</span> : null}
        </div>
      ),
    },
  ];

  return (
    <>
      {doneQuery.data ? (
        <DataTable
          columns={columns}
          rows={doneQuery.data}
          keyOf={(p) => p.payoutId}
          emptyTitle={t.done.empty}
        />
      ) : doneQuery.isError ? (
        <StateBlock
          variant="error"
          errorMessage={errorText(doneQuery.error)}
          retryLabel={dict.common.retry}
          onRetry={() => void doneQuery.refetch()}
        />
      ) : (
        <StateBlock variant="loading" />
      )}
      {limit < DONE_ALL && (doneQuery.data?.length ?? 0) >= limit ? (
        <div>
          <button type="button" onClick={() => setLimit(DONE_ALL)} className={secondaryButton}>
            {t.done.olderCta}
          </button>
        </div>
      ) : null}
      {returned ? (
        <OutcomeDialog
          payout={returned}
          outcome="returned"
          selfId={selfId}
          recordKey={recordKey}
          run={run}
          onClose={() => setReturned(null)}
          onDone={(notice) => {
            setReturned(null);
            onChanged(notice);
          }}
        />
      ) : null}
    </>
  );
}

const totalsColumns: Column<ManualPayoutTotals>[] = [
  { key: 'currency', label: t.totals.currency, render: (row) => row.currency },
  {
    key: 'waiting',
    label: t.totals.waiting,
    render: (row) => `${row.waitingCount} (${formatMoney(row.waiting.amountMinor, row.currency)})`,
  },
  {
    key: 'paid',
    label: t.totals.paid,
    render: (row) => `${row.paidCount} (${formatMoney(row.paid.amountMinor, row.currency)})`,
  },
  {
    key: 'fees',
    label: t.totals.fees,
    render: (row) => formatMoney(row.fees.amountMinor, row.currency),
  },
  {
    key: 'advanced',
    label: t.totals.advanced,
    render: (row) => formatMoney(row.advanced.amountMinor, row.currency),
  },
];

export function ManualPayouts() {
  const router = useRouter();
  const queryClient = useQueryClient();
  const session = useAdminSession().data;
  const roles = adminRoles(session);
  // The roles staff_manual_payouts and the functions that act on one allow.
  const mayPay = roles !== undefined && can(roles, 'payments.approve');
  const { runSensitive, reauthModal } = useSensitiveAction();
  const [notice, setNotice] = useState<Notice | null>(null);
  const noticeRef = useRef<HTMLParagraphElement>(null);
  const [showDone, setShowDone] = useState(false);

  const totalsQuery = useQuery({
    queryKey: ['payments', 'by-hand', 'totals'],
    queryFn: () => manualPayoutsRepository.totals(),
    enabled: mayPay,
    refetchInterval: READ_AGAIN_MS,
  });
  const used = (totalsQuery.data?.length ?? 0) > 0;
  const openQuery = useQuery({
    queryKey: OPEN_KEY,
    queryFn: () => manualPayoutsRepository.listOpen(),
    enabled: mayPay && used,
    refetchInterval: READ_AGAIN_MS,
  });
  const accountsQuery = useQuery({
    queryKey: ['payments', 'by-hand', 'accounts'],
    queryFn: () => manualPayoutsRepository.listUncheckedAccounts(),
    enabled: mayPay && used,
    refetchInterval: READ_AGAIN_MS,
  });

  // The card that was acted on may be far down the list, or gone from it.
  useEffect(() => {
    if (notice) noticeRef.current?.scrollIntoView({ block: 'center' });
  }, [notice]);

  const failed = totalsQuery.error ?? openQuery.error ?? accountsQuery.error;
  useEffect(() => {
    if (failed && isSessionError(failed)) router.replace('/sign-in');
  }, [failed, router]);

  if (!mayPay || !session || totalsQuery.isPending) return null;
  // No row: not in use in these countries. A read that failed is not that answer, because
  // somebody may be waiting for their money.
  if (!used && !totalsQuery.isError) return null;

  const run: Run = (fn) => runSensitive('payments.approve', fn);
  const changed = (next: Notice | null) => {
    setNotice(next);
    void queryClient.invalidateQueries({ queryKey: ['payments'] });
    void queryClient.invalidateQueries({ queryKey: ['metrics'] });
  };
  const selfId = session.admin.id;
  // The server's own answer, so the card is right before the list is read again, and also when
  // that reading fails. Never the number.
  const taken = (payoutId: string, takenAt: Date | undefined) => {
    queryClient.setQueryData<ManualPayout[]>(OPEN_KEY, (rows) =>
      rows?.map((row) =>
        row.payoutId === payoutId
          ? {
              ...row,
              status: 'submitted' as const,
              takenById: selfId,
              takenByName: session.admin.name,
              takenAt: takenAt ?? row.takenAt,
            }
          : row,
      ),
    );
    changed(null);
  };
  const mayFinishForOthers = roles.includes('super_admin');
  // A refresh that failed keeps what is on screen: somebody may be typing a reference into it.
  const payouts = openQuery.data;
  const stillByHand = totalsQuery.data?.some((row) => row.byHandOn) ?? true;
  const accountsWait = (accountsQuery.data?.length ?? 0) > 0;

  return (
    <section id="by-hand" aria-labelledby="by-hand-title" className="flex flex-col gap-md">
      <h2
        id="by-hand-title"
        className="text-title-large text-ink-primary dark:text-ink-dark-primary"
      >
        {t.title}
      </h2>
      <p className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
        {stillByHand ? t.intro : t.introOver}
      </p>
      <div ref={noticeRef}>
        {/* Always on the page: many screen readers only read out a status that changes. */}
        <p role="status" className={bodyClass}>
          {notice && !notice.bad ? notice.text : null}
        </p>
        {notice?.bad ? (
          <p role="alert" className="text-body-medium text-error dark:text-error-dark">
            {notice.text}
          </p>
        ) : null}
      </div>

      {failed && !isSessionError(failed) ? (
        <StateBlock
          variant="error"
          errorMessage={errorText(failed)}
          retryLabel={dict.common.retry}
          onRetry={() => void queryClient.invalidateQueries({ queryKey: ['payments', 'by-hand'] })}
        />
      ) : null}
      {payouts === undefined ? (
        used && !openQuery.isError ? (
          <StateBlock variant="loading" />
        ) : null
      ) : payouts.length === 0 ? (
        <p className={bodyClass}>{accountsWait ? t.emptyAccountsWait : t.empty}</p>
      ) : (
        <ul className="flex flex-col gap-md">
          {payouts.map((payout) => (
            <PayoutCard
              key={payout.payoutId}
              payout={payout}
              selfId={selfId}
              mayFinishForOthers={mayFinishForOthers}
              run={run}
              onTaken={taken}
              onChanged={changed}
            />
          ))}
        </ul>
      )}

      {accountsQuery.data && accountsQuery.data.length > 0 ? (
        <>
          <h3 className={titleClass}>{t.accounts.title}</h3>
          <p className={mutedClass}>{t.accounts.intro}</p>
          <ul className="flex flex-col gap-md">
            {accountsQuery.data.map((account) => (
              <UncheckedAccountCard
                key={account.accountId}
                account={account}
                selfId={selfId}
                run={run}
                onChanged={changed}
              />
            ))}
          </ul>
        </>
      ) : null}

      {totalsQuery.data && used ? (
        <>
          <DataTable
            columns={totalsColumns}
            rows={totalsQuery.data}
            keyOf={(row) => row.currency}
          />
          <p className={mutedClass}>{t.totals.advancedHint}</p>
          <div>
            <button
              type="button"
              aria-expanded={showDone}
              onClick={() => setShowDone((shown) => !shown)}
              className={secondaryButton}
            >
              {showDone ? t.done.hideCta : t.done.showCta}
            </button>
          </div>
        </>
      ) : null}
      {showDone ? (
        <FinishedPayouts
          selfId={selfId}
          mayFinishForOthers={mayFinishForOthers}
          run={run}
          onChanged={changed}
        />
      ) : null}
      {reauthModal}
    </section>
  );
}
