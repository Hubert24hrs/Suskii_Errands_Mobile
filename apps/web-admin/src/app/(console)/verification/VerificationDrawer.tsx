'use client';

import { useEffect, useRef, useState, type ReactNode } from 'react';
import { useRouter } from 'next/navigation';
import { useQuery } from '@tanstack/react-query';
import { dict } from '@/lib/i18n';
import { newIdempotencyKey } from '@/lib/idempotency';
import { idTypeLabel } from '@/lib/idTypes';
import { isAppError, verificationRepository } from '@/lib/repositories';
import { documentIsCurrent, stepHasTypedDetails } from '@/lib/supabase/verificationMappers';
import type {
  BusinessProfile,
  OpenedDocument,
  StepDetailField,
  VerificationQueueItem,
} from '@/mocks/types';
import { CountdownTimer } from '@/components/CountdownTimer';
import { Drawer } from '@/components/Drawer';
import { PrivatePicture, useFileUrl } from '@/components/PrivatePicture';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import {
  adminRoles,
  can,
  countryName,
  errorText,
  formatDateTime,
  isSessionError,
  useAdminSession,
} from '../_shared';
import { useCodePrompt } from '../useCodePrompt';

const CODE_PURPOSE = 'verification.view_document';

/** Nobody's ID stays on a screen that was left open. */
const DOCUMENT_ON_SCREEN_MS = 60_000;

/** The document itself: a picture that grows when it is pressed, or a PDF in a tab of its own. */
function DocumentOnScreen({ file, label }: { file: Blob; label: string }) {
  const [large, setLarge] = useState(false);
  const pdf = useFileUrl(file.type === 'application/pdf' ? file : null);
  // The PDF's own tab goes when the document does: when the minute is over, or with the decision.
  const pdfTab = useRef<Window | null>(null);
  useEffect(() => () => pdfTab.current?.close(), []);
  if (file.type === 'application/pdf') {
    return pdf ? (
      <button
        type="button"
        onClick={() => {
          pdfTab.current?.close();
          pdfTab.current = window.open(pdf, '_blank');
        }}
        className="w-fit text-body-medium text-brand-primary underline dark:text-brand-secondary"
      >
        {dict.verification.viewer.openPdf}
      </button>
    ) : null;
  }
  return (
    <button
      type="button"
      data-testid="verification-document"
      aria-label={dict.verification.viewer.resizeCta}
      aria-pressed={large}
      onClick={() => setLarge((v) => !v)}
      className={`block w-full overflow-auto rounded-md ${
        large ? 'max-h-[80vh] cursor-zoom-out' : 'cursor-zoom-in'
      }`}
    >
      <PrivatePicture
        file={file}
        alt={label}
        className={large ? 'max-w-none' : 'w-full object-contain'}
      />
    </button>
  );
}

function DetailRow({ label, value }: { label: string; value: string }) {
  return (
    <div className="flex flex-wrap justify-between gap-md py-sm">
      <span className="text-body-medium text-ink-secondary dark:text-ink-dark-secondary">
        {label}
      </span>
      <span className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
        {value}
      </span>
    </div>
  );
}

function purposeText(profile: BusinessProfile): string {
  const t = dict.businessProfile;
  const parts = [
    profile.isCustomer ? t.purposeCustomer : null,
    profile.isProvider ? t.purposeProvider : null,
  ].filter((p): p is string => p !== null);
  return parts.length > 0 ? parts.join(' + ') : t.purposeNone;
}

