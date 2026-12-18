// Where an assistant action card may link. The module and the record id come from the
// assistant's answer, not from the console, so a card links only to a page the console has, and
// to a record by a plain id. Pure, so `node --test` can load it.

const RECORD_ID = /^[A-Za-z0-9_-]{1,64}$/;

/** The console path for an action, or undefined when the module is not one of `pages`. */
export function actionHref(
  action: { module: string; targetId?: string },
  pages: ReadonlySet<string>,
): string | undefined {
  if (!pages.has(action.module)) return undefined;
  if (action.targetId === undefined || action.module === '/') return action.module;
  return RECORD_ID.test(action.targetId) ? `${action.module}/${action.targetId}` : action.module;
}
