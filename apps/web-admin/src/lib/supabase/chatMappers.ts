// An errand's chat as staff read it. Pure, for `node --test`.

import type { JobChatKind, JobChatMessage } from '@/mocks/types';

type Row = Record<string, unknown>;

const KINDS: readonly JobChatKind[] = ['text', 'image', 'voice_note', 'location', 'offer_card', 'system'];

export function mapChatMessage(
  row: Row,
  customerId: string,
  names: ReadonlyMap<string, string>,
  urls: ReadonlyMap<string, string | null>,
): JobChatMessage {
  const kind = KINDS.find((k) => k === row['type']) ?? 'text';
  const sender = String(row['sender_id'] ?? '');
  const path = row['media_path'];
  const text = typeof row['body'] === 'string' && row['body'].trim() !== '' ? row['body'] : undefined;
  return {
    id: String(row['id']),
    // The server's own lines carry the id of whoever they are about.
    from: kind === 'system' ? 'system' : sender === customerId ? 'customer' : 'provider',
    name: kind === 'system' ? undefined : names.get(sender),
    kind,
    text,
    url: typeof path === 'string' ? (urls.get(path) ?? undefined) : undefined,
    withheld: row['moderation_status'] === 'rejected',
    at: new Date(String(row['created_at'])),
  };
}
