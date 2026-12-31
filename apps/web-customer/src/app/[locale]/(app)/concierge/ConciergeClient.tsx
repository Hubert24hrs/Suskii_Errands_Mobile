'use client';

// Ask Suskii (text). All intelligence is server-side: this component only
// starts a conversation, streams replies and renders the card the latest
// reply proposes. Ask Suskii never publishes, accepts or pays: every card is
// the customer's own tap (post the errand, open the form with it, open a
// request or one of the listed pages). Mirrors
// apps/mobile/lib/features/customer/concierge_page.dart.

import { useEffect, useRef, useState } from 'react';
import Link from 'next/link';
import { useQuery } from '@tanstack/react-query';
import type { Dictionary } from '@/lib/i18n/en';
import type { Locale } from '@/lib/i18n';
import { conciergePage } from '@/lib/conciergePages';
import { newIdempotencyKey } from '@/lib/idempotency';
import { PostedErrand } from '@/lib/postedErrand';
import {
  bootstrapRepository,
  catalogRepository,
  conciergeRepository,
  requestRepository,
} from '@/lib/repositories';
import type { AiUsage, ConciergeDraft, ConciergeMessage, ServiceCategory } from '@/mocks/types';
import { StateBlock } from '@/components/StateBlock';
import { StatusChip } from '@/components/StatusChip';
import { categoryLabel, errorText, urgencyLabel } from '../requests/_shared';
import { PublishCard } from './PublishCard';

const inputClasses =
  'w-full rounded-md border border-outline bg-surface-raised px-md py-sm text-body-large text-ink-primary outline-none transition-colors duration-normal ease-standard focus:border-brand-primary placeholder:text-ink-secondary disabled:opacity-50 dark:border-outline-dark dark:bg-surface-dark-raised dark:text-ink-dark-primary dark:placeholder:text-ink-dark-secondary';

const cardClasses =
  'mt-sm w-full max-w-md rounded-lg border border-outline bg-surface-raised p-lg dark:border-outline-dark dark:bg-surface-dark-raised';

function UserBubble({ text }: { text: string }) {
  return (
    <div className="flex justify-end">
      <p className="max-w-[80%] whitespace-pre-wrap rounded-lg bg-brand-primary px-md py-sm text-body-medium text-brand-on-primary">
        {text}
      </p>
    </div>
  );
}

function AssistantBubble({ text }: { text: string }) {
  return (
    <div className="flex justify-start">
      <p className="max-w-[80%] whitespace-pre-wrap rounded-lg border border-outline bg-surface-raised px-md py-sm text-body-medium text-ink-primary dark:border-outline-dark dark:bg-surface-dark-raised dark:text-ink-dark-primary">
        {text}
      </p>
    </div>
  );
}

/** Slots the concierge has extracted so far, rendered as read-only chips. */
function SlotChips({
  dict,
  draft,
  categories,
}: {
  dict: Dictionary;
  draft: ConciergeDraft;
  categories: ServiceCategory[];
}) {
  const chips: string[] = [];
  if (draft.categoryId !== undefined) {
    chips.push(`${dict.concierge.slotChips.category}: ${categoryLabel(dict, categories, draft.categoryId)}`);
  }
  if (draft.pickup !== undefined && draft.pickup.label !== '') {
    chips.push(`${dict.concierge.slotChips.pickup}: ${draft.pickup.label}`);
  }
  if (draft.destination !== undefined && draft.destination.label !== '') {
    chips.push(`${dict.concierge.slotChips.destination}: ${draft.destination.label}`);
  }
  if (draft.urgency !== undefined) {
    chips.push(`${dict.concierge.slotChips.urgency}: ${urgencyLabel(dict, draft.urgency)}`);
  }
  if (chips.length === 0) return null;
  return (
    <div className="flex flex-wrap gap-sm" aria-label={dict.concierge.title}>
      {chips.map((chip) => (
        <StatusChip key={chip} label={chip} tone="info" />
      ))}
    </div>
  );
}

