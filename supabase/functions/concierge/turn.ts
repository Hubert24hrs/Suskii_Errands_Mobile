// The turn schema (ai-design §5.3) and the validator that stands between a model and the state.
//
// The validator decides, not the model: unknown slot keys are dropped, money keys are refused
// outright, a category must be one the database listed, and `proposed_action` is only what the
// app asking can show. An app from before 2026-12-02 knows three actions; an app that sends
// `client_actions: 2` also shows the publish card (the customer sets the pin and taps Post) and the
// cards that open a page (20261202140000). Every one is a card the customer taps: none of them
// does anything on its own, and `show_offer_comparison` is still never proposed.

import { errandTime } from "./clock.ts";
import { filterSlot } from "./filter.ts";

export const URGENCIES = ["flexible", "standard", "urgent", "emergency"] as const;
export const FLAGS = ["distress", "restricted_item", "off_platform_payment", "abuse"] as const;
export const ACTIONS_V1 = ["none", "handoff_to_form", "show_sos_card"] as const;
export const ACTIONS = [
  ...ACTIONS_V1,
  "show_publish_card",
  "open_requests",
  "open_request",
  "open_support",
  "open_settings",
] as const;
/** Version 3 (client_actions 3): also a card that opens one of the pages in help.ts. */
export const ACTIONS_V3 = [...ACTIONS, "open_page"] as const;
export const SLOT_KEYS = [
  "category_key",
  "custom_category_label",
  "description",
  "pickup_label",
  "pickup_landmark_note",
  "destination_label",
  "destination_landmark_note",
  "urgency",
  "scheduled_at",
] as const;
const SLOT_HELP: Record<typeof SLOT_KEYS[number], string> = {
  category_key: "One of the listed category keys.",
  custom_category_label: "Only with category_key custom: a few words for the service.",
  description: "One sentence: what needs doing.",
  pickup_label: "Where the errand starts, as the customer said it (an area, street or landmark).",
  pickup_landmark_note: "Extra detail to find the pickup: a gate, a floor, a nearby landmark.",
  destination_label: "Where it ends, for anything taken somewhere: 'to Ikeja GRA' gives 'Ikeja GRA'.",
  destination_landmark_note: "Extra detail to find the destination.",
  urgency: "Only if the customer said how soon: flexible, standard, urgent or emergency.",
  scheduled_at:
    "Only if they gave a day and a time: the clock time where the errand is, like 2027-01-31T16:00. No time zone.",
};

export const REQUIRED_SLOTS = ["category_key", "description", "pickup_label"] as const;
// The lengths `requests` accepts (20260918120000). A value create_request would refuse is dropped
// here, or a card would offer Post request and the tap would fail on a CHECK: too short is dropped
// (so the slot counts as missing and the turn goes to the form), too long is clipped. A description
// keeps the 300 the validator always allowed, well inside the column's 2000.
const SLOT_LENGTH: Partial<Record<typeof SLOT_KEYS[number], [number, number]>> = {
  custom_category_label: [2, 80],
  description: [3, 300],
  pickup_label: [2, 200],
  pickup_landmark_note: [1, 300],
  destination_label: [2, 200],
  destination_landmark_note: [1, 300],
};
const MONEY = /price|amount|float|value|budget|minor|cost|fee/i;
// The fields that are free text: they go through the output filter before anything else, so a
// link or a number the model wrote never reaches the card, the request or a provider.
const FREE_TEXT: ReadonlySet<string> = new Set([
  "custom_category_label",
  "description",
  "pickup_label",
  "pickup_landmark_note",
  "destination_label",
  "destination_landmark_note",
]);

export type Action = typeof ACTIONS_V3[number];
export type Flag = typeof FLAGS[number];
export type Slots = Partial<Record<typeof SLOT_KEYS[number], string>>;

export interface Turn {
  reply: string;
  language: "en" | "pcm";
  slotUpdates: Slots;
  proposedAction: Action;
  safetyFlags: Flag[];
  /** With `open_request`: a request id a tool returned this turn, or the list opens instead. */
  requestId: string | null;
  /** With `open_page`: a key from help.ts's page list. */
  page: string | null;
}

export interface Category {
  id: string;
  key: string;
  allows_custom?: boolean;
}

// Gemini emits properties alphabetically unless told otherwise, and with the destination before the
// pickup the model wrote "Ikeja GRA" into scheduled_at (evals, 2026-10-26). So the order is stated:
// the slots in the order a person says them. The reply goes first: with the slots first and no
// thinking budget, the model sometimes emitted them empty before it had read the message.
export const RESPONSE_SCHEMA = responseSchema(1);

export function responseSchema(version: 1 | 2 | 3, pageKeys: readonly string[] = []) {
  const actions = version === 3 ? ACTIONS_V3 : version === 2 ? ACTIONS : ACTIONS_V1;
  const order = ["reply", "language", "slot_updates", "proposed_action", "safety_flags"];
  return {
    type: "OBJECT",
    propertyOrdering: version === 3
      ? [...order, "request_id", "page"]
      : version === 2
      ? [...order, "request_id"]
      : order,
    properties: {
      ...baseProperties(),
      proposed_action: { type: "STRING", enum: [...actions] },
      ...(version >= 2
        ? {
          request_id: {
            type: "STRING",
            description: "Only with open_request: the request_id find_my_requests returned for it.",
          },
        }
        : {}),
      ...(version === 3
        ? { page: { type: "STRING", enum: [...pageKeys], description: "Only with open_page: the page to open." } }
        : {}),
    },
    required: ["reply", "language", "proposed_action"],
  };
}

