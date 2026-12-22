'use client';

// Admin user management (super admin only — the mock enforces
// adminUsers.read / adminUsers.manage server-side). Non-super-admins see
// the gate note and nothing else. Every mutation is sensitive: reauth
// within 5 minutes via useSensitiveAction, one idempotency key per intent.

import { useEffect, useRef, useState } from 'react';
import { useRouter } from 'next/navigation';
import { useQuery, useQueryClient } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import {
  adminUsersRepository,
  changesNeedSecondApproval,
  onboardingRepository,
} from '@/lib/repositories';
import { staffScopeProblem } from '@/lib/access';
import type { AdminRole, AdminUser } from '@/mocks/types';
import { DataTable, type Column } from '@/components/DataTable';
import { Drawer } from '@/components/Drawer';
import { Modal } from '@/components/Modal';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import {
  countryName,
  errorText,
  formatDateTime,
  isSessionError,
  roleLabel,
  useAdminSession,
} from '../_shared';
import { useSensitiveAction } from '../config/useSensitiveAction';

// The owner's role first, then the per-country administrator, then the specialist roles.
const ROLES: AdminRole[] = [
  'super_admin',
  'country_admin',
  ...(Object.keys(dict.roles) as AdminRole[]).filter(
    (r) => r !== 'super_admin' && r !== 'country_admin',
  ),
];

/** "Super admin (owner, all countries)" and "Country admin (…)" spelt out; the rest as is. */
function roleOptionLabel(role: AdminRole): string {
  return (dict.adminUsers.roleOptions as Partial<Record<AdminRole, string>>)[role] ?? roleLabel(role);
}

/** The countries a staff member works in, as the table shows them. */
function scopeText(admin: AdminUser): string {
  const roles = admin.roles ?? [admin.role];
  if (roles.includes('super_admin') || !admin.countryScope || admin.countryScope.length === 0) {
    return dict.adminUsers.scope.all;
  }
  return admin.countryScope.map(countryName).join(', ');
}

function sameScope(a: readonly string[], b: readonly string[]): boolean {
  return a.length === b.length && [...a].sort().join(',') === [...b].sort().join(',');
}

function ScopePicker({
  idPrefix,
  countries,
  value,
  onChange,
  showRequired,
}: {
  idPrefix: string;
  countries: Array<{ code: string; name: string }>;
  value: string[];
  onChange: (next: string[]) => void;
  showRequired: boolean;
}) {
  return (
    <fieldset className="flex flex-col gap-xs">
      <legend className={labelClasses}>{dict.adminUsers.scope.label}</legend>
      <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
        {dict.adminUsers.scope.hint}
      </p>
      <div className="flex flex-wrap gap-md">
        {countries.map((c) => {
          const id = `${idPrefix}-${c.code}`;
          const checked = value.includes(c.code);
          return (
            <label key={c.code} htmlFor={id} className="flex items-center gap-xs text-body-medium text-ink-primary dark:text-ink-dark-primary">
              <input
                id={id}
                type="checkbox"
                checked={checked}
                onChange={() =>
                  onChange(checked ? value.filter((v) => v !== c.code) : [...value, c.code])
                }
              />
              {`${c.name} (${c.code})`}
            </label>
          );
        })}
      </div>
      {showRequired ? (
        <p role="alert" className="text-body-small text-error dark:text-error-dark">
          {dict.adminUsers.scope.required}
        </p>
      ) : null}
    </fieldset>
  );
}

const inputClasses =
  'w-full rounded-md border border-outline bg-surface-raised px-md py-sm text-body-large text-ink-primary outline-none transition-colors duration-normal ease-standard focus:border-brand-primary dark:border-outline-dark dark:bg-surface-dark-raised dark:text-ink-dark-primary';
const labelClasses = 'text-label-large text-ink-primary dark:text-ink-dark-primary';
const primaryButton =
  'rounded-md bg-brand-primary px-lg py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50';
const secondaryButton =
  'rounded-md border border-outline px-lg py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted disabled:opacity-50 dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted';