/** show_offer_comparison — links to the request's detail page. */
function OfferComparisonCard({
  locale,
  dict,
  requestId,
}: {
  locale: Locale;
  dict: Dictionary;
  requestId?: string;
}) {
  const href =
    requestId === undefined ? `/${locale}/requests` : `/${locale}/requests/${requestId}`;
  return (
    <div className={cardClasses}>
      <h3 className="text-title-medium text-ink-primary dark:text-ink-dark-primary">
        {dict.offers.title}
      </h3>
      <Link
        href={href}
        className="mt-md inline-block rounded-md bg-brand-primary px-lg py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong"
      >
        {dict.offers.title}
      </Link>
    </div>
  );
}

/**
 * show_sos_card — visual priority over everything else. Emergency numbers
 * come from the bootstrap country pack; labels resolve through
 * dict.concierge.emergencyNumbers by labelKey.
 */
function SosCard({
  dict,
  emergencyNumbers,
}: {
  dict: Dictionary;
  emergencyNumbers: { labelKey: string; number: string }[];
}) {
  const labels = dict.concierge.emergencyNumbers as Record<string, string>;
  return (
    <div className="mt-sm w-full max-w-md rounded-lg border-2 border-error bg-error/10 p-lg dark:border-error-dark dark:bg-error-dark/20">
      <h3 className="text-title-medium text-error dark:text-error-dark">
        {dict.concierge.sosCard.title}
      </h3>
      <p className="mt-xs text-body-medium text-ink-primary dark:text-ink-dark-primary">
        {dict.concierge.sosCard.body}
      </p>
      {emergencyNumbers.length > 0 ? (
        <div className="mt-md flex flex-wrap gap-sm">
          {emergencyNumbers.map((entry) => (
            <a
              key={`${entry.labelKey}-${entry.number}`}
              href={`tel:${entry.number}`}
              className="rounded-md bg-error px-lg py-sm text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:opacity-90 dark:bg-error-dark"
            >
              {labels[entry.labelKey] ? `${labels[entry.labelKey]}: ${entry.number}` : entry.number}
            </a>
          ))}
        </div>
      ) : null}
    </div>
  );
}

/** A card that takes the customer to a page Ask Suskii proposed. */
function ActionLink({ href, label, testId }: { href: string; label: string; testId: string }) {
  return (
    <Link
      href={href}
      data-testid={testId}
      className="mt-sm inline-block rounded-md border border-brand-primary px-lg py-sm text-label-large text-brand-primary transition-colors duration-normal ease-standard hover:bg-brand-primary/10"
    >
      {label}
    </Link>
  );
}

/** The request form, opened with what Ask Suskii gathered (never money). */
export function formHrefFor(locale: Locale, draft: ConciergeDraft | undefined): string {
  const params = new URLSearchParams();
  if (draft?.categoryId !== undefined) {
    params.set('service', draft.isCustomCategory ? 'custom' : draft.categoryId);
  }
  if (draft?.isCustomCategory && draft.customCategoryLabel) params.set('customLabel', draft.customCategoryLabel);
  if (draft?.description) params.set('description', draft.description);
  if (draft?.pickup?.label) params.set('pickup', draft.pickup.label);
  if (draft?.pickup?.landmarkNote) params.set('landmark', draft.pickup.landmarkNote);
  if (draft?.destination?.label) params.set('destination', draft.destination.label);
  if (draft?.urgency) params.set('urgency', draft.urgency);
  const query = params.toString();
  return `/${locale}/requests/new${query === '' ? '' : `?${query}`}`;
}

