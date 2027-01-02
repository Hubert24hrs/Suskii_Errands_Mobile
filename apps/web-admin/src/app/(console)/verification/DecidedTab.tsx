'use client';

// What was decided lately, and the way back from an approval. An ID is opened first, because its two
// halves hang together; any other step is asked about right here.

import { useRef, useState } from 'react';
import { dict } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import { idHalfOf, suspendedNow } from '@/lib/idCase';
import { ID_REASONS, canBeTakenBack, type IdReason } from '@/lib/kycReasons';
import { isAppError, verificationRepository } from '@/lib/repositories';
import type { DecidedStep } from '@/mocks/types';
import { DataTable, type Column } from '@/components/DataTable';
import { StatusChip } from '@/components/StatusChip';
import { countryName, formatDateTime } from '../_shared';
import { secondaryButton } from '../_form';
import type { Notice } from '../meet-safety/Confirm';
import { plainButton, quiet } from '../meet-safety/parts';
import { useStepUp } from '../meet-safety/useStepUp';
import { ReasonDialog } from './ReasonDialog';
import { TakeBackEffects, takeBackTitle } from './TakeBackEffects';
import { reasonText } from './IdCaseDrawer';
import { refusalText } from './useIdDesk';

const t = dict.verification.decided;
const words = dict.verification;

export function stepName(stepKind: string): string {
  return (words.stepKinds as Record<string, string>)[stepKind] ?? stepKind;
}

export function DecidedTab({
  steps,
  hasMore,
  loading,
  onMore,
  mayReview,
  superAdmin,
  onOpenId,
  onTakenBack,
}: {
  steps: DecidedStep[];
  hasMore: boolean;
  loading: boolean;
  onMore: () => void;
  mayReview: boolean;
  /** Only they take back the approval of a suspended provider's number. */
  superAdmin: boolean;
  /** Opens the person's ID, and asks there about taking this approval back. */
  onOpenId: (step: DecidedStep, takeBack: boolean) => void;
  onTakenBack: (notice: Notice) => void;
}) {
  const { run, codePrompt } = useStepUp('verification.take_back');
  const [asked, setAsked] = useState<DecidedStep | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string>();
  const keys = useRef<Record<string, string>>({});
  /** The one that is asked about now: an answer can come after the dialog was closed. */
  const current = useRef<DecidedStep | null>(null);

  const ask = (step: DecidedStep | null) => {
    current.current = step;
    setError(undefined);
    setAsked(step);
  };

  const name = (step: DecidedStep) => step.personName ?? dict.common.noName;

  /** Beside the number of a suspended provider, which has another rule than the rest of the list. */
  const suspensionNote = (step: DecidedStep) => {
    const until = suspendedNow(step);
    if (!until) return null;
    const text = superAdmin ? words.suspended.listed : words.suspended.kept;
    return (
      <span className={`text-body-small ${quiet}`}>
        {text.replace('{date}', formatDateTime(until))}
      </span>
    );
  };

  const takeBack = async (step: DecidedStep, reason: IdReason) => {
    const press = `${step.stepId}:${step.reviewedAt}:${reason}`;
    const key = (keys.current[press] ??= newIdempotencyKey());
    setBusy(true);
    setError(undefined);
    const result = await run(() =>
      verificationRepository.takeBack(step.stepId, step.reviewedAt, reason, key),
    );
    setBusy(false);
    const open = current.current === step;
    if (!result.ok && open && !isAppError(result.error, 'ERR_DECIDED_AGAIN')) {
      setError(refusalText(result.error));
      return;
    }
    if (open) ask(null);
    if (result.ok) {
      delete keys.current[press];
      onTakenBack({ ok: true, text: words.takeBack.done.replace('{name}', () => name(step)) });
    } else {
      onTakenBack({ ok: false, text: `${name(step)}: ${refusalText(result.error)}` });
    }
  };

  const columns: Column<DecidedStep>[] = [
    { key: 'person', label: words.id.columns.person, render: name },
    { key: 'what', label: t.columns.what, render: (step) => stepName(step.stepKind) },
    { key: 'country', label: words.columns.country, render: (step) => countryName(step.country) },
    {
      key: 'decision',
      label: t.columns.decision,
      render: (step) => (
        <span className="flex flex-wrap items-center gap-sm">
          <StatusChip
            label={words.statuses[step.decision]}
            tone={step.decision === 'approved' ? 'success' : 'error'}
          />
          {step.decision === 'rejected' ? reasonText(step.reasonKey) : null}
          {suspensionNote(step)}
        </span>
      ),
    },
    { key: 'by', label: t.columns.by, render: (step) => step.reviewerName ?? t.nobody },
    {
      key: 'when',
      label: t.columns.when,
      render: (step) => formatDateTime(new Date(step.reviewedAt)),
    },
    {
      key: 'actions',
      label: words.columns.actions,
      render: (step) => {
        const ofId = idHalfOf(step.stepKind) !== undefined;
        const canTakeBack =
          mayReview &&
          step.decision === 'approved' &&
          canBeTakenBack(step.stepKind) &&
          (superAdmin || !suspendedNow(step));
        return (
          <div className="flex flex-wrap gap-sm">
            {ofId ? (
              <button
                type="button"
                onClick={() => onOpenId(step, false)}
                className={secondaryButton}
              >
                {words.openCta}
              </button>
            ) : null}
            {canTakeBack ? (
              <button
                type="button"
                onClick={() => (ofId ? onOpenId(step, true) : ask(step))}
                className={secondaryButton}
              >
                {words.takeBack.cta}
              </button>
            ) : null}
          </div>
        );
      },
    },
  ];

  return (
    <div className="flex flex-col gap-lg">
      <p className={`max-w-3xl text-body-medium ${quiet}`}>{t.intro}</p>
      <DataTable
        columns={columns}
        rows={steps}
        keyOf={(step) => step.stepId}
        emptyTitle={t.empty}
      />
      {hasMore ? (
        <div>
          <button type="button" disabled={loading} onClick={onMore} className={plainButton}>
            {dict.common.loadMore}
          </button>
        </div>
      ) : null}
      <ReasonDialog
        open={asked !== null}
        title={words.takeBack.cta}
        intro={asked ? takeBackTitle(stepName(asked.stepKind), name(asked)) : ''}
        reasons={ID_REASONS}
        confirmLabel={words.takeBack.confirm}
        busy={busy}
        error={error}
        onConfirm={(reason) => {
          if (asked) void takeBack(asked, reason);
        }}
        onClose={() => ask(null)}
        effects={() => <TakeBackEffects standing={words.takeBack.otherStep} />}
      />
      {codePrompt}
    </div>
  );
}