const dangerButton =
  'rounded-md border border-error px-lg py-sm text-label-large text-error transition-colors duration-normal ease-standard hover:bg-error/10 disabled:opacity-50 dark:border-error-dark dark:text-error-dark dark:hover:bg-error-dark/20';

function mfaChip(admin: AdminUser) {
  return (
    <StatusChip
      label={admin.mfaEnrolled ? dict.adminUsers.mfa.enrolled : dict.adminUsers.mfa.notEnrolled}
      tone={admin.mfaEnrolled ? 'success' : 'neutral'}
    />
  );
}

function statusChip(admin: AdminUser) {
  return (
    <StatusChip
      label={admin.active ? dict.adminUsers.statuses.active : dict.adminUsers.statuses.deactivated}
      tone={admin.active ? 'success' : 'error'}
    />
  );
}

export function AdminUsersClient() {
  const router = useRouter();
  const queryClient = useQueryClient();
  const sessionQuery = useAdminSession();
  const role = sessionQuery.data?.admin.role;

  const [selectedId, setSelectedId] = useState<string | null>(null);
  const [deactivateTarget, setDeactivateTarget] = useState<AdminUser | null>(null);
  const [inviteOpen, setInviteOpen] = useState(false);
  const [inviteName, setInviteName] = useState('');
  const [inviteEmail, setInviteEmail] = useState('');
  const [inviteRole, setInviteRole] = useState<AdminRole>('support_agent');
  const [inviteScope, setInviteScope] = useState<string[]>([]);
  const [drawerRole, setDrawerRole] = useState<AdminRole | ''>('');
  const [drawerScope, setDrawerScope] = useState<string[] | null>(null);
  const [scopeTouched, setScopeTouched] = useState(false);
  const [actionError, setActionError] = useState<string | null>(null);
  // Against the real backend every access change waits for a second super admin.
  const [notice, setNotice] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  // One key per intent; the fingerprint (inputs) is part of the key name so
  // changing an input starts a fresh intent, and keys drop after success.
  const intentKeys = useRef<Record<string, string>>({});
  const keyFor = (name: string) => (intentKeys.current[name] ??= newIdempotencyKey());
  const dropKey = (name: string) => {
    delete intentKeys.current[name];
  };

  const { runSensitive, reauthModal } = useSensitiveAction();

  const isSuperAdmin = role === 'super_admin';
  const adminsQuery = useQuery({
    queryKey: ['adminUsers'],
    queryFn: () => adminUsersRepository.listAdmins(),
    enabled: isSuperAdmin,
    retry: false,
  });

  // Countries a country admin can be given: the ones accounts can be opened in.
  const countriesQuery = useQuery({
    queryKey: ['onboarding', 'countries'],
    queryFn: () => onboardingRepository.listCountries(),
    enabled: isSuperAdmin,
    staleTime: 5 * 60_000,
  });

  useEffect(() => {
    if (adminsQuery.error && isSessionError(adminsQuery.error)) {
      router.replace('/sign-in');
    }
  }, [adminsQuery.error, router]);

  const refresh = () => void queryClient.invalidateQueries({ queryKey: ['adminUsers'] });

  const run = async (fn: () => Promise<unknown>, onSuccess?: () => void) => {
    setBusy(true);
    setActionError(null);
    const result = await runSensitive('adminUsers.manage', fn);
    if (result.ok) {
      onSuccess?.();
      setNotice(changesNeedSecondApproval ? dict.common.sentForApproval : null);
      refresh();
    } else if (result.error != null) {
      // Includes the mock's self-change / self-deactivate ERR_INVALID_STATE.
      setActionError(errorText(result.error));
    }
    setBusy(false);
  };

  const closeDialogs = () => {
    setDeactivateTarget(null);
    setInviteOpen(false);
    setActionError(null);
  };

  const sendInvite = () => {
    const name = inviteName.trim();
    const email = inviteEmail.trim();
    if (name === '' || email === '') return;
    setScopeTouched(true);
    if (staffScopeProblem(inviteRole, inviteScope)) return;
    const scope = inviteRole === 'country_admin' ? [...inviteScope].sort() : undefined;
    const keyName = `invite:${email.toLowerCase()}:${inviteRole}:${(scope ?? []).join(',')}`;
    void run(
      () =>
        adminUsersRepository.invite(
          { name, email, role: inviteRole, countryScope: scope },
          keyFor(keyName),
        ),
      () => {
        dropKey(keyName);
        setInviteOpen(false);
        setInviteName('');
        setInviteEmail('');
        setInviteRole('support_agent');
        setInviteScope([]);
        setScopeTouched(false);
      },
    );
  };

  const drawerScopeFor = (admin: AdminUser) => drawerScope ?? admin.countryScope ?? [];

  const roleChangePending = (admin: AdminUser) => {
    const nextRole = drawerRole === '' ? admin.role : drawerRole;
    if (nextRole !== admin.role) return true;
    return nextRole === 'country_admin' && !sameScope(drawerScopeFor(admin), admin.countryScope ?? []);
  };

  const changeRole = (admin: AdminUser) => {
    if (!roleChangePending(admin)) return;
    const nextRole = drawerRole === '' ? admin.role : drawerRole;
    setScopeTouched(true);
    const scope = [...drawerScopeFor(admin)].sort();
    if (staffScopeProblem(nextRole, scope)) return;
    const sendScope = nextRole === 'country_admin' ? scope : undefined;
    const keyName = `role:${admin.id}:${nextRole}:${(sendScope ?? []).join(',')}`;
    void run(
      () => adminUsersRepository.changeRole(admin.id, nextRole, keyFor(keyName), sendScope),
      () => {
        dropKey(keyName);
        setScopeTouched(false);
      },
    );
  };

  const toggleActive = (admin: AdminUser) => {
    const next = !admin.active;
    const keyName = `active:${admin.id}:${next}`;
    void run(
      () => adminUsersRepository.setActive(admin.id, next, keyFor(keyName)),
      () => dropKey(keyName),
    );
  };

  const enforceMfa = (admin: AdminUser) => {
    const keyName = `mfa:${admin.id}`;
    void run(
      () => adminUsersRepository.enforceMfa(admin.id, keyFor(keyName)),
      () => dropKey(keyName),
    );
  };

  if (sessionQuery.isPending) {
    return <StateBlock variant="loading" />;
  }

  // The whole page is super-admin only.
  if (!isSuperAdmin) {
    return (
      <StateBlock variant="empty" emptyTitle={dict.adminUsers.superAdminOnlyNote} />
    );
  }

  if (adminsQuery.isPending) {
    return <StateBlock variant="loading" />;
  }
  if (adminsQuery.isError) {
    return (
      <StateBlock
        variant="error"
        errorMessage={errorText(adminsQuery.error)}
        retryLabel={dict.common.retry}
        onRetry={() => void adminsQuery.refetch()}
      />
    );
  }

  const selected = adminsQuery.data.find((a) => a.id === selectedId);
  const scopeCountries = (() => {
    const list = (countriesQuery.data ?? []).map((c) => ({ code: c.code, name: c.name }));
    // A country already in somebody's scope stays visible even if it is no longer beta or live.
    for (const code of selected?.countryScope ?? []) {
      if (!list.some((c) => c.code === code)) list.push({ code, name: countryName(code) });
    }
    return list;
  })();
  const drawerEffectiveRole: AdminRole | undefined = selected
    ? drawerRole === '' ? selected.role : drawerRole
    : undefined;

  const columns: Column<AdminUser>[] = [
    { key: 'name', label: dict.adminUsers.columns.name },
    { key: 'email', label: dict.adminUsers.columns.email },
    {
      key: 'role',
      label: dict.adminUsers.columns.role,
      render: (admin) => roleLabel(admin.role),
    },
    {
      key: 'countries',
      label: dict.adminUsers.columns2.countries,
      render: (admin) => scopeText(admin),
    },
    {
      key: 'mfa',
      label: dict.adminUsers.columns.mfa,
      render: (admin) => mfaChip(admin),
    },
    {
      key: 'status',
      label: dict.adminUsers.columns.status,
      render: (admin) => statusChip(admin),
    },
  ];

  return (
    <div className="flex flex-col gap-xl">
      <div className="flex flex-wrap items-center justify-between gap-md">
        <h1 className="text-headline-medium text-ink-primary dark:text-ink-dark-primary">
          {dict.adminUsers.title}
        </h1>
        <button
          type="button"
          onClick={() => {
            setActionError(null);
            setInviteOpen(true);
          }}
          className={primaryButton}
        >
          {dict.adminUsers.invite.cta}
        </button>
      </div>

      <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
        {dict.adminUsers.mfa.enforceNote}
      </p>

      {notice ? (
        <p
          role="status"
          className="rounded-md border border-outline bg-surface-raised px-lg py-md text-body-medium text-ink-primary dark:border-outline-dark dark:bg-surface-dark-raised dark:text-ink-dark-primary"
        >
          {notice}
        </p>
      ) : null}


      <DataTable
        columns={columns}
        rows={adminsQuery.data}
        keyOf={(a) => a.id}
        emptyTitle={dict.common.emptyGeneric}
        onRowClick={(admin) => {
          setActionError(null);
          setDrawerRole('');
          setDrawerScope(null);
          setScopeTouched(false);
          setSelectedId(admin.id);
        }}
      />

      {actionError !== null && selectedId === null && !inviteOpen ? (
        <p role="alert" className="text-body-medium text-error dark:text-error-dark">
          {actionError}
        </p>
      ) : null}

      <Drawer
        open={selected !== undefined}
        onClose={() => setSelectedId(null)}
        title={selected?.name ?? ''}
        closeLabel={dict.common.close}
      >
        {selected ? (
          <div className="flex flex-col gap-lg">
            <div className="flex flex-col gap-sm">
              <p className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
                {selected.email}
              </p>
              <div className="flex flex-wrap gap-sm">
                {statusChip(selected)}
                {mfaChip(selected)}
              </div>
              <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                {formatDateTime(selected.createdAt)}
              </p>
              <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                {`${dict.adminUsers.scope.label}: ${scopeText(selected)}`}
              </p>
            </div>

            <div className="flex flex-col gap-xs">
              <label htmlFor="drawer-role" className={labelClasses}>
                {dict.adminUsers.columns.role}
              </label>
              <div className="flex flex-wrap items-center gap-sm">
                <select
                  id="drawer-role"
                  value={drawerRole === '' ? selected.role : drawerRole}
                  onChange={(e) => {
                    setDrawerRole(e.target.value as AdminRole);
                    setScopeTouched(false);
                  }}
                  className={inputClasses}
                >
                  {ROLES.map((r) => (
                    <option key={r} value={r}>
                      {roleOptionLabel(r)}
                    </option>
                  ))}
                </select>
              </div>
              {drawerEffectiveRole === 'country_admin' ? (
                <ScopePicker
                  idPrefix="drawer-scope"
                  countries={scopeCountries}
                  value={drawerScopeFor(selected)}
                  onChange={(next) => setDrawerScope(next)}
                  showRequired={
                    scopeTouched && staffScopeProblem('country_admin', drawerScopeFor(selected)) !== null
                  }
                />
              ) : null}
              <button
                type="button"
                disabled={busy || !roleChangePending(selected)}
                onClick={() => changeRole(selected)}
                className={`${secondaryButton} w-fit`}
              >
                {drawerEffectiveRole === 'country_admin'
                  ? dict.adminUsers.saveScopeCta
                  : dict.adminUsers.changeRoleCta}
              </button>
            </div>

            {!selected.mfaEnrolled && !changesNeedSecondApproval ? (
              <button
                type="button"
                disabled={busy}
                onClick={() => enforceMfa(selected)}
                className={`${secondaryButton} w-fit`}
              >
                {dict.adminUsers.mfa.enforceCta}
              </button>
            ) : null}

            <div>
              <button
                type="button"
                disabled={busy}
                onClick={() => {
                  setActionError(null);
                  if (selected.active) setDeactivateTarget(selected);
                  else toggleActive(selected);
                }}
                className={selected.active ? dangerButton : primaryButton}
              >
                {selected.active ? dict.adminUsers.deactivateCta : dict.adminUsers.activateCta}
              </button>
            </div>

            {actionError !== null && deactivateTarget === null ? (
              <p role="alert" className="text-body-medium text-error dark:text-error-dark">
                {actionError}
              </p>
            ) : null}
          </div>
        ) : null}
      </Drawer>

      <Modal
        open={deactivateTarget !== null}
        onClose={closeDialogs}
        title={dict.adminUsers.deactivateCta}
        closeLabel={dict.common.close}
      >
        <div className="flex flex-col gap-lg">
          <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
            {dict.adminUsers.deactivateNote}
          </p>
          {actionError !== null ? (
            <p role="alert" className="text-body-small text-error dark:text-error-dark">
              {actionError}
            </p>
          ) : null}
          <div className="flex flex-wrap gap-md">
            <button
              type="button"
              disabled={busy}
              onClick={() => {
                const target = deactivateTarget;
                if (!target) return;
                const next = false;
                const keyName = `active:${target.id}:${next}`;
                void run(
                  () => adminUsersRepository.setActive(target.id, next, keyFor(keyName)),
                  () => {
                    dropKey(keyName);
                    setDeactivateTarget(null);
                  },
                );
              }}
              className={dangerButton}
            >
              {dict.adminUsers.deactivateCta}
            </button>
            <button
              type="button"
              onClick={closeDialogs}
              className={secondaryButton}
            >
              {dict.common.cancel}
            </button>
          </div>
        </div>
      </Modal>

      <Modal
        open={inviteOpen}
        onClose={closeDialogs}
        title={dict.adminUsers.invite.title}
        closeLabel={dict.common.close}
      >
        <form
          className="flex flex-col gap-lg"
          onSubmit={(e) => {
            e.preventDefault();
            sendInvite();
          }}
        >
          {changesNeedSecondApproval ? (
            <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
              {dict.adminUsers.mfa.liveInviteNote}
            </p>
          ) : null}
          <div className="flex flex-col gap-xs">
            <label htmlFor="invite-name" className={labelClasses}>
              {dict.adminUsers.invite.nameLabel}
            </label>
            <input
              id="invite-name"
              type="text"
              value={inviteName}
              onChange={(e) => setInviteName(e.target.value)}
              className={inputClasses}
            />
          </div>
          <div className="flex flex-col gap-xs">
            <label htmlFor="invite-email" className={labelClasses}>
              {dict.adminUsers.invite.emailLabel}
            </label>
            <input
              id="invite-email"
              type="email"
              value={inviteEmail}
              onChange={(e) => setInviteEmail(e.target.value)}
              className={inputClasses}
            />
          </div>
          <div className="flex flex-col gap-xs">
            <label htmlFor="invite-role" className={labelClasses}>
              {dict.adminUsers.invite.roleLabel}
            </label>
            <select
              id="invite-role"
              value={inviteRole}
              onChange={(e) => {
                setInviteRole(e.target.value as AdminRole);
                setScopeTouched(false);
              }}
              className={inputClasses}
            >
              {ROLES.map((r) => (
                <option key={r} value={r}>
                  {roleOptionLabel(r)}
                </option>
              ))}
            </select>
          </div>
          {inviteRole === 'country_admin' ? (
            <ScopePicker
              idPrefix="invite-scope"
              countries={(countriesQuery.data ?? []).map((c) => ({ code: c.code, name: c.name }))}
              value={inviteScope}
              onChange={setInviteScope}
              showRequired={inviteScope.length === 0}
            />
          ) : null}
          {actionError !== null ? (
            <p role="alert" className="text-body-small text-error dark:text-error-dark">
              {actionError}
            </p>
          ) : null}
          <div className="flex flex-wrap gap-md">
            <button
              type="submit"
              disabled={
                busy ||
                inviteName.trim() === '' ||
                inviteEmail.trim() === '' ||
                (inviteRole === 'country_admin' && inviteScope.length === 0)
              }
              className={primaryButton}
            >
              {dict.adminUsers.invite.sendCta}
            </button>
            <button
              type="button"
              onClick={closeDialogs}
              className={secondaryButton}
            >
              {dict.common.cancel}
            </button>
          </div>
        </form>
      </Modal>

      {reauthModal}
    </div>
  );
}
