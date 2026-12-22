'use client';

import { useCallback, useEffect, useState } from 'react';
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
import { TabPanel, Tabs } from './Tabs';
import { TestersTab } from './TestersTab';
import { hasArrived, whoArrives } from './arrival';
import { quiet, strong } from './parts';

const t = dict.meetSafety;
const PAGE = 'meet-safety';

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

  // Kept here and nowhere else: what is open never shows in the address bar or the browser's
  // history.
  const [personId, setPersonId] = useState(() => whoArrives(queryClient));
  const [reportId, setReportId] = useState<string | null>(null);
  const [item, setItem] = useState<MeetWaitingItem | null>(null);
  const [tab, setTab] = useState<Tab>(personId === null ? 'reports' : 'suspensions');
  const [filter, setFilter] = useState<ReportFilter>('open');
  const [notice, setNotice] = useState<Notice | null>(null);
  const waiting = useWaiting(allowed, tab === 'content');
  const bans = useBanRequests(superAdmin);
  useEffect(() => hasArrived(queryClient), [queryClient]);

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

      <Tabs page={PAGE} label={t.title} tabs={tabs} current={tab} onShow={show}>
        {(id) => (
          <>
            {t.tabs[id]}
            {id === 'content' && undecided !== undefined ? ` (${undecided})` : null}
            {id === 'suspensions' && toSign > 0
              ? ` (${t.suspensions.toSign.replace('{n}', String(toSign))})`
              : null}
          </>
        )}
      </Tabs>

      <NoticeLine notice={notice} />

      <TabPanel page={PAGE} current={tab}>
        {tab === 'reports' ? (
          <ReportsTab
            filter={filter}
            viewerId={viewer.accountId}
            onFilter={setFilter}
            onOpen={openReport}
          />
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
      </TabPanel>
    </div>
  );
}