export function ConciergeClient({ locale, dict }: { locale: Locale; dict: Dictionary }) {
  const [conversationId, setConversationId] = useState<string | null>(null);
  const [startError, setStartError] = useState<unknown>(null);
  const [startAttempt, setStartAttempt] = useState(0);
  const [messages, setMessages] = useState<ConciergeMessage[]>([]);
  const [stream, setStream] = useState<{ userText: string; assistantText: string } | null>(
    null,
  );
  const [sendError, setSendError] = useState<unknown>(null);
  const [input, setInput] = useState('');

  // Held for the conversation's lifetime (spec: one key per conversation).
  const startKeyRef = useRef<string | null>(null);
  if (startKeyRef.current === null) {
    startKeyRef.current = newIdempotencyKey();
  }
  // One key per sent message: stable while the text is unchanged (retries
  // replay), regenerated after a successful send or when the text changes.
  const messageKeyRef = useRef<{ key: string; text: string } | null>(null);
  // The errand the cards post. When the customer has Ask Suskii correct it, that
  // comes with a new card, which must not leave behind what the last one wrote.
  const [errand] = useState(() => new PostedErrand(requestRepository));
  // One tap at a time, and none once it is posted, while its page opens: Ask Suskii may bring the
  // next card meanwhile.
  const [posting, setPosting] = useState(false);
  const bottomRef = useRef<HTMLDivElement | null>(null);
  // How many persisted messages existed before the in-flight turn started.
  const streamBaseRef = useRef(0);

  const bootstrapQuery = useQuery({
    queryKey: ['bootstrap'],
    queryFn: () => bootstrapRepository.getBootstrap(),
  });
  const categoriesQuery = useQuery({
    queryKey: ['catalog', 'categories'],
    queryFn: () => catalogRepository.getCategories(),
  });
  // The allowance, as the app shows it. Counted and enforced on the server; shown only.
  const usageQuery = useQuery({
    queryKey: ['concierge', 'usage'],
    queryFn: () => conciergeRepository.getUsage(),
    retry: false,
  });

  // Start the conversation once, then watch the message list (the mock
  // patches the assistant message with the server-side draft requestId
  // asynchronously — the subscription picks that up).
  useEffect(() => {
    let cancelled = false;
    let unsubscribe: (() => void) | undefined;
    conciergeRepository
      .startConversation(startKeyRef.current as string)
      .then((conversation) => {
        const off = conciergeRepository.watchMessages(conversation.id, (next) => {
          if (!cancelled) setMessages(next);
        });
        if (cancelled) {
          off();
          return;
        }
        unsubscribe = off;
        setConversationId(conversation.id);
      })
      .catch((e: unknown) => {
        if (!cancelled) setStartError(e);
      });
    return () => {
      cancelled = true;
      unsubscribe?.();
    };
  }, [startAttempt]);

  useEffect(() => {
    bottomRef.current?.scrollIntoView({ block: 'end' });
  }, [messages, stream]);

  const send = async () => {
    const text = input.trim();
    if (conversationId === null || text === '' || stream !== null) return;
    setSendError(null);
    setInput('');
    if (messageKeyRef.current === null || messageKeyRef.current.text !== text) {
      messageKeyRef.current = { key: newIdempotencyKey(), text };
    }
    const key = messageKeyRef.current.key;
    // How many persisted messages existed before this turn. The mock commits
    // the user + assistant pair to the watched list as soon as the turn runs,
    // so during streaming we render only the pre-turn slice plus the live
    // stream bubbles — no duplicates.
    const baseCount = messages.length;
    setStream({ userText: text, assistantText: '' });
    streamBaseRef.current = baseCount;
    try {
      const chunks = conciergeRepository.sendMessage(conversationId, text, key);
      for await (const chunk of chunks) {
        setStream((s) => (s === null ? s : { ...s, assistantText: s.assistantText + chunk }));
      }
      messageKeyRef.current = null;
      setStream(null);
    } catch (e) {
      // Key is kept so retrying the same text replays instead of re-running.
      setSendError(e);
      setStream(null);
    } finally {
      // The server counted (or released) that message: show what is left.
      void usageQuery.refetch();
    }
  };

  if (startError !== null) {
    return (
      <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
        <StateBlock
          variant="error"
          errorMessage={errorText(dict, startError)}
          retryLabel={dict.common.retry}
          onRetry={() => {
            setStartError(null);
            setStartAttempt((a) => a + 1);
          }}
        />
      </div>
    );
  }

  if (conversationId === null) {
    return (
      <div className="mx-auto w-full max-w-3xl px-lg py-xxxl">
        <StateBlock variant="loading" />
      </div>
    );
  }

  const categories = categoriesQuery.data ?? [];
  const visibleMessages = stream === null ? messages : messages.slice(0, streamBaseRef.current);
  const latestDraft = [...messages].reverse().find((m) => m.structuredDraft)?.structuredDraft;
  // Only the latest reply's card is live: an older proposal has been answered.
  const lastMessage = messages[messages.length - 1];
  const lastAssistantId = lastMessage?.role === 'assistant' ? lastMessage.id : undefined;
  const emergencyNumbers = bootstrapQuery.data?.countryPack.emergencyNumbers ?? [];

  return (
    <div className="mx-auto flex w-full max-w-3xl flex-col px-lg py-xxxl">
      <h1 className="text-headline-medium text-ink-primary dark:text-ink-dark-primary">
        {dict.concierge.title}
      </h1>
      <p className="mt-md text-body-large text-ink-secondary dark:text-ink-dark-secondary">
        {dict.concierge.intro}
      </p>

      {latestDraft !== undefined ? (
        <div className="mt-lg">
          <SlotChips dict={dict} draft={latestDraft} categories={categories} />
        </div>
      ) : null}

      <div className="mt-xl flex flex-col gap-md" aria-live="polite">
        {visibleMessages.length === 0 && stream === null ? (
          <StateBlock
            variant="empty"
            emptyTitle={dict.common.emptyGeneric}
            emptyBody={dict.concierge.intro}
          />
        ) : null}

        {visibleMessages.map((message) =>
          message.role === 'user' ? (
            <UserBubble key={message.id} text={message.text} />
          ) : (
            <div key={message.id} className="flex flex-col items-start">
              <AssistantBubble text={message.text} />
              {message.id === lastAssistantId && stream === null ? (
                <ActionCards
                  locale={locale}
                  dict={dict}
                  message={message}
                  draft={message.structuredDraft ?? latestDraft}
                  errand={errand}
                  posting={posting}
                  onPosting={setPosting}
                  categories={categories}
                  emergencyNumbers={emergencyNumbers}
                />
              ) : null}
            </div>
          ),
        )}

        {stream !== null ? (
          <>
            <UserBubble text={stream.userText} />
            {stream.assistantText === '' ? (
              <div className="flex justify-start">
                <p className="rounded-lg border border-outline bg-surface-raised px-md py-sm text-body-medium text-ink-secondary dark:border-outline-dark dark:bg-surface-dark-raised dark:text-ink-dark-secondary">
                  {dict.concierge.thinking}
                </p>
              </div>
            ) : (
              <AssistantBubble text={stream.assistantText} />
            )}
          </>
        ) : null}
        <div ref={bottomRef} />
      </div>

      {sendError !== null ? (
        <p role="alert" className="mt-md text-body-medium text-error dark:text-error-dark">
          {errorText(dict, sendError)}
        </p>
      ) : null}

      {usageQuery.data ? <UsageLine dict={dict} usage={usageQuery.data} /> : null}

      <form
        className="mt-xl flex flex-col gap-sm"
        onSubmit={(e) => {
          e.preventDefault();
          void send();
        }}
      >
        <div className="flex gap-sm">
          <input
            type="text"
            value={input}
            onChange={(e) => setInput(e.target.value)}
            placeholder={dict.concierge.inputPlaceholder}
            disabled={stream !== null}
            className={inputClasses}
          />
          <button
            type="submit"
            disabled={stream !== null || input.trim() === ''}
            className="rounded-md bg-brand-primary px-xl py-md text-label-large text-brand-on-primary transition-colors duration-normal ease-standard hover:bg-brand-primary-strong disabled:opacity-50"
          >
            {dict.concierge.send}
          </button>
        </div>
      </form>
    </div>
  );
}