/** admin_business_profile, read before an officer approves or rejects a business. */
function BusinessProfileSection({ organizationId }: { organizationId: string }) {
  const t = dict.businessProfile;
  const profileQuery = useQuery({
    queryKey: ['verification', 'businessProfile', organizationId],
    queryFn: () => verificationRepository.getBusinessProfile(organizationId),
  });
  if (profileQuery.isPending) return <StateBlock variant="loading" />;
  if (profileQuery.isError) {
    return (
      <StateBlock
        variant="error"
        errorMessage={errorText(profileQuery.error)}
        retryLabel={dict.common.retry}
        onRetry={() => void profileQuery.refetch()}
      />
    );
  }
  const p = profileQuery.data;
  const none = t.notProvided;
  const address = [p.addressLine, p.city, p.stateRegion, countryName(p.country)]
    .filter((v): v is string => Boolean(v))
    .join(', ');
  return (
    <section className="rounded-lg border border-outline bg-surface-raised p-lg dark:border-outline-dark dark:bg-surface-dark-raised">
      <h3 className="text-title-medium text-ink-primary dark:text-ink-dark-primary">{t.title}</h3>
      <div className="mt-sm divide-y divide-outline dark:divide-outline-dark">
        <DetailRow label={t.fields.legalName} value={p.legalName} />
        <DetailRow
          label={t.fields.businessType}
          value={p.businessType ? dict.onboarding.businessTypes[p.businessType] : none}
        />
        <DetailRow label={t.fields.registration} value={p.registrationMasked ?? none} />
        <DetailRow label={t.fields.taxId} value={p.taxIdMasked ?? none} />
        <DetailRow label={t.fields.industry} value={p.industry ?? none} />
        <DetailRow label={t.fields.address} value={address || none} />
        <DetailRow label={t.fields.contactEmail} value={p.contactEmail ?? none} />
        <DetailRow label={t.fields.contactPhone} value={p.contactPhone ?? none} />
        <DetailRow label={t.fields.purpose} value={purposeText(p)} />
        <DetailRow label={t.fields.owner} value={p.ownerName ?? none} />
        <DetailRow label={t.fields.members} value={String(p.memberCount)} />
        <DetailRow
          label={t.fields.onboarded}
          value={p.onboardedByAdmin ? t.onboardedByAdmin : t.onboardedBySelf}
        />
        <DetailRow label={t.fields.created} value={formatDateTime(p.createdAt)} />
        {p.suspendedUntil ? (
          <DetailRow label={t.fields.suspendedUntil} value={formatDateTime(p.suspendedUntil)} />
        ) : null}
      </div>
      <p className="mt-sm text-body-small text-ink-secondary dark:text-ink-dark-secondary">
        {t.maskedNote}
      </p>
    </section>
  );
}

