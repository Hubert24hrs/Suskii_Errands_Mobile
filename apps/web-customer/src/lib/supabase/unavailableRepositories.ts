// The promo wallet, which has no backend yet and says so rather than serve the mock's invented
// data (audit 2026-10-13, Z.15 on the web), and Ask Suskii, wired since 2026-12-02.

import { AppError, ErrorCodes } from '@/mocks/errors';
import type { AiUsage, ConciergeConversation, ConciergeMessage, Promo } from '@/mocks/types';
import { mapSupabaseError } from './errors';
import type { SupabaseGateway } from './gateway';
import { aiUsageFromJson, conciergeMessageFromRow } from './mappers';
import type { Unsubscribe } from '@/mocks/repos/base';

/**
 * A promo code is applied at payment (`start_payment`'s `p_promo_code`, previewed by
 * `preview_promo` on the pay screen). An account-level voucher wallet does not exist and is a
 * client decision (CR-20260923-04), so the wallet is empty and redeeming outside a job says so.
 */
export class SupabasePromoRepository {
  async getPromos(): Promise<Promo[]> {
    return [];
  }

  async redeemPromo(_code: string, _idempotencyKey: string): Promise<Promo> {
    throw new AppError(ErrorCodes.featureUnavailable);
  }
}

/**
 * Ask Suskii over Supabase (ADR-0024), as the app does it: `concierge_start` opens the
 * conversation (`ERR_FEATURE_UNAVAILABLE` when `concierge.text` is off), each message is one call
 * to the `concierge` function with `client_actions: 3` so the replies carry the cards and answer
 * questions about Suskii from the checked facts (ADR-0046), and the
 * history is the caller's own `ai_messages`, redacted as stored. Mirrors
 * packages/suskii_data/lib/src/supabase/supabase_concierge_repository.dart.
 */
export class SupabaseConciergeRepository {
  constructor(private readonly gateway: SupabaseGateway) {}

  private readonly nudges = new Set<() => void>();

  async getUsage(): Promise<AiUsage> {
    try {
      return aiUsageFromJson((await this.gateway.rpc('my_ai_usage')) as Record<string, unknown>);
    } catch (error) {
      throw mapSupabaseError(error);
    }
  }

  async startConversation(idempotencyKey: string): Promise<ConciergeConversation> {
    const rows = (await this.gateway.rpc('concierge_start', {
      p_idempotency_key: idempotencyKey,
    })) as Array<Record<string, unknown>>;
    const row = rows[0];
    if (!row) throw new AppError(ErrorCodes.unknown);
    return {
      id: String(row.id),
      createdAt: new Date(String(row.created_at)),
      language: typeof row.language === 'string' ? row.language : undefined,
    };
  }

  watchMessages(
    conversationId: string,
    onChange: (messages: ConciergeMessage[]) => void,
  ): Unsubscribe {
    let leave: Unsubscribe | undefined;
    let active = true;
    let reload: (() => void) | undefined;
    void this.gateway.currentAuthUserId().then((userId) => {
      if (!active) return;
      leave = this.gateway.refreshes(
        async () => {
          const rows = await this.gateway.selectList('ai_messages', CONCIERGE_COLUMNS, {
            column: 'conversation_id',
            value: conversationId,
            orderBy: 'created_at',
          });
          if (active) onChange(rows.map(conciergeMessageFromRow));
        },
        // `concierge.turn` on the caller's own topic says a turn was written.
        { topics: userId ? [`user:${userId}`] : [], everyMs: 20_000 },
      );
    });
    // A sent message is read back at once rather than at the next broadcast or tick.
    reload = () => {
      void this.gateway
        .selectList('ai_messages', CONCIERGE_COLUMNS, {
          column: 'conversation_id',
          value: conversationId,
          orderBy: 'created_at',
        })
        .then((rows) => {
          if (active) onChange(rows.map(conciergeMessageFromRow));
        })
        .catch(() => {});
    };
    this.nudges.add(reload);
    return () => {
      active = false;
      if (reload) this.nudges.delete(reload);
      leave?.();
    };
  }

  async *sendMessage(
    conversationId: string,
    text: string,
    idempotencyKey: string,
  ): AsyncGenerator<string> {
    const answer = await this.gateway.invokeFunction('concierge', {
      conversation_id: conversationId,
      text,
      idempotency_key: idempotencyKey,
      // This website shows the publish card and the cards that open a page. Below 3 a question
      // about Suskii (what it charges, when a provider is paid) is answered without the facts.
      client_actions: 3,
    });
    for (const nudge of this.nudges) nudge();
    if (typeof answer.reply === 'string' && answer.reply !== '') yield answer.reply;
  }
}

const CONCIERGE_COLUMNS =
  'id, conversation_id, role, body, structured_draft, proposed_action, action_target, created_at';
