// AI concierge (text) + customer facial verification (customer scope).
//
// Ask Suskii rules (mirrors MockConciergeRepository in suskii_data):
// - Deterministic slot filling: the first errand message classifies the
//   service and is the description; the next fills the pickup. Money is NEVER
//   a slot: the customer sets a price on the form.
// - Ask Suskii holds no publish, accept or pay capability. A complete errand
//   is proposed as `show_publish_card`, whose own tap creates and publishes
//   the request through RequestRepository; other replies propose a card that
//   opens a page (the form, a request, the requests list, support, settings).

import { sleep } from '../behavior';
import { AppError, ErrorCodes } from '../errors';
import type { MockDatabase } from '../fixtures';
import type { MockBehavior } from '../behavior';
import type {
  AiUsage,
  ConciergeConversation,
  ConciergeDraft,
  ConciergeMessage,
  ConciergeProposedAction,
  LivenessResult,
  LivenessSession,
  VerificationSession,
} from '../types';
import { MockRepo, type Unsubscribe } from './base';

const ALL_SLOTS = ['category_key', 'description', 'pickup_label'] as const;

const KEYWORDS: ReadonlyArray<readonly [string, string]> = [
  ['clean', 'cleaning_laundry'],
  ['laundry', 'cleaning_laundry'],
  ['move', 'moving'],
  ['food', 'food_pickup'],
  ['order', 'food_pickup'],
  ['deliver', 'errands_delivery'],
  ['parcel', 'errands_delivery'],
  ['package', 'errands_delivery'],
  ['buy', 'shopping'],
  ['shop', 'shopping'],
  ['groceries', 'shopping'],
  ['document', 'document_delivery'],
];

const SOS_KEYWORDS = ['sos', 'emergency', 'unsafe', 'danger', 'help me'];

function classify(text: string): { categoryId: string; isCustom: boolean } {
  const lower = text.toLowerCase();
  for (const [keyword, categoryId] of KEYWORDS) {
    if (lower.includes(keyword)) return { categoryId, isCustom: false };
  }
  return { categoryId: 'custom', isCustom: true };
}

interface ConversationState {
  messages: ConciergeMessage[];
  draft: ConciergeDraft;
  turn: number;
}

export class MockConciergeRepository extends MockRepo {
  constructor(db: MockDatabase, behavior: MockBehavior) {
    super(db, behavior);
  }

  private readonly conversations = new Map<string, ConversationState>();
  private readonly messageEvents = new Map<string, Set<(m: ConciergeMessage[]) => void>>();

  private static readonly EMPTY_DRAFT: ConciergeDraft = {
    isCustomCategory: false,
    missingSlots: [...ALL_SLOTS],
  };

