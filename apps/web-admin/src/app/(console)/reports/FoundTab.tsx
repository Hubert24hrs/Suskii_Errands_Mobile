'use client';

// What our filter found in what people wrote about errands and meet-ups. All of it can be read by
// the people it was for while it waits here.

import { useEffect, useRef, useState } from 'react';
import type { UseQueryResult } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { isAppError, userReportsRepository } from '@/lib/repositories';
import { findingTexts, isUrgentFound, refusalOf, removalOf, toldOf } from '@/lib/userReports';
import type { CaseDetail, FoundItem } from '@/mocks/types';
import { CopyButton } from '@/components/CopyButton';
import type { Column } from '@/components/DataTable';
import { StatusChip } from '@/components/StatusChip';
import { formatDateTime } from '../_shared';
import {
  ConfirmBox,
  NoticeLine,
  refusalText,
  useDecision,
  useQuestion,
  type Notice,
} from '../meet-safety/Confirm';
import { Fact, Panel, plainButton, quiet, strong, useServerNow } from '../meet-safety/parts';
import { reasonWord, word } from '../meet-safety/words';
import { Choices, effectText } from './Choices';
import { Opener, Queue } from './Queue';
import { What, Who, WithCase } from './What';

const t = dict.userReports;
const shared = dict.meetSafety;

const kindWord = (kind: string) => word(t.kinds, kind);
const whyTexts = (item: FoundItem) =>
  findingTexts(item.findings, t.why, (code) =>
    shared.content.why.reported.replace('{reason}', reasonWord(code)),
  );
const urgentChip = (item: FoundItem) =>
  isUrgentFound(item) ? <StatusChip label={shared.urgent} tone="error" /> : null;

export function FoundTab({
  query,
  item,
  onOpen,
  onDecided,
}: {
  query: UseQueryResult<FoundItem[]>;
  /** The one that is open. Kept by the page, so it is still open after a look at the other tab. */
  item: FoundItem | null;
  onOpen: (item: FoundItem | null) => void;
  onDecided: (notice: Notice) => void;
}) {
  if (item) {
    return (
      <Found
        key={item.caseId}
        item={item}
        onBack={() => onOpen(null)}
        onDecided={onDecided}
      />
    );
  }

  const columns: Column<FoundItem>[] = [
    {
      key: 'what',
      label: t.found.columns.what,
      render: (row) => (
        <Opener onOpen={() => onOpen(row)} chips={urgentChip(row)}>
          {kindWord(row.kind)}
        </Opener>
      ),
    },
    {
      key: 'why',
      label: t.found.columns.why,
      render: (row) => (
        <ul className="flex flex-col gap-xs">
          {whyTexts(row).map((why) => (
            <li key={why}>{why}</li>
          ))}
        </ul>
      ),
    },
    {
      key: 'when',
      label: t.found.columns.when,
      render: (row) => formatDateTime(row.createdAt),
    },
  ];

  return (
    <Queue
      query={query}
      intro={t.found.intro}
      columns={columns}
      rows={query.data ?? []}
      keyOf={(row) => row.caseId}
      empty={t.found.empty}
      onOpen={onOpen}
    />
  );
}

function Found({
  item,
  onBack,
  onDecided,
}: {
  item: FoundItem;
  onBack: () => void;
  onDecided: (notice: Notice) => void;
}) {
  const headingRef = useRef<HTMLHeadingElement>(null);
  useEffect(() => headingRef.current?.focus(), []);
  const words = shared.content;

  return (
    <div className="flex flex-col gap-lg">
      <div>
        <button type="button" className={plainButton} onClick={onBack}>
          {t.found.back}
        </button>
      </div>

      <div className="flex flex-col gap-md">
        <div className="flex flex-wrap items-center gap-sm">
          <h2
            ref={headingRef}
            tabIndex={-1}
            className={`text-headline-small outline-none ${strong}`}
          >
            {kindWord(item.kind)}
          </h2>
          {urgentChip(item)}
        </div>
        <p className={`text-body-medium ${quiet}`}>
          {t.found.foundOn.replace('{date}', formatDateTime(item.createdAt))}
        </p>
        <div className="flex flex-wrap items-center gap-md">
          <dl className="min-w-0">
            <Fact name={words.caseNumber}>{item.caseId}</Fact>
          </dl>
          <CopyButton
            text={item.caseId}
            label={words.copyCase}
            copiedLabel={dict.common.copied}
            className={plainButton}
          />
        </div>
      </div>

      <Panel title={words.whyTitle}>
        <ul className={`flex list-disc flex-col gap-xs pl-xl text-body-large ${strong}`}>
          {whyTexts(item).map((why) => (
            <li key={why}>{why}</li>
          ))}
        </ul>
        {item.findings.some(({ inPlaceNote }) => inPlaceNote) ? (
          <p className={`text-body-large ${strong}`}>{t.why.placeNote}</p>
        ) : null}
      </Panel>

      <WithCase caseId={item.caseId}>
        {(detail) => (
          <>
            <What content={detail.content} takenDown={detail.takenDown} />
            <Who
              title={t.person.writer}
              name={detail.content.kind === 'meetup' ? detail.content.hostName : undefined}
              accountId={item.authorId}
              country={detail.authorCountry}
              nobody={shared.review.person.deleted}
            />
            <Decide detail={detail} onDecided={onDecided} />
          </>
        )}
      </WithCase>
    </div>
  );
}

type Decision = 'allow' | 'remove';

function Decide({
  detail,
  onDecided,
}: {
  detail: CaseDetail;
  onDecided: (notice: Notice) => void;
}) {
  const now = useServerNow();
  const { decide, busy, codePrompt } = useDecision('reports.act');
  const { open, ask, cancel } = useQuestion<Decision>();
  const [notice, setNotice] = useState<Notice | null>(null);
  const removal = removalOf(detail, now);

  const send = async (decision: Decision) => {
    setNotice(null);
    const result = await decide(decision, (key) =>
      userReportsRepository.decideCase(detail.caseId, decision === 'remove', key),
    );
    if (result.ok) {
      onDecided({ ok: true, text: t.decisions[decision].doneFound });
      return;
    }
    const refusal = isAppError(result.error) ? refusalOf(result.error) : undefined;
    if (refusal === 'childWaits' || refusal === 'sentUp') {
      onDecided({ ok: false, text: t.nowReported });
    } else if (refusal === 'moved' || isAppError(result.error, 'ERR_MODERATION_CASE_NOT_FOUND')) {
      onDecided({ ok: false, text: t.moved });
    } else {
      setNotice({ ok: false, text: refusalText(result.error) });
    }
  };

  return (
    <Panel title={shared.review.actions.title}>
      <NoticeLine notice={notice} />
      <p className={`text-body-medium ${quiet}`}>{shared.content.decisions.hint}</p>
      <Choices
        choices={['allow', 'remove']}
        removal={removal}
        asked={open}
        busy={busy}
        onAsk={(decision, event) => {
          setNotice(null);
          ask(decision, event);
        }}
      />
      {open ? (
        <ConfirmBox
          key={open}
          title={t.decisions[open].confirm}
          rows={[
            [shared.content.whatHappens, effectText(open, removal)],
            [t.hears, t.told[toldOf(detail, open === 'remove')]],
          ]}
          danger={open === 'remove'}
          busy={busy}
          onConfirm={() => void send(open)}
          onCancel={cancel}
        />
      ) : null}
      {codePrompt}
    </Panel>
  );
}
