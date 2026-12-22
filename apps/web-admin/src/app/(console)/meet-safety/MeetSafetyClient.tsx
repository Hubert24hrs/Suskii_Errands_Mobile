'use client';

import { useCallback, useRef, useState, type KeyboardEvent } from 'react';
import { useQueryClient } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { decidedHere } from '@/lib/meetContent';
import { maySign } from '@/lib/meetSuspensions';
import type { MeetWaitingItem } from '@/mocks/types';
import { StateBlock } from '@/components/StateBlock';
import { adminRoles, can, useAdminSession } from '../_shared';
import { ChecklistTab } from './ChecklistTab';
import { NoticeLine, type Notice } from './Confirm';
import { ContentTab, useWaiting } from './ContentTab';
import { ReportsTab, type ReportFilter } from './ReportsTab';
import { ReviewTab } from './ReviewTab';
import { SuspensionsTab, useBanRequests } from './SuspensionsTab';
import { TestersTab } from './TestersTab';
import { quiet, strong } from './parts';

const t = dict.meetSafety;

type Tab = keyof typeof t.tabs;
const MODERATOR_TABS: readonly Tab[] = ['reports', 'review', 'content', 'suspensions'];
const ALL_TABS: readonly Tab[] = [...MODERATOR_TABS, 'checklist', 'testers'];

export function MeetSafetyClient() {
  const queryClient = useQueryClient();
  const sessionQuery = useAdminSession();
  const roles = adminRoles(sessionQuery.data);
  const allowed = roles !== undefined && can(roles, 'meetSafety.read');
  const superAdmin = roles !== undefined && can(roles, 'meetSafety.approve');
  const tabs = superAdmin ? ALL_TABS : MODERATOR_TABS;

  const [tab, setTab] = useState<Tab>('reports');
  const [filter, setFilter] = useState<ReportFilter>('open');
  // Kept here and nowhere else: what is open never shows in the address bar or the browser's
  // history.
  const [reportId, setReportId] = useState<string | null>(null);
  const [item, setItem] = useState<MeetWaitingItem | null>(null);
  const [personId, setPersonId] = useState<string | null>(null);
  const [notice, setNotice] = useState<Notice | null>(null);
  const tabButtons = useRef<Partial<Record<Tab, HTMLButtonElement | null>>>({});
  const waiting = useWaiting(allowed, tab === 'content');
  const bans = useBanRequests(superAdmin);

  const show = useCallback((next: Tab) => {
    setNotice(null);
    setTab(next);
  }, []);

  const openReport = useCallback(
    (id: string) => {
      setReportId(id);
      show('review');
    },
    [show],
  );

  const openPerson = useCallback(
    (accountId: string) => {
      setPersonId(accountId);
      show('suspensions');
    },
    [show],
  );

  const onClosed = useCallback(
    (message: string) => {
      void queryClient.invalidateQueries({ queryKey: ['meet-safety', 'reports'] });
      void queryClient.invalidateQueries({ queryKey: ['meet-safety', 'waiting'] });
      setReportId(null);
      setTab('reports');
      setNotice({ ok: true, text: message });
    },
    [queryClient],
  );

  const onDecided = useCallback(
    (came: Notice) => {
      // Refusing a photo as under 18 opens a report, so both lists may have changed.
      void queryClient.invalidateQueries({ queryKey: ['meet-safety', 'reports'] });
      void queryClient.invalidateQueries({ queryKey: ['meet-safety', 'waiting'] });
      setItem(null);
      setNotice(came);
    },
    [queryClient],
  );

  const onTabKey = (event: KeyboardEvent) => {
    const at = tabs.indexOf(tab);
    const to =
      event.key === 'ArrowRight'
        ? (at + 1) % tabs.length
        : event.key === 'ArrowLeft'
          ? (at - 1 + tabs.length) % tabs.length
          : event.key === 'Home'
            ? 0
            : event.key === 'End'
              ? tabs.length - 1
              : -1;
    if (to < 0) return;
    event.preventDefault();
    show(tabs[to]);
    tabButtons.current[tabs[to]]?.focus();
  };

  if (sessionQuery.isPending) return <StateBlock variant="loading" />;
  if (!allowed) {
    // The nav hides this page from other roles, and the server refuses them anyway.
    return <StateBlock variant="error" errorMessage={dict.errors.ERR_PERMISSION_DENIED} />;
  }
  const viewer = { accountId: sessionQuery.data!.admin.id, superAdmin };
  const undecided = waiting.data?.filter(decidedHere).length;
  const toSign = bans.data?.filter((ban) => maySign(ban, viewer)).length ?? 0;

  return (
    <div className="flex flex-col gap-xl">
      <div className="flex flex-col gap-xs">
        <h1 className={`text-headline-medium ${strong}`}>{t.title}</h1>
        <p className={`max-w-3xl text-body-medium ${quiet}`}>{t.subtitle}</p>
      </div>

      <div
        role="tablist"
        aria-label={t.title}
        onKeyDown={onTabKey}
        className="flex flex-wrap gap-sm border-b border-outline dark:border-outline-dark"
      >
        {tabs.map((id) => (
          <button
            key={id}
            ref={(el) => {
              tabButtons.current[id] = el;
            }}
            type="button"
            role="tab"
            id={`meet-safety-tab-${id}`}
            aria-selected={tab === id}
            aria-controls={`meet-safety-panel-${id}`}
            tabIndex={tab === id ? 0 : -1}
            onClick={() => show(id)}
            className={`min-h-12 border-b-2 px-lg text-label-large transition-colors duration-normal ease-standard ${
              tab === id
                ? `border-brand-primary ${strong}`
                : `border-transparent ${quiet} hover:text-ink-primary dark:hover:text-ink-dark-primary`
            }`}
          >
            {t.tabs[id]}
            {id === 'content' && undecided !== undefined ? ` (${undecided})` : null}
            {id === 'suspensions' && toSign > 0
              ? ` (${t.suspensions.toSign.replace('{n}', String(toSign))})`
              : null}
          </button>
        ))}
      </div>

      <NoticeLine notice={notice} />

      <div
        role="tabpanel"
        id={`meet-safety-panel-${tab}`}
        aria-labelledby={`meet-safety-tab-${tab}`}
        className="flex flex-col gap-lg"
      >
        {tab === 'reports' ? (
          <ReportsTab filter={filter} onFilter={setFilter} onOpen={openReport} />
        ) : tab === 'review' ? (
          <ReviewTab
            reportId={reportId}
            viewer={viewer}
            onBack={() => show('reports')}
            onPerson={openPerson}
            onClosed={onClosed}
          />
        ) : tab === 'suspensions' ? (
          <SuspensionsTab
            bans={bans}
            viewer={viewer}
            accountId={personId}
            onOpen={setPersonId}
          />
        ) : tab === 'checklist' ? (
          <ChecklistTab viewer={viewer} />
        ) : tab === 'testers' ? (
          <TestersTab viewer={viewer} />
        ) : (
          <ContentTab
            query={waiting}
            item={item}
            onOpen={(next) => {
              setNotice(null);
              setItem(next);
            }}
            onReports={() => show('reports')}
            onPerson={openPerson}
            onDecided={onDecided}
          />
        )}
      </div>
    </div>
  );
}