/** One item. The page gives each its own (a `key`), so nothing opened here outlives the panel. */
export function VerificationDrawer({
  itemId,
  onClose,
  actions,
}: {
  itemId: string | null;
  onClose: () => void;
  /** Decision buttons: under a company's details, or under a person's document. */
  actions?: ReactNode;
}) {
  const router = useRouter();
  const sessionQuery = useAdminSession();
  const role = adminRoles(sessionQuery.data);
  const mayViewDocument = role !== undefined && can(role, 'verification.view_document');

  const itemQuery = useQuery({
    queryKey: ['verification', 'item', itemId],
    queryFn: () => verificationRepository.getItem(itemId!),
    enabled: itemId !== null,
  });

  // The file lives here and nowhere else: not in the query cache, not in the repository.
  const [opened, setOpened] = useState<{ document: OpenedDocument; until: number } | null>(null);
  const [timeUp, setTimeUp] = useState(false);
  const [viewBusy, setViewBusy] = useState(false);
  const [viewError, setViewError] = useState<string | null>(null);
  const { askForCode, codePrompt } = useCodePrompt();
  // One key per document-view intent; kept across the reauth retry, dropped after success so a
  // later "view again" is a fresh intent. A step keeps its id when it is sent again, so what was
  // sent is part of the name.
  const viewKeys = useRef<Record<string, string>>({});
  // What the person typed, with the submission it was read for: a number they have since replaced
  // may not show under this item.
  const [details, setDetails] = useState<{
    submittedAt: number;
    fields: StepDetailField[] | null;
  } | null>(null);
  const [detailsBusy, setDetailsBusy] = useState(false);
  const [detailsError, setDetailsError] = useState<string | null>(null);

  useEffect(() => {
    if (!opened) return;
    const timer = setTimeout(() => {
      setOpened(null);
      setTimeUp(true);
    }, opened.until - Date.now());
    return () => clearTimeout(timer);
  }, [opened]);

  /** Without `uploadRef` the newest document opens, even when this drawer is behind the queue. */
  const requestView = async (target: VerificationQueueItem, uploadRef?: string) => {
    const intent = `${target.id}:${target.submittedAt.getTime()}:${uploadRef ?? ''}`;
    setViewBusy(true);
    setViewError(null);
    try {
      const document = await verificationRepository.requestDocumentView(
        target.id,
        (viewKeys.current[intent] ??= newIdempotencyKey()),
        uploadRef,
      );
      delete viewKeys.current[intent];
      setOpened({ document, until: Date.now() + DOCUMENT_ON_SCREEN_MS });
      setTimeUp(false);
      if (!documentIsCurrent(document, target)) void itemQuery.refetch();
    } catch (e) {
      if (isAppError(e, 'ERR_REAUTH_REQUIRED')) {
        // Sensitive action: re-authenticate, then retry with the SAME key.
        if (await askForCode(CODE_PURPOSE)) await requestView(target, uploadRef);
      } else if (isSessionError(e)) {
        router.replace('/sign-in');
      } else {
        setViewError(errorText(e));
        if (isAppError(e, 'ERR_SENT_AGAIN')) void itemQuery.refetch();
      }
    } finally {
      setViewBusy(false);
    }
  };

  // The ID type and number, an address, a guarantor: read behind the same second factor as a
  // document, and logged by the server before it answers.
  const requestDetails = async (target: VerificationQueueItem) => {
    setDetailsBusy(true);
    setDetailsError(null);
    try {
      const fields = await verificationRepository.getStepDetails(target.id);
      setDetails({ submittedAt: target.submittedAt.getTime(), fields });
    } catch (e) {
      if (isAppError(e, 'ERR_REAUTH_REQUIRED')) {
        if (await askForCode(CODE_PURPOSE)) await requestDetails(target);
      } else if (isSessionError(e)) {
        router.replace('/sign-in');
      } else {
        setDetailsError(errorText(e));
      }
    } finally {
      setDetailsBusy(false);
    }
  };

  const item = itemQuery.data;
  const shownDetails =
    item && details && details.submittedAt === item.submittedAt.getTime() ? details : null;
  const shown = item && opened && documentIsCurrent(opened.document, item) ? opened : null;
  // A real queue item says which documents it has; none means there is nothing to open. One
  // document needs no number, and leaving it out opens the newest.
  const documents: (string | undefined)[] =
    item === undefined
      ? []
      : item.uploadRefs === undefined || item.uploadRefs.length === 1
        ? [undefined]
        : item.uploadRefs;
  const reasonLabel = item?.decisionReasonKey
    ? ((dict.verification.rejectionReasons as Record<string, string>)[
        item.decisionReasonKey
      ] ?? item.decisionReasonKey)
    : null;

  return (
    <Drawer
      open={itemId !== null}
      onClose={onClose}
      title={item?.subjectName ?? ''}
      closeLabel={dict.common.close}
      wide
    >
      {itemQuery.isPending ? (
        <StateBlock variant="loading" />
      ) : itemQuery.isError ? (
        <StateBlock
          variant="error"
          errorMessage={errorText(itemQuery.error)}
          retryLabel={dict.common.retry}
          onRetry={() => void itemQuery.refetch()}
        />
      ) : item ? (
        <div className="flex flex-col gap-lg">
          <StatusChip
            label={
              (dict.verification.statuses as Record<string, string>)[item.status] ??
              item.status
            }
            tone={
              item.status === 'approved'
                ? 'success'
                : item.status === 'rejected'
                  ? 'error'
                  : item.status === 'in_review'
                    ? 'warning'
                    : 'neutral'
            }
          />

          <div className="divide-y divide-outline dark:divide-outline-dark">
            <DetailRow
              label={dict.nav.verification}
              value={
                (dict.verification.stepKinds as Record<string, string>)[item.stepKind ?? ''] ??
                dict.verification.tabs[item.kind]
              }
            />
            <DetailRow
              label={dict.verification.columns.subject}
              value={dict.verification.subjectTypes[item.subjectType]}
            />
            <DetailRow
              label={dict.directory.columns.country}
              value={
                (dict.dashboard.countries as Record<string, string>)[item.country] ??
                item.country
              }
            />
            <DetailRow
              label={dict.verification.columns.submitted}
              value={formatDateTime(item.submittedAt)}
            />
            {item.claimedByAdminId ? (
              <DetailRow
                label={dict.verification.columns.claimedBy}
                value={item.claimedByAdminId}
              />
            ) : null}
            {item.reviewedAt ? (
              <DetailRow
                label={dict.verification.columns.reviewed}
                value={formatDateTime(item.reviewedAt)}
              />
            ) : null}
            {reasonLabel ? (
              <DetailRow label={dict.common.reason} value={reasonLabel} />
            ) : null}
          </div>

          {item.subjectType === 'business' ? (
            <>
              <BusinessProfileSection organizationId={item.subjectId} />
              {actions}
            </>
          ) : null}

          {item.subjectType !== 'business' &&
          stepHasTypedDetails(item.stepKind) &&
          mayViewDocument ? (
            <section
              data-testid="verification-typed-details"
              className="rounded-lg border border-outline bg-surface-raised p-lg dark:border-outline-dark dark:bg-surface-dark-raised"
            >
              <h3 className="text-title-medium text-ink-primary dark:text-ink-dark-primary">
                {dict.verification.details.title}
              </h3>
              <p className="mt-xs text-body-small text-ink-secondary dark:text-ink-dark-secondary">
                {dict.verification.details.notice}
              </p>
              {shownDetails ? (
                shownDetails.fields ? (
                  <div className="mt-sm divide-y divide-outline dark:divide-outline-dark">
                    {shownDetails.fields.map((field) => (
                      <DetailRow
                        key={field.key}
                        label={
                          (dict.verification.details.fields as Record<string, string>)[
                            field.key
                          ] ?? field.key
                        }
                        value={
                          field.key === 'id_type'
                            ? idTypeLabel(dict.verification.details.idTypes, field.value)
                            : field.key === 'issuing_country'
                              ? countryName(field.value)
                              : field.value
                        }
                      />
                    ))}
                  </div>
                ) : (
                  <p className="mt-sm text-body-medium text-ink-primary dark:text-ink-dark-primary">
                    {dict.verification.details.none}
                  </p>
                )
              ) : null}
              <button
                type="button"
                disabled={detailsBusy}
                aria-expanded={shownDetails !== null}
                onClick={() => (shownDetails ? setDetails(null) : void requestDetails(item))}
                className="mt-md rounded-md border border-outline px-lg py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted disabled:opacity-50 dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted"
              >
                {shownDetails
                  ? dict.verification.details.hideCta
                  : dict.verification.details.showCta}
              </button>
              {detailsError ? (
                <p role="alert" className="mt-sm text-body-small text-error dark:text-error-dark">
                  {detailsError}
                </p>
              ) : null}
            </section>
          ) : null}

          {documents.length === 0 &&
          item.stepKind === 'government_id' &&
          item.status === 'in_review' ? (
            <p className="text-body-medium text-ink-primary dark:text-ink-dark-primary">
              {dict.verification.viewer.noIdPhoto}
            </p>
          ) : null}

          {documents.length > 0 ? (
          <section className="rounded-lg border border-outline bg-surface-raised p-lg dark:border-outline-dark dark:bg-surface-dark-raised">
            <p className="text-body-small text-ink-secondary dark:text-ink-dark-secondary">
              {dict.verification.viewer.shortLivedNotice}
            </p>
            {shown ? (
              <div className="mt-md flex flex-col gap-sm">
                <DocumentOnScreen
                  key={shown.until}
                  file={shown.document.file}
                  label={dict.verification.viewer.pictureLabel}
                />
                <CountdownTimer
                  deadline={new Date(shown.until).toISOString()}
                  expiredLabel={dict.verification.viewer.timeUp}
                  className="text-body-small text-ink-secondary dark:text-ink-dark-secondary"
                />
              </div>
            ) : timeUp ? (
              <p role="status" className="mt-md text-body-medium text-ink-primary dark:text-ink-dark-primary">
                {dict.verification.viewer.timeUp}
              </p>
            ) : null}
            {mayViewDocument ? (
              <div className="mt-md flex flex-wrap gap-sm">
                {documents.map((ref, i) => (
                  <button
                    key={ref ?? 'newest'}
                    type="button"
                    disabled={viewBusy}
                    onClick={() => void requestView(item, ref)}
                    className="rounded-md border border-outline px-lg py-sm text-label-large text-ink-primary transition-colors duration-normal ease-standard hover:bg-surface-muted disabled:opacity-50 dark:border-outline-dark dark:text-ink-dark-primary dark:hover:bg-surface-dark-muted"
                  >
                    {ref === undefined
                      ? dict.verification.viewer.viewDocumentCta
                      : dict.verification.viewer.viewDocumentNumberedCta.replace(
                          '{n}',
                          String(i + 1),
                        )}
                  </button>
                ))}
              </div>
            ) : null}
            {viewError ? (
              <p role="alert" className="mt-sm text-body-small text-error dark:text-error-dark">
                {viewError}
              </p>
            ) : null}
          </section>
          ) : null}
          {item.subjectType === 'business' ? null : actions}
        </div>
      ) : null}

      {codePrompt}
    </Drawer>
  );
}
