// The concierge's tools (ai-design §4.1): each a thin wrapper over a function the app already
// calls, run as the customer through their own JWT, so RLS applies unchanged (ADR-0012). The
// functions are on `services/ai/tools/allowlist.json`; check_allowlist.py fails CI if one is
// renamed. Results go to the model already formatted, and money only as display strings.

import type { FunctionDeclaration } from "../_shared/ai/llm.ts";
import { formatMinor } from "../_shared/ai/money.ts";
import { redact } from "../_shared/ai/redact.ts";
import { AMOUNT } from "./filter.ts";
import { searchHelp } from "./help.ts";
import type { Category } from "./turn.ts";

export interface Rpc {
  (fn: string, args: Record<string, unknown>): Promise<unknown>;
}

export const DECLARATIONS: FunctionDeclaration[] = [
  {
    name: "estimate_price_band",
    description:
      "Advisory price range for a category: what similar errands usually cost. A guide, never the price. Quote the amounts exactly as returned.",
    parameters: {
      type: "OBJECT",
      properties: {
        category_key: { type: "STRING" },
        urgency: { type: "STRING", enum: ["flexible", "standard", "urgent", "emergency"] },
      },
      required: ["category_key"],
    },
  },
  {
    name: "get_required_details",
    description:
      "What a category needs: whether a vehicle is required, whether an item budget is allowed, what proof the provider gives.",
    parameters: {
      type: "OBJECT",
      properties: { category_key: { type: "STRING" } },
      required: ["category_key"],
    },
  },
];

/** For an app that shows the cards that open a page (`client_actions: 2`). */
export const FIND_MY_REQUESTS: FunctionDeclaration = {
  name: "find_my_requests",
  description:
    "The customer's own latest requests (up to five, newest first): request_id, status, service and a short description. Use it when they ask about a request they already made.",
  parameters: { type: "OBJECT", properties: {} },
};

export const DECLARATIONS_V2: FunctionDeclaration[] = [...DECLARATIONS, FIND_MY_REQUESTS];

/** Version 3: how Suskii works, from the checked facts (help.ts). */
export const SEARCH_HELP: FunctionDeclaration = {
  name: "search_help",
  description:
    "Checked facts about how Suskii works: errands, providers, payments and withdrawals, accounts, safety and support, Suskii Meet and its plans. Call it before answering any question about the app, with the question in a few plain words. Answer only from what it returns.",
  parameters: {
    type: "OBJECT",
    properties: {
      query: { type: "STRING" },
      area: { type: "STRING", enum: ["account", "errands", "provider", "meet", "meet_plans", "safety"] },
    },
    required: ["query"],
  },
};

export const DECLARATIONS_V3: FunctionDeclaration[] = [...DECLARATIONS_V2, SEARCH_HELP];

export interface ToolContext {
  rpc: Rpc;
  categories: Category[];
  currency: { code: string; exponent: number };
}

export interface ToolOutcome {
  response: Record<string, unknown>;
  /** Display strings the reply may quote; the output filter allows only these. */
  amounts: string[];
  ok: boolean;
  /** Request ids this call showed the model: the only ones an `open_request` may name. */
  requestIds?: string[];
}

export async function runTool(name: string, args: Record<string, unknown>, ctx: ToolContext): Promise<ToolOutcome> {
  if (name === "search_help") {
    const query = typeof args.query === "string" ? args.query.slice(0, 200) : "";
    const area = typeof args.area === "string" ? args.area : undefined;
    const facts = searchHelp(query, area);
    // An amount in a checked fact (a fee, a limit) may be quoted as the fact states it.
    const amounts = facts.flatMap((f) => [...f.statement.matchAll(AMOUNT)].map((m) => m[0]));
    return { response: facts.length ? { facts } : { facts: [], note: "nothing found" }, amounts, ok: true };
  }
  if (name === "find_my_requests") {
    // Read as the customer (SECURITY INVOKER, their own RLS): never a request they cannot open.
    const rows = await ctx.rpc("concierge_recent_requests", {}) as
      | Array<{
        id: string;
        status: string;
        category_key: string;
        is_custom_category: boolean;
        custom_category_label: string | null;
        description: string;
        created_at: string;
      }>
      | null;
    const requests = (rows ?? []).slice(0, 5).map((r) => ({
      request_id: r.id,
      status: r.status,
      service: r.is_custom_category && r.custom_category_label ? redact(r.custom_category_label).text : r.category_key,
      // The customer's own words, redacted the same way as the message before a model sees them.
      description: redact(r.description ?? "").text.slice(0, 120),
      created_at: r.created_at,
    }));
    return { response: { requests }, amounts: [], ok: true, requestIds: requests.map((r) => r.request_id) };
  }

  const category = ctx.categories.find((c) => c.key === args.category_key);
  if (!category) return { response: { error: "unknown_category" }, amounts: [], ok: false };

  if (name === "estimate_price_band") {
    const urgency = typeof args.urgency === "string" ? args.urgency : "standard";
    const rows = await ctx.rpc("get_price_band", { p_category_id: category.id, p_urgency: urgency }) as Array<
      { p25_minor: number; p50_minor: number; p75_minor: number; currency: string; sample_size: number; basis: string }
    >;
    const band = rows?.[0];
    // No band is an honest answer (Phase 7): say so rather than make one up.
    if (!band) return { response: { available: false }, amounts: [], ok: true };
    const exponent = band.currency === ctx.currency.code ? ctx.currency.exponent : 2;
    const low = formatMinor(band.p25_minor, band.currency, exponent);
    const typical = formatMinor(band.p50_minor, band.currency, exponent);
    const high = formatMinor(band.p75_minor, band.currency, exponent);
    return {
      response: {
        available: true,
        low,
        typical,
        high,
        basis: band.basis === "history" ? "recent jobs like this" : "a rough guide, not enough jobs yet",
        sample_size: band.sample_size,
      },
      amounts: [low, typical, high],
      ok: true,
    };
  }

  if (name === "get_required_details") {
    const rows = await ctx.rpc("get_category_requirements", { p_category_id: category.id }) as Array<
      {
        requires_vehicle: boolean;
        allows_custom: boolean;
        proof_requirements: Record<string, unknown>;
        allows_item_float: boolean;
      }
    >;
    const r = rows?.[0];
    if (!r) return { response: { error: "unknown_category" }, amounts: [], ok: false };
    return {
      response: {
        requires_vehicle: r.requires_vehicle,
        item_budget_allowed: r.allows_item_float,
        proof: Object.keys(r.proof_requirements ?? {}),
      },
      amounts: [],
      ok: true,
    };
  }

  return { response: { error: "unknown_tool" }, amounts: [], ok: false };
}
