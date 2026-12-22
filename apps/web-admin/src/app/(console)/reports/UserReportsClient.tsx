'use client';

import { useCallback, useEffect, useMemo, useState } from 'react';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { userReportsRepository } from '@/lib/repositories';
import { groupReports, sortFound } from '@/lib/userReports';
import type { FoundItem } from '@/mocks/types';
import { StateBlock } from '@/components/StateBlock';
import { adminRoles, can, useAdminSession } from '../_shared';
import { NoticeLine, type Notice } from '../meet-safety/Confirm';
import { TabPanel, Tabs } from '../meet-safety/Tabs';
import { quiet, retryLost, strong } from '../meet-safety/parts';
import { FoundTab } from './FoundTab';
import { ReportedTab } from './ReportedTab';

const t = dict.userReports;
const PAGE = 'user-reports';

type Tab = keyof typeof t.tabs;
const TABS: readonly Tab[] = ['reports', 'found'];

function useList<T>(id: Tab, read: () => Promise<T[]>, allowed: boolean, shown: boolean) {
  return useQuery({
    queryKey: [PAGE, id],
    queryFn: read,
    // Read once for its count. Every read of the reports is written to the audit log, so a list is
    // read again each minute only while it is on the screen.
    enabled: allowed,
    refetchInterval: shown ? 60_000 : false,
    refetchOnWindowFocus: shown,
    gcTime: 0,
    retry: retryLost,
  });
}

export function UserReportsClient() {
  const queryClient = useQueryClient();
  const sessionQuery = useAdminSession();
  const roles = adminRoles(sessionQuery.data);
  const allowed = roles !== undefined && can(roles, 'reports.read');

  const [tab, setTab] = useState<Tab>('reports');
  // Kept here and nowhere else: what is open never shows in the address bar or the browser's
  // history.
  const [workKey, setWorkKey] = useState<string | null>(null);
  const [item, setItem] = useState<FoundItem | null>(null);
  const [notice, setNotice] = useState<Notice | null>(null);

  const reports = useList(
    'reports',
    () => userReportsRepository.listReports(),
    allowed,
    tab === 'reports',
  );
  const found = useList(
    'found',
    async () => sortFound(await userReportsRepository.listFound()),
    allowed,
    tab === 'found',
  );
  const works = useMemo(() => reports.data && groupReports(reports.data), [reports.data]);
  const work = works?.find(({ key }) => key === workKey);
  const closedElsewhere = workKey !== null && works !== undefined && work === undefined;

  const show = useCallback((next: Tab) => {
    setNotice(null);
    setTab(next);
  }, []);

  const reload = useCallback(
    () =>
      Promise.all(TABS.map((id) => queryClient.invalidateQueries({ queryKey: [PAGE, id] }))),
    [queryClient],
  );

  const onDecided = useCallback(
    (came: Notice) => {
      setWorkKey(null);
      setItem(null);
      setNotice(came);
      void reload();
    },
    [reload],
  );

  useEffect(() => {
    if (!closedElsewhere) return;
    setWorkKey(null);
    setNotice({ ok: false, text: t.moved });
  }, [closedElsewhere]);

  if (sessionQuery.isPending) return <StateBlock variant="loading" />;
  if (!allowed) {
    // The nav hides this page from other roles, and the server refuses them anyway.
    return <StateBlock variant="error" errorMessage={dict.errors.ERR_PERMISSION_DENIED} />;
  }
  const viewer = {
    accountId: sessionQuery.data!.admin.id,
    superAdmin: roles.includes('super_admin'),
    meetStaff: can(roles, 'meetSafety.act'),
  };
  const counts = { reports: works?.length, found: found.data?.length };

  return (
    <div className="flex flex-col gap-xl">
      <div className="flex flex-col gap-xs">
        <h1 className={`text-headline-medium ${strong}`}>{t.title}</h1>
        <p className={`max-w-3xl text-body-medium ${quiet}`}>{t.subtitle}</p>
      </div>

      <Tabs page={PAGE} label={t.title} tabs={TABS} current={tab} onShow={show}>
        {(id) => (
          <>
            {t.tabs[id]}
            {counts[id] === undefined ? null : ` (${counts[id]})`}
          </>
        )}
      </Tabs>

      <NoticeLine notice={notice} />

      <TabPanel page={PAGE} current={tab}>
        {tab === 'reports' ? (
          <ReportedTab
            query={reports}
            works={works ?? []}
            work={work}
            viewer={viewer}
            onOpen={(key) => {
              setNotice(null);
              setWorkKey(key);
            }}
            onChanged={reload}
            onDecided={onDecided}
          />
        ) : (
          <FoundTab
            query={found}
            item={item}
            onOpen={(next) => {
              setNotice(null);
              setItem(next);
            }}
            onDecided={onDecided}
          />
        )}
      </TabPanel>
    </div>
  );
}