  /** The free allowance the server starts everybody on, less the turns this mock answered. */
  async getUsage(): Promise<AiUsage> {
    await this.gate();
    let used = 0;
    for (const state of this.conversations.values()) used += state.turn;
    const now = this.now();
    return {
      dailyLimit: 10,
      usedToday: used,
      remainingToday: Math.max(10 - used, 0),
      monthlyLimit: 150,
      usedThisMonth: used,
      remainingThisMonth: Math.max(150 - used, 0),
      credits: 0,
      dayResetsAt: new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate() + 1)),
      monthResetsAt: new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth() + 1, 1)),
      available: true,
    };
  }

  async startConversation(idempotencyKey: string): Promise<ConciergeConversation> {
    await this.gate();
    return this.idempotent('startConversation', idempotencyKey, '', () => {
      const conversation: ConciergeConversation = {
        id: `conv-${Date.now()}`,
        createdAt: this.now(),
        language: this.currentUser.preferredLanguage,
      };
      this.conversations.set(conversation.id, {
        messages: [
          {
            id: `cmsg-${conversation.id}-0`,
            conversationId: conversation.id,
            role: 'assistant',
            text: 'Welcome! Tell me what you need done, in your own words.',
            createdAt: this.now(),
            structuredDraft: MockConciergeRepository.EMPTY_DRAFT,
            proposedAction: 'none',
          },
        ],
        draft: { ...MockConciergeRepository.EMPTY_DRAFT },
        turn: 0,
      });
      return conversation;
    });
  }

  /** Emits the full message list immediately, then on every change. */
  watchMessages(
    conversationId: string,
    onChange: (messages: ConciergeMessage[]) => void,
  ): Unsubscribe {
    onChange([...(this.conversations.get(conversationId)?.messages ?? [])]);
    const listeners = (this.messageEvents.get(conversationId) ??
      (() => {
        const set = new Set<(m: ConciergeMessage[]) => void>();
        this.messageEvents.set(conversationId, set);
        return set;
      })());
    listeners.add(onChange);
    return () => {
      listeners.delete(onChange);
    };
  }

  private emit(conversationId: string): void {
    const messages = [...(this.conversations.get(conversationId)?.messages ?? [])];
    for (const listener of this.messageEvents.get(conversationId) ?? []) {
      listener(messages);
    }
  }

  /**
   * Streams assistant reply chunks (word by word). The complete message —
   * including any updated draft — is then observable via watchMessages.
   * Replaying the same idempotency key re-streams the stored reply without
   * re-running slot filling; the same key with a DIFFERENT text is refused.
   */
  async *sendMessage(
    conversationId: string,
    text: string,
    idempotencyKey: string,
  ): AsyncGenerator<string> {
    await this.gate();
    const state = this.conversations.get(conversationId);
    if (!state) throw new AppError(ErrorCodes.unknown);

    const cached = await this.idempotent(
      'conciergeSend',
      idempotencyKey,
      text,
      async () => this.runTurn(conversationId, state, text),
    );
    for (const word of cached.reply.split(' ')) {
      await sleep(40);
      yield `${word} `;
    }
  }

  private runTurn(
    conversationId: string,
    state: ConversationState,
    text: string,
  ): { reply: string } {
    state.turn += 1;
    const turn = state.turn;
    state.messages.push({
      id: `cmsg-${conversationId}-u${turn}`,
      conversationId,
      role: 'user',
      text,
      createdAt: this.now(),
      proposedAction: 'none',
    });

    // Like the concierge function with `client_actions: 3` (20261202140000,
    // ADR-0046): a reply may open a page, and a complete errand comes back as
    // the publish card, whose own tap creates and publishes the request.
    // Nothing here posts anything or sets money.
    const lower = text.toLowerCase();
    let draft = state.draft;
    let reply: string;
    let proposedAction: ConciergeProposedAction = 'none';
    let actionTarget: string | undefined;
    const mine = Object.values(this.db.requests)
      .filter((r) => r.customerId === this.behavior.currentUserId)
      .sort((a, b) => b.createdAt.getTime() - a.createdAt.getTime());

    if (SOS_KEYWORDS.some((k) => lower.includes(k))) {
      // The card shown with this reply (ConciergeClient's SosCard) lists emergency numbers and
      // raises no alert; the alert is the SOS button on the request and tracking pages.
      reply =
        'Your safety comes first. If you are in danger, call your local emergency number now. ' +
        "During a job, the SOS button on the request page alerts Suskii's safety team.";
      proposedAction = 'show_sos_card';
    } else if (lower.includes('where is my') && mine.length > 0) {
      reply = 'Here is your latest request. Tap to open it.';
      proposedAction = 'open_request';
      actionTarget = mine[0].id;
    } else if (lower.includes('my requests') || lower.includes('where is my')) {
      reply = 'Your requests are all in one place. Tap to open them.';
      proposedAction = 'open_requests';
    } else if (lower.includes('support') || lower.includes('complain')) {
      reply = 'Our support team can help with that. Tap to open support.';
      proposedAction = 'open_support';
    } else if (lower.includes('settings') || lower.includes('password')) {
      reply = 'You can change that in settings. Tap to open them.';
      proposedAction = 'open_settings';
    } else if (lower.includes('wallet')) {
      reply = 'Your wallet shows your balance and every transaction. Tap to open it.';
      proposedAction = 'open_page';
      actionTarget = 'wallet';
    } else if (lower.includes('meet photos')) {
      reply = 'Your photos and where each one stands in review are in Suskii Meet. Tap to open it.';
      proposedAction = 'open_page';
      actionTarget = 'meet_photos';
    } else if (lower.includes('the form')) {
      reply = 'Sure. The form has what we have so far.';
      proposedAction = 'handoff_to_form';
    } else if (draft.categoryId === undefined) {
      const { categoryId, isCustom } = classify(text);
      draft = {
        ...draft,
        categoryId,
        isCustomCategory: isCustom,
        customCategoryLabel: isCustom ? text.slice(0, 40) : undefined,
        description: text,
        scheduledAt: lower.includes('in an hour') ? new Date(this.now().getTime() + 3_600_000) : undefined,
        missingSlots: ['pickup_label'],
      };
      reply = 'Got it. Where should this happen? Tell me the pickup or service location.';
    } else if (draft.pickup === undefined) {
      draft = { ...draft, pickup: { label: text }, missingSlots: [] };
      reply = 'All set. Check the card, put the pin on the pickup point and tap Post request.';
      proposedAction = 'show_publish_card';
    } else {
      reply = 'Your request is ready. Check the card and tap Post request.';
      proposedAction = 'show_publish_card';
    }

    state.draft = draft;
    state.messages.push({
      id: `cmsg-${conversationId}-a${state.turn}`,
      conversationId,
      role: 'assistant',
      text: reply,
      createdAt: this.now(),
      structuredDraft: draft,
      proposedAction,
      actionTarget,
    });
    this.emit(conversationId);
    return { reply };
  }
}

