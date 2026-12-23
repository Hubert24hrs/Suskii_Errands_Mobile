// Which pages a visitor may open, and the page they were on when they went to sign in, so signing
// in ends there. The page is kept for this tab only, not in the address: Google comes back to a bare
// /auth, the role question opens the address step, and that step used to go home. Import-free, so
// `node --test` can load it.

const KEY = 'suskii.signInReturn';

/** Open to everybody (the owner's choice for the website). Every other page needs an account. The
 * request form is filled in first and signed in for when it is posted. */
const OPEN_PAGES = ['', '/auth', '/pay/return', '/requests/new'];

/** The pages signing in itself goes through: nowhere to come back to. */
const SIGN_IN_STEPS = ['/auth', '/address'];

/** '/requests/new' of '/en/requests/new', and '' of the home page. */
function pageOf(pathname: string, locale: string): string {
  return pathname.slice(locale.length + 1).replace(/\/+$/, '');
}

export function isOpenPage(pathname: string, locale: string): boolean {
  return OPEN_PAGES.includes(pageOf(pathname, locale));
}

export function isSignInStep(pathname: string, locale: string): boolean {
  return SIGN_IN_STEPS.includes(pageOf(pathname, locale));
}

/** `path` when it is a page of this site worth coming back to, with its query. */
function worthReturning(path: string | null | undefined, locale: string): string | undefined {
  if (!path?.startsWith(`/${locale}/`)) return undefined;
  const [pathname] = path.split(/[?#]/);
  return pageOf(pathname, locale) === '' || isSignInStep(pathname, locale) ? undefined : path;
}

/** Called as a visitor leaves `path` to sign in. From the home page there is nothing to keep. */
export function rememberSignInReturn(path: string, locale: string): void {
  if (isSignInStep(path.split(/[?#]/)[0], locale)) return;
  const kept = worthReturning(path, locale);
  try {
    if (kept) globalThis.sessionStorage?.setItem(KEY, kept);
    else globalThis.sessionStorage?.removeItem(KEY);
  } catch {
    // Storage refused (private mode): signing in ends on the home page.
  }
}

/** The page the browser is on now, query included. */
export function thisPage(): string {
  return `${window.location.pathname}${window.location.search}`;
}

const leaving = new Set<() => void>();

/** Runs `keep` when a visitor leaves this page to sign in, for what the page would lose.
 * Returns the call that stops it. */
export function onLeavingToSignIn(keep: () => void): () => void {
  leaving.add(keep);
  return () => {
    leaving.delete(keep);
  };
}

/** Called by everything that leads a visitor to the sign-in page. */
export function rememberThisPage(locale: string): void {
  rememberSignInReturn(thisPage(), locale);
  for (const keep of leaving) keep();
}

/** The page to open once signed in, or nothing. It stays until `forgetSignInReturn`, because
 * signing in can take several pages. */
export function signInReturn(locale: string): string | undefined {
  try {
    return worthReturning(globalThis.sessionStorage?.getItem(KEY), locale);
  } catch {
    return undefined;
  }
}

export function forgetSignInReturn(): void {
  try {
    globalThis.sessionStorage?.removeItem(KEY);
  } catch {
    // Nothing was kept either.
  }
}