function UsageLine({ dict, usage }: { dict: Dictionary; usage: AiUsage }) {
  const t = dict.conciergeUsage;
  // Dates in en-NG, as settings does.
  const when = (at: Date) =>
    new Intl.DateTimeFormat('en-NG', { dateStyle: 'medium', timeStyle: 'short' }).format(at);
  const exhausted = usage.remainingToday <= 0 && usage.credits <= 0;
  const text = !usage.available
    ? t.unavailable
    : exhausted && usage.remainingThisMonth <= 0
      ? t.noneMonth.replace('{date}', new Intl.DateTimeFormat('en-NG', { dateStyle: 'medium' }).format(usage.monthResetsAt))
      : exhausted
        ? t.noneToday.replace('{time}', when(usage.dayResetsAt))
        : t.left.replace('{remaining}', String(usage.remainingToday)).replace('{limit}', String(usage.dailyLimit));
  return (
    <p data-testid="concierge-usage" className="mt-lg text-body-small text-ink-secondary dark:text-ink-dark-secondary">
      {text}
    </p>
  );
}

/** The card the latest reply proposes. Nothing happens until it is tapped. */
function ActionCards({
  locale,
  dict,
  message,
  draft,
  errand,
  posting,
  onPosting,
  categories,
  emergencyNumbers,
}: {
  locale: Locale;
  dict: Dictionary;
  message: ConciergeMessage;
  draft: ConciergeDraft | undefined;
  errand: PostedErrand;
  posting: boolean;
  onPosting: (posting: boolean) => void;
  categories: ServiceCategory[];
  emergencyNumbers: { labelKey: string; number: string }[];
}) {
  const a = dict.concierge.actions;
  switch (message.proposedAction) {
    case 'show_sos_card':
      return <SosCard dict={dict} emergencyNumbers={emergencyNumbers} />;
    case 'show_publish_card':
      if (draft === undefined || (draft.requestId === undefined && draft.missingSlots.length > 0)) return null;
      return (
        <PublishCard
          key={message.id}
          locale={locale}
          dict={dict}
          draft={draft}
          errand={errand}
          posting={posting}
          onPosting={onPosting}
          formHref={formHrefFor(locale, draft)}
          categoryName={
            draft.isCustomCategory
              ? (draft.customCategoryLabel ?? categoryLabel(dict, categories, 'custom'))
              : draft.categoryId === undefined
                ? ''
                : categoryLabel(dict, categories, draft.categoryId)
          }
        />
      );
    case 'handoff_to_form':
      return <ActionLink href={formHrefFor(locale, draft)} label={a.openForm} testId="concierge-action-form" />;
    case 'open_request':
      return message.actionTarget !== undefined ? (
        <ActionLink
          href={`/${locale}/requests/${message.actionTarget}`}
          label={a.openRequest}
          testId="concierge-action-request"
        />
      ) : (
        <ActionLink href={`/${locale}/requests`} label={a.openRequests} testId="concierge-action-requests" />
      );
    case 'open_requests':
      return <ActionLink href={`/${locale}/requests`} label={a.openRequests} testId="concierge-action-requests" />;
    case 'open_support':
      return <ActionLink href={`/${locale}/support`} label={a.openSupport} testId="concierge-action-support" />;
    case 'open_settings':
      return <ActionLink href={`/${locale}/settings`} label={a.openSettings} testId="concierge-action-settings" />;
    case 'open_page': {
      const page = conciergePage(message.actionTarget);
      return page === undefined ? null : (
        <ActionLink
          href={`/${locale}${page.path}`}
          label={a.openPage.replace('{page}', page.title(dict))}
          testId="concierge-action-page"
        />
      );
    }
    case 'show_offer_comparison':
      return <OfferComparisonCard locale={locale} dict={dict} requestId={draft?.requestId} />;
    default:
      return null;
  }
}
