// Somebody sent to Meet safety from another page of the console. They travel in the query cache, so
// their account number is never in the address bar or the browser's history.

import type { QueryClient } from '@tanstack/react-query';

const KEY = ['meet-safety', 'arriving'];

export function sendToMeetSafety(client: QueryClient, accountId: string): void {
  client.setQueryData(KEY, accountId);
}

export function whoArrives(client: QueryClient): string | null {
  return client.getQueryData<string>(KEY) ?? null;
}

/** They are open now, so whoever comes back by the menu finds the page as it always starts. */
export function hasArrived(client: QueryClient): void {
  client.removeQueries({ queryKey: KEY });
}