/**
 * Customer facial-verification flow (consent → liveness + ID lookup →
 * result). All outcomes are decided here ("server-side"); the client only
 * requests them. `mockBehavior.failLiveness` forces the failure path.
 */
export class MockVerificationRepository extends MockRepo {
  constructor(db: MockDatabase, behavior: MockBehavior) {
    super(db, behavior);
  }

  private reviewTimer: ReturnType<typeof setTimeout> | undefined;

  async getCustomerVerification(): Promise<VerificationSession | undefined> {
    await this.gate();
    return this.db.verificationSessions[this.behavior.currentUserId];
  }

  /** Emits the current session (or undefined) immediately, then changes. */
  watchCustomerVerification(
    onChange: (session: VerificationSession | undefined) => void,
  ): Unsubscribe {
    onChange(this.db.verificationSessions[this.behavior.currentUserId]);
    return this.db.verificationEvents.subscribe(onChange);
  }

  private setSession(session: VerificationSession): void {
    this.db.verificationSessions[this.behavior.currentUserId] = session;
    this.db.verificationEvents.emit(session);
  }

  /** Records explicit consent for biometric processing. */
  async giveBiometricConsent(idempotencyKey: string): Promise<VerificationSession> {
    await this.gate();
    return this.idempotent('giveBiometricConsent', idempotencyKey, '', () => {
      const now = this.now();
      const session: VerificationSession = {
        id: `vs-${this.behavior.currentUserId}`,
        kind: 'customer_facial',
        status: 'in_progress',
        updatedAt: now,
        expiresAt: new Date(now.getTime() + 30 * 60_000),
      };
      this.setSession(session);
      return session;
    });
  }

  /** Throws ERR_CONSENT_REQUIRED when consent was not given. */
  async startFacialVerification(idempotencyKey: string): Promise<VerificationSession> {
    await this.gate();
    return this.idempotent('startFacialVerification', idempotencyKey, '', () => {
      const session = this.db.verificationSessions[this.behavior.currentUserId];
      if (!session || session.status === 'consent_pending') {
        throw new AppError(ErrorCodes.consentRequired);
      }
      if (session.status === 'verified') return session;
      const updated: VerificationSession = {
        ...session,
        status: 'in_progress',
        updatedAt: this.now(),
      };
      this.setSession(updated);
      return updated;
    });
  }

  /** On-device liveness capture stand-in (Smile ID SDK plugs in later). */
  async startLivenessSession(): Promise<LivenessSession> {
    await this.gate();
    return {
      sessionId: `liveness-${Date.now()}`,
      expiresAt: new Date(this.now().getTime() + 10 * 60_000),
    };
  }

  async captureLiveness(sessionId: string): Promise<LivenessResult> {
    await this.gate();
    if (this.behavior.failLiveness) {
      return { outcome: 'failed', reasonKey: 'livenessCheckFailed' };
    }
    return { outcome: 'success' };
  }

  /**
   * Moves the session to in-review and flips it to verified after
   * `kycReviewDelayMs` so the UI can demo the in-review → verified
   * transition.
   */
  async submitIdLookup(
    sessionId: string,
    idType: string,
    idNumber: string,
    idempotencyKey: string,
  ): Promise<VerificationSession> {
    await this.gate();
    return this.idempotent(
      `submitIdLookup:${sessionId}`,
      idempotencyKey,
      `${idType}|${idNumber}`,
      () => {
        const session = this.db.verificationSessions[this.behavior.currentUserId];
        if (!session || session.id !== sessionId || session.status !== 'in_progress') {
          throw new AppError(ErrorCodes.kycStepInvalid);
        }
        const inReview: VerificationSession = {
          ...session,
          status: 'in_review',
          updatedAt: this.now(),
        };
        this.setSession(inReview);
        if (this.reviewTimer !== undefined) clearTimeout(this.reviewTimer);
        this.reviewTimer = setTimeout(() => {
          const verified: VerificationSession = {
            ...inReview,
            status: 'verified',
            updatedAt: this.now(),
          };
          this.setSession(verified);
          const user = this.db.users[this.behavior.currentUserId];
          if (user) {
            this.db.users[user.id] = { ...user, customerVerification: 'verified' };
          }
        }, this.behavior.kycReviewDelayMs);
        return inReview;
      },
    );
  }
}
