// The errands somebody ordered, out of everything the server shows them.

import { isOwnErrand, type JobPeople } from './jobPeople';

interface ErrandReader<T> {
  getMyActiveJobs(): Promise<T[]>;
  /** The cursor is the `createdAt` of the last errand of the page before, as ISO-8601. */
  getMyRequestHistory(options: { cursor?: string; limit: number }): Promise<T[]>;
}

/** Past this many pages the list ends, however few of them were one's own. */
const MOST_PAGES = 10;

/**
 * The open ones, then the newest `limit` finished ones. A page of history can be full of jobs done
 * for other people, so this reads on until there is enough to show or nothing is left.
 */
export async function ownErrands<T extends JobPeople & { createdAt: Date }>(
  reader: ErrandReader<T>,
  userId: string,
  limit = 50,
): Promise<T[]> {
  const own = (job: T) => isOwnErrand(job, userId);
  const [active, first] = await Promise.all([reader.getMyActiveJobs(), reader.getMyRequestHistory({ limit })]);
  const history = first.filter(own);
  let page = first;
  for (let n = 1; n < MOST_PAGES && page.length === limit && history.length < limit; n += 1) {
    page = await reader.getMyRequestHistory({ cursor: page[page.length - 1].createdAt.toISOString(), limit });
    history.push(...page.filter(own));
  }
  return [...active.filter(own), ...history.slice(0, limit)];
}