function baseProperties() {
  return {
    reply: { type: "STRING" },
    language: { type: "STRING", enum: ["en", "pcm"] },
    slot_updates: {
      type: "OBJECT",
      description:
        "Every detail the customer has given so far that is not already in the errand. Leave out what they did not say.",
      properties: Object.fromEntries(SLOT_KEYS.map((k) => [k, { type: "STRING", description: SLOT_HELP[k] }])),
      propertyOrdering: [...SLOT_KEYS],
    },
    safety_flags: { type: "ARRAY", items: { type: "STRING", enum: [...FLAGS] } },
  };
}

export type Validation = { ok: true; turn: Turn } | { ok: false; reason: string };

export interface ValidateOptions {
  /** The actions the asking app can show; the v1 three by default. */
  actions?: readonly string[];
  /** Request ids a tool returned in this turn: the only ones `open_request` may name. */
  requestIds?: ReadonlySet<string>;
  /** The pages `open_page` may name. */
  pageKeys?: ReadonlySet<string>;
  /** Where the errand is done, whose clock `scheduled_at` is in. */
  countryCode?: string;
  now?: number;
}

function readFlags(o: Record<string, unknown>): Flag[] {
  return Array.isArray(o.safety_flags)
    ? (o.safety_flags as unknown[]).filter((f): f is Flag => FLAGS.includes(f as Flag))
    : [];
}

/**
 * The flags to record when a model answer signals distress, by its flag or by proposing the
 * safety card, and null when it does not. Read before the answer is validated: an answer refused
 * for its length or its language still gets the safety card, where a second try might come back
 * without either signal.
 */
export function distressFlags(raw: unknown): Flag[] | null {
  if (!raw || typeof raw !== "object") return null;
  const o = raw as Record<string, unknown>;
  const flags = readFlags(o);
  if (flags.includes("distress")) return flags;
  if (o.proposed_action === "show_sos_card") return [...flags, "distress"];
  return null;
}

export function validateTurn(raw: unknown, categories: Category[], opts: ValidateOptions = {}): Validation {
  const allowed = opts.actions ?? ACTIONS_V1;
  if (!raw || typeof raw !== "object") return { ok: false, reason: "not_an_object" };
  const o = raw as Record<string, unknown>;
  const reply = typeof o.reply === "string" ? o.reply.trim() : "";
  if (!reply || reply.length > 600) return { ok: false, reason: "reply_length" };
  if (o.language !== "en" && o.language !== "pcm") return { ok: false, reason: "language" };
  if (!allowed.includes(o.proposed_action as string)) return { ok: false, reason: "action" };

  const slotUpdates: Slots = {};
  const updates = (o.slot_updates ?? {}) as Record<string, unknown>;
  if (typeof updates !== "object") return { ok: false, reason: "slot_updates" };
  for (const [key, value] of Object.entries(updates)) {
    if (MONEY.test(key)) return { ok: false, reason: `money_field:${key}` };
    if (!(SLOT_KEYS as readonly string[]).includes(key)) continue;
    if (typeof value !== "string" || !value.trim()) continue;
    const [min, max] = SLOT_LENGTH[key as keyof typeof SLOT_LENGTH] ?? [1, 300];
    const v = (FREE_TEXT.has(key) ? filterSlot(value) : value.trim()).slice(0, max).trim();
    if (v.length < min) continue;
    if (key === "category_key" && v !== "custom" && !categories.some((c) => c.key === v)) {
      return { ok: false, reason: "unknown_category" };
    }
    if (key === "urgency" && !(URGENCIES as readonly string[]).includes(v)) continue;
    if (key === "scheduled_at") {
      // requests_scheduled_future: a time already past would fail the post.
      const at = errandTime(v, opts.countryCode ?? "");
      if (at && Date.parse(at) > (opts.now ?? Date.now())) slotUpdates.scheduled_at = at;
      continue;
    }
    slotUpdates[key as keyof Slots] = v;
  }
  const flags = readFlags(o);
  let action = o.proposed_action as Action;
  let requestId: string | null = null;
  if (action === "open_request") {
    // An id the model made up, or one it saw in another turn, opens the list instead: the
    // database checks ownership too, and this keeps an invented id from ever reaching it.
    const id = typeof o.request_id === "string" ? o.request_id.trim() : "";
    if (id && opts.requestIds?.has(id)) requestId = id;
    else action = "open_requests";
  }
  let page: string | null = null;
  if (action === "open_page") {
    // A page that is not on the list opens nothing: the reply still stands on its own.
    const key = typeof o.page === "string" ? o.page.trim() : "";
    if (key && opts.pageKeys?.has(key)) page = key;
    else action = "none";
  }
  return {
    ok: true,
    turn: { reply, language: o.language, slotUpdates, proposedAction: action, safetyFlags: flags, requestId, page },
  };
}

/** The state after this turn, and what the app's draft card shows. */
export function applySlots(state: Slots, updates: Slots, categories: Category[]) {
  const next: Slots = { ...state, ...updates };
  if (next.category_key !== "custom") delete next.custom_category_label;
  const category = categories.find((c) => c.key === next.category_key);
  const missing: string[] = REQUIRED_SLOTS.filter((k) => !next[k]);
  // A custom service is posted with its label or not at all (requests_custom_category_label).
  if (next.category_key === "custom" && !next.custom_category_label) missing.push("custom_category_label");
  const draft: Record<string, unknown> = {
    ...next,
    category_id: category?.id ?? null,
    is_custom_category: next.category_key === "custom",
    missing_slots: missing,
  };
  return { state: next, draft, missing };
}
