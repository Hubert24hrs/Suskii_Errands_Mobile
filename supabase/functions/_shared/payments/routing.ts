// Per-country payment routing from country packs: `public.countries.config.server` holds the
// ordered provider list, the same shape `sms_providers` already uses.
//
// REPORT §3.2 sets the policy this implements: route by method and amount band, and fail over
// between Flutterwave and Paystack on an outage. The band matters commercially — Paystack's
// Nigerian card pricing is capped at ₦2,000 while Flutterwave's 2% is not, so above roughly
// ₦100,000 the cheaper rail changes. Bands are **config**, not constants: the numbers in the
// country packs are `[V]` as of the research date and will move.

export interface AmountBand {
  /** Inclusive minimum in minor units. */
  fromMinor: number;
  providers: string[];
}

export interface CountryPaymentRoute {
  countryCode: string;
  /** Used when no method or band matches. */
  providers: string[];
  /** Keyed by method: `card`, `bank_transfer`, `mobile_money`. */
  byMethod: Record<string, string[]>;
  /** Ordered ascending by `fromMinor`. */
  bands: AmountBand[];
  payoutProviders: string[];
  /** Flutterwave's `payment_options` string for checkout, e.g. `card,mobilemoneyrwanda`. */
  paymentOptions?: string;
  /** Mobile money operators a provider can be paid through, with the gateway's code for each. */
  mobileMoneyOperators?: Array<{ id: string; name: string; code: string }>;
}

export function routeFor(
  countryCode: string,
  routes: CountryPaymentRoute[],
): CountryPaymentRoute | null {
  return routes.find((r) => r.countryCode === countryCode) ?? null;
}

/**
 * The order to try, most specific first: an amount band beats a method, which beats the country
 * default. Duplicates are removed but order is kept, so a provider named by a band is tried first
 * and still acts as the fallback for the ones after it.
 */
export function providersFor(
  route: CountryPaymentRoute,
  options: { method?: string; amountMinor?: number },
): string[] {
  const ordered: string[] = [];
  if (typeof options.amountMinor === "number") {
    const band = [...route.bands]
      .sort((a, b) => b.fromMinor - a.fromMinor)
      .find((b) => options.amountMinor! >= b.fromMinor);
    if (band) ordered.push(...band.providers);
  }
  if (options.method && route.byMethod[options.method]) {
    ordered.push(...route.byMethod[options.method]);
  }
  ordered.push(...route.providers);
  return [...new Set(ordered)];
}

interface CountryRow {
  code: string;
  config:
    | {
      server?: {
        payment_providers?: unknown;
        payment_providers_by_method?: unknown;
        payment_amount_bands?: unknown;
        payout_providers?: unknown;
        payment_options?: unknown;
        mobile_money_operators?: unknown;
      };
    }
    | null;
}

function stringList(value: unknown): string[] {
  return Array.isArray(value) ? value.filter((v): v is string => typeof v === "string") : [];
}

export function routesFromRows(rows: CountryRow[]): CountryPaymentRoute[] {
  return rows.map((row) => {
    const server = row.config?.server ?? {};
    const byMethod: Record<string, string[]> = {};
    const rawByMethod = server.payment_providers_by_method;
    if (rawByMethod && typeof rawByMethod === "object" && !Array.isArray(rawByMethod)) {
      for (const [method, value] of Object.entries(rawByMethod as Record<string, unknown>)) {
        const list = stringList(value);
        if (list.length > 0) byMethod[method] = list;
      }
    }

    const bands: AmountBand[] = [];
    const rawBands = server.payment_amount_bands;
    if (Array.isArray(rawBands)) {
      for (const entry of rawBands) {
        if (!entry || typeof entry !== "object") continue;
        const band = entry as { from_minor?: unknown; providers?: unknown };
        const providers = stringList(band.providers);
        if (typeof band.from_minor === "number" && providers.length > 0) {
          bands.push({ fromMinor: band.from_minor, providers });
        }
      }
      bands.sort((a, b) => a.fromMinor - b.fromMinor);
    }

    const operators: Array<{ id: string; name: string; code: string }> = [];
    if (Array.isArray(server.mobile_money_operators)) {
      for (const entry of server.mobile_money_operators) {
        const o = entry as { id?: unknown; name?: unknown; code?: unknown } | null;
        if (o && typeof o.id === "string" && typeof o.name === "string" && typeof o.code === "string") {
          operators.push({ id: o.id, name: o.name, code: o.code });
        }
      }
    }

    return {
      countryCode: row.code,
      providers: stringList(server.payment_providers),
      byMethod,
      bands,
      payoutProviders: stringList(server.payout_providers),
      paymentOptions: typeof server.payment_options === "string" ? server.payment_options : undefined,
      mobileMoneyOperators: operators,
    };
  });
}

/** The app's method names in Flutterwave's words. */
const GATEWAY_OPTION: Record<string, (option: string) => boolean> = {
  card: (o) => o === "card",
  bank_transfer: (o) => o === "banktransfer",
  ussd: (o) => o === "ussd",
  mobile_money: (o) => o.startsWith("mobilemoney"),
};

/**
 * What the page may offer beside the chosen method and still open on it. Flutterwave's page opens on
 * bank transfer or mobile money whenever the list has it, wherever it stands there, so neither can be
 * offered beside a chosen card or USSD. Between card and USSD the first in the list counts. Tried on
 * the test checkout, 2026-12-25: Nigeria's three ways and Rwanda's two. Another country's list was not
 * (VERIFY-IN-RESEARCH before that country opens).
 */
const MAY_CHANGE_TO: Record<string, readonly string[]> = {
  bank_transfer: ["card", "ussd"],
  mobile_money: ["card"],
  card: ["ussd"],
  ussd: ["card"],
};

/**
 * The checkout opens on the method the customer chose in the app: Flutterwave opened bank transfer
 * for a customer who had picked card (2026-12-10). It also offers every other method it can without
 * opening on that one instead, because the page's own "Change payment method" is the only way out of
 * an attempt before its half hour is over. Sending the chosen method alone took that link away.
 *
 * Both `payments-client` and `payments-worker` build checkouts (whichever is first wins), so both must
 * use this. Only options the country's pack allows are sent; with no choice, or one the pack does not
 * name, the pack's whole list is sent.
 */
export function checkoutOptions(
  method: string | null | undefined,
  routeOptions: string | undefined,
): string | undefined {
  if (!routeOptions || !method || !Object.hasOwn(GATEWAY_OPTION, method)) return routeOptions;
  const allowed = routeOptions.split(",").map((o) => o.trim());
  const named = (name: string) => allowed.filter(GATEWAY_OPTION[name]);
  const chosen = named(method);
  if (chosen.length === 0) return routeOptions;
  return [...chosen, ...MAY_CHANGE_TO[method].flatMap(named)].join(",");
}
