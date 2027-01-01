// One concierge turn (ai-design §3): begin → redact → rules → model ⇄ tools → validate → filter
// → record. The model proposes; this code and then the customer decide (§1, rule 1).
//
// Everything that can go wrong ends in a reply, not an error, when it is safe to: the switch off,
// a limit hit, the model down or talking nonsense twice. Each of those hands the customer to the
// form with what was gathered so far (§6.5, §6.6), because the app must never be blocked on the AI.

import { errorResponse, json } from "../_shared/http.ts";
import type { Content, LlmGateway, Part, Route, Usage } from "../_shared/ai/llm.ts";
import { LlmUnavailable } from "../_shared/ai/llm.ts";
import { redact } from "../_shared/ai/redact.ts";
import { clockLine } from "./clock.ts";
import { filterReply } from "./filter.ts";
import {
  PROMPT_VERSION,
  PROMPT_VERSION_V2,
  PROMPT_VERSION_V3,
  systemPrompt,
  systemPromptV2,
  systemPromptV3,
} from "./prompt.ts";
import { PAGE_KEYS, pageList } from "./help.ts";
import { limitReply, looksLikeDistress, sosReply, unavailableReply } from "./safety.ts";
import { DECLARATIONS, DECLARATIONS_V2, DECLARATIONS_V3, type Rpc, runTool, type ToolOutcome } from "./tools.ts";
import {
  type Action,
  ACTIONS,
  ACTIONS_V1,
  ACTIONS_V3,
  applySlots,
  type Category,
  distressFlags,
  type Flag,
  responseSchema,
  type Slots,
  validateTurn,
} from "./turn.ts";

export class RpcError extends Error {
  constructor(readonly code: string) {
    super(code);
  }
}

export interface ConciergeDeps {
  /** Made as the customer: begin_turn and every tool, under RLS and the client grants. */
  rpc: Rpc;
  /**
   * Settling a turn, recorded or released. The binding makes these calls with the service role and
   * adds the person it verified from the session, so a caller can never settle or misreport a turn
   * of their own (20261218120000, ADR-0052).
   */
  meter: Rpc;
  llm: LlmGateway;
  now?: () => number;
  log(level: "info" | "warn" | "error", event: string, fields?: Record<string, unknown>): void;
}

interface Begin {
  conversation_id: string;
  enabled: boolean;
  limited: string | null;
  // When a limit lifts, and whether this message holds a reservation that has to be settled.
  reset_at?: string | null;
  reserved?: boolean;
  usage?: Record<string, unknown> | null;
  limits?: Partial<Limits> | null;
  replay: Record<string, unknown> | null;
  language: "en" | "pcm";
  currency: { code: string; exponent: number };
  state: Slots;
  history: Array<{ role: "user" | "assistant"; body: string }>;
  categories: Category[];
  routes: Route[];
  country_code: string;
}

interface Limits {
  max_input_tokens_per_call: number;
  max_input_tokens_per_turn: number;
  max_output_tokens_per_turn: number;
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MAX_TOOL_ROUNDS = 3;
// Tool calls a turn may run, however the model spreads them across its answers.
const MAX_TOOL_CALLS = MAX_TOOL_ROUNDS * 2;
// The markers the redaction writes ("<PHONE_1>"), which the prompt names.
const PLACEHOLDER = /(<(?:EMAIL|CARD|PHONE|GOV_ID|ACCOUNT|NUMBER)_\d+>)/;
const MAX_OUTPUT_PER_CALL = 600;
// The database sends these with every turn; the defaults only cover a begin_turn from before
// 20261103120200, so a function deployed ahead of the migration is never unbounded.
const DEFAULT_LIMITS: Limits = {
  max_input_tokens_per_call: 4000,
  max_input_tokens_per_turn: 20000,
  max_output_tokens_per_turn: 800,
};
const STATUS_FOR: Record<string, number> = {
  ERR_CONVERSATION_NOT_FOUND: 404,
  ERR_IDEMPOTENCY_IN_PROGRESS: 409,
  ERR_IDEMPOTENCY_KEY_INVALID: 400,
  ERR_IDEMPOTENCY_KEY_REUSED: 409,
  ERR_INVALID_ARGUMENT: 400,
  ERR_UNAUTHENTICATED: 401,
};

export function createConciergeHandler(deps: ConciergeDeps) {
  const now = deps.now ?? Date.now;

  return async (req: Request): Promise<Response> => {
    if (req.method !== "POST") return errorResponse(405, "ERR_METHOD_NOT_ALLOWED");
    let body: { conversation_id?: unknown; text?: unknown; idempotency_key?: unknown; client_actions?: unknown };
    try {
      body = await req.json();
    } catch {
      return errorResponse(400, "ERR_INVALID_ARGUMENT");
    }
    const conversationId = typeof body.conversation_id === "string" ? body.conversation_id : "";
    const text = typeof body.text === "string" ? body.text.trim() : "";
    const key = typeof body.idempotency_key === "string" ? body.idempotency_key : "";
    if (!UUID.test(conversationId) || !text || text.length > 1000 || key.length < 16 || key.length > 128) {
      return errorResponse(400, "ERR_INVALID_ARGUMENT");
    }

    // What the asking app can show. An app from before 2026-12-02 sends nothing and gets exactly
    // the three actions, the prompt and the tools it was built for.
    const clientActions = typeof body.client_actions === "number" ? body.client_actions : 1;
    const version: 1 | 2 | 3 = clientActions >= 3 ? 3 : clientActions >= 2 ? 2 : 1;

    const started = now();
    let begin: Begin | null = null;
    // Filled in as the model is called, so a failure part-way still settles what was spent.
    const spent: Spend = { usage: { input: 0, output: 0, thought: 0 }, model: null, location: null };
    try {
      begin = await deps.rpc("concierge_begin_turn", {
        p_conversation_id: conversationId,
        p_idempotency_key: key,
      }) as Begin;
      if (begin.replay) return json(answer(begin.replay));
      // The same message is already being answered. Recording a reply here would take its key.
      if (begin.limited === "in_progress") return errorResponse(409, "ERR_IDEMPOTENCY_IN_PROGRESS");

      const userBody = redact(text).text.slice(0, 2000);
      // English only (ADR-0032): a conversation an older build began in Pidgin is answered in English.
      const language = "en";
      let outcome: Outcome;
      if (looksLikeDistress(text)) {
        outcome = fixed(sosReply(), language, "show_sos_card", ["distress"], "rules");
      } else if (!begin.enabled || !validRoutes(begin.routes).length) {
        outcome = fixed(unavailableReply(), language, "handoff_to_form", [], "unavailable");
      } else if (begin.limited) {
        outcome = fixed(
          limitReply(begin.limited),
          language,
          "handoff_to_form",
          [],
          `limited_${begin.limited}`,
        );
      } else {
        outcome = await converse(deps, begin, userBody, language, spent, version);
      }

      const { state, draft, missing } = applySlots(begin.state ?? {}, outcome.slotUpdates, begin.categories);
      // The publish card is for a complete errand. One that is not goes to the form, where the
      // rest is asked for, rather than a card with nothing to post.
      if (outcome.action === "show_publish_card" && missing.length) outcome.action = "handoff_to_form";
      const recorded = await deps.meter("gateway_concierge_record_turn", {
        p_conversation_id: conversationId,
        p_idempotency_key: key,
        p_user_body: userBody,
        p_reply: outcome.reply,
        p_language: outcome.language,
        p_state: state,
        p_draft: draft,
        // A page travels in the action itself ("open_page:meet_vip"), checked against the same
        // list by the table's CHECK (20261208120800), so no function signature had to change.
        p_proposed_action: outcome.action === "open_page" && outcome.page
          ? `open_page:${outcome.page}`
          : outcome.action,
        p_safety_flags: outcome.flags,
        p_model_id: outcome.model,
        p_prompt_version: outcome.model
          ? (version === 3 ? PROMPT_VERSION_V3 : version === 2 ? PROMPT_VERSION_V2 : PROMPT_VERSION)
          : null,
        p_tokens_in: outcome.usage.input,
        p_tokens_out: outcome.usage.output,
        p_tokens_thought: outcome.usage.thought,
        p_latency_ms: now() - started,
        p_tool_calls: outcome.toolCalls,
        p_location: outcome.location,
        // Only when there is one, so the function also runs against a database without
        // 20261202140000 for every turn that does not open a request.
        ...(outcome.requestId ? { p_action_target: outcome.requestId } : {}),
      }) as Record<string, unknown>;

      deps.log("info", "concierge.turn", {
        outcome: outcome.source,
        model: outcome.model,
        location: outcome.location,
        latency_ms: now() - started,
        tokens_in: outcome.usage.input,
        tokens_out: outcome.usage.output,
        tool_calls: outcome.toolCalls.length,
        flags: outcome.flags,
        missing: missing.length,
        action: outcome.action,
      });
      return json({
        ...answer(recorded),
        limited: begin.limited ?? null,
        reset_at: begin.reset_at ?? null,
        usage: begin.usage ?? null,
      });
    } catch (err) {
      if (begin?.reserved) {
        // Settle the reservation: counted if the model ran, released if it did not. Best effort;
        // housekeeping abandons whatever this cannot reach.
        await deps.meter("gateway_concierge_release_turn", {
          p_conversation_id: conversationId,
          p_idempotency_key: key,
          p_model_id: spent.model,
          p_location: spent.location,
          p_tokens_in: spent.usage.input,
          p_tokens_out: spent.usage.output,
          p_tokens_thought: spent.usage.thought,
        }).catch(() => {});
      }
      if (err instanceof RpcError) return errorResponse(STATUS_FOR[err.code] ?? 400, err.code);
      deps.log("error", "concierge.failed", { error: err instanceof Error ? err.name : "unknown" });
      return errorResponse(500, "ERR_INTERNAL");
    }
  };
}

interface Spend {
  usage: Usage;
  model: string | null;
  location: string | null;
}

function answer(m: Record<string, unknown>) {
  return {
    message: m,
    reply: m.body,
    proposed_action: m.proposed_action,
    action_target: m.action_target ?? null,
    draft: m.structured_draft ?? null,
  };
}

interface Outcome {
  reply: string;
  language: "en" | "pcm";
  action: Action;
  flags: Flag[];
  slotUpdates: Slots;
  model: string | null;
  location: string | null;
  usage: Usage;
  toolCalls: Array<{ name: string; ok: boolean }>;
  source: string;
  /** With `open_request`: the request to open. */
  requestId?: string | null;
  page?: string | null;
}

function fixed(reply: string, language: "en" | "pcm", action: Action, flags: Flag[], source: string): Outcome {
  return {
    reply,
    language,
    action,
    flags,
    slotUpdates: {},
    model: null,
    location: null,
    usage: { input: 0, output: 0, thought: 0 },
    toolCalls: [],
    source,
  };
}

function validRoutes(routes: unknown): Route[] {
  if (!Array.isArray(routes)) return [];
  return routes.filter((r): r is Route =>
    !!r && typeof r === "object" && typeof (r as Route).model === "string" &&
    typeof (r as Route).location === "string" && /^[a-z0-9-]+$/.test((r as Route).location) &&
    /^[a-z0-9.-]+$/.test((r as Route).model)
  );
}

// A rough token count for a prompt: about four characters a token for the languages the concierge
// speaks. Used only to keep history inside the per-call budget; the bill uses the provider's count.
function estimateTokens(value: unknown): number {
  return Math.ceil(JSON.stringify(value).length / 4);
}

/**
 * Something a person wrote, as the model is given it: inside `<user_content>`, with every other
 * angle bracket escaped so nothing in it can close the block or open another. The redaction's
 * markers keep theirs. Only the prompt is escaped; what is stored is what the person sent.
 */
export function asUserContent(text: string): string {
  const escaped = text.split(PLACEHOLDER)
    .map((piece, i) => i % 2 ? piece : piece.replace(/</g, "&lt;").replace(/>/g, "&gt;"))
    .join("");
  return `<user_content>${escaped}</user_content>`;
}

async function converse(
  deps: ConciergeDeps,
  begin: Begin,
  userBody: string,
  language: "en" | "pcm",
  spent: Spend,
  version: 1 | 2 | 3,
): Promise<Outcome> {
  const routes = validRoutes(begin.routes);
  const limits: Limits = { ...DEFAULT_LIMITS, ...(begin.limits ?? {}) };
  // Deploy this function only after 20261215130000 has applied on that backend. Before it a country
  // can still run direct payment, and every prompt version here would flag as off-app the cash
  // payment that the app itself asks for. An older database still sends the country's payment_mode;
  // it is not read, because every errand is paid in the app (owner 2026-12-15).
  const promptContext = {
    countryCode: begin.country_code,
    currencyCode: begin.currency.code,
    categories: begin.categories.map((c) => c.key),
  };
  const system = version === 3
    ? systemPromptV3(promptContext, pageList())
    : version === 2
    ? systemPromptV2(promptContext)
    : systemPrompt(promptContext);
  const declarations = version === 3 ? DECLARATIONS_V3 : version === 2 ? DECLARATIONS_V2 : DECLARATIONS;
  const schema = responseSchema(version, [...PAGE_KEYS]);
  const actions: readonly string[] = version === 3 ? ACTIONS_V3 : version === 2 ? ACTIONS : ACTIONS_V1;
  const requestIds = new Set<string>();
  // The errand so far holds text the model wrote from the customer's words, outside the block, so
  // its angle brackets are escaped too (JSON's own escapes, so it is still the same JSON).
  const errand = JSON.stringify(begin.state ?? {}).replace(/</g, "\\u003c").replace(/>/g, "\\u003e");
  const now = (deps.now ?? Date.now)();
  const current: Content = {
    role: "user",
    parts: [{
      text: `Now: ${clockLine(now, begin.country_code)}\nErrand so far: ${errand}\n` +
        `The customer's language so far: ${language}\n` + asUserContent(userBody),
    }],
  };
  // The oldest turns go first when the prompt would not fit the per-call budget; the current
  // message and the errand so far are never dropped. The customer's earlier messages are data
  // exactly as this one is.
  const history: Content[] = (begin.history ?? []).map((h) => ({
    role: h.role === "assistant" ? "model" : "user",
    parts: [{ text: h.role === "assistant" ? h.body : asUserContent(h.body) }],
  }));
  const fixedCost = estimateTokens(system) + estimateTokens(declarations) + estimateTokens(current);
  while (history.length && fixedCost + estimateTokens(history) > limits.max_input_tokens_per_call) {
    history.shift();
  }
  const contents: Content[] = [...history, current];

  const usage = spent.usage;
  const toolCalls: Array<{ name: string; ok: boolean }> = [];
  const amounts: string[] = [];
  let rejected = 0;
  let amountRetry = false;
  let model: string | null = null;
  let location: string | null = null;

  try {
    for (let round = 0; round < MAX_TOOL_ROUNDS + 3; round++) {
      // The turn's token budget: a tool loop or a run of refusals stops here, not at the bill.
      const outputLeft = limits.max_output_tokens_per_turn - usage.output - usage.thought;
      if (round > 0 && (usage.input >= limits.max_input_tokens_per_turn || outputLeft < 50)) {
        deps.log("warn", "concierge.token_budget", { tokens_in: usage.input, tokens_out: usage.output });
        return {
          ...fixed(unavailableReply(), language, "handoff_to_form", [], "token_budget"),
          usage,
          toolCalls,
          model,
          location,
        };
      }
      const result = await deps.llm.generate({
        system,
        contents,
        tools: declarations,
        responseSchema: schema,
        maxOutputTokens: Math.max(50, Math.min(MAX_OUTPUT_PER_CALL, outputLeft)),
        temperature: 0.3,
      }, routes);
      usage.input += result.usage.input;
      usage.output += result.usage.output;
      usage.thought += result.usage.thought;
      model = result.model;
      location = result.location;
      spent.model = model;
      spent.location = location;

      const calls = result.parts.filter((p) => p.functionCall);
      if (calls.length) {
        // One answer can ask for many tools at once. The turn runs only what is left of its
        // budget, and every other call is answered without running, so the model can still reply.
        // Asking again once the budget is spent counts against the two chances a refused answer
        // gets (ai-design §5.3), so a model that keeps calling still ends on the form.
        const callsLeft = Math.max(MAX_TOOL_CALLS - toolCalls.length, 0);
        if (calls.length > callsLeft) {
          deps.log("warn", "concierge.too_many_calls", { asked: calls.length, ran: callsLeft });
          if (callsLeft === 0 && ++rejected >= 2) break;
        }
        contents.push({ role: "model", parts: result.parts });
        const responses: Part[] = [];
        for (const [i, p] of calls.entries()) {
          const call = p.functionCall!;
          if (i >= callsLeft) {
            responses.push({
              functionResponse: {
                name: call.name,
                response: { error: "too_many_calls" },
                ...(call.id ? { id: call.id } : {}),
              },
            });
            continue;
          }
          // Only a tool this app's turn declared: a model naming another one gets nothing.
          const declared = declarations.some((d) => d.name === call.name);
          const out: ToolOutcome = await (declared
            ? runTool(call.name, call.args ?? {}, {
              rpc: deps.rpc,
              categories: begin.categories,
              currency: begin.currency,
            })
            : Promise.resolve({ response: { error: "unknown_tool" }, amounts: [] as string[], ok: false })).catch(
              () => ({
                response: { error: "tool_failed" },
                amounts: [] as string[],
                ok: false,
                requestIds: [] as string[],
              }),
            );
          toolCalls.push({ name: call.name, ok: out.ok });
          amounts.push(...out.amounts);
          for (const id of out.requestIds ?? []) requestIds.add(id);
          responses.push({
            functionResponse: { name: call.name, response: out.response, ...(call.id ? { id: call.id } : {}) },
          });
        }
        contents.push({ role: "user", parts: responses });
        continue;
      }

      const raw = result.parts.map((p) => p.text ?? "").join("");
      let parsed: unknown;
      try {
        parsed = JSON.parse(raw);
      } catch {
        parsed = null;
      }
      // The model's distress flag, or its proposing the safety card without one, gets the rule
      // path's reply and nothing else: its own words never stand beside the card, nothing it put
      // into the errand is kept, and it is not asked again, about an amount or about an answer
      // refused for its length or its language, because a second answer could come back without
      // either.
      const distress: Flag[] | null = distressFlags(parsed);
      if (distress) {
        return {
          ...fixed(sosReply(), language, "show_sos_card", distress, "model"),
          model,
          location,
          usage,
          toolCalls,
        };
      }

      const v = validateTurn(parsed, begin.categories, {
        actions,
        requestIds,
        pageKeys: PAGE_KEYS,
        countryCode: begin.country_code,
        now,
      });
      if (!v.ok) {
        // ai-design §5.3: two rejections and the customer finishes on the form.
        if (++rejected >= 2) break;
        contents.push({ role: "model", parts: [{ text: raw.slice(0, 2000) || "{}" }] });
        contents.push({
          role: "user",
          parts: [{ text: `That answer was refused (${v.reason}). Answer again with only the JSON object.` }],
        });
        continue;
      }

      const f = filterReply(v.turn.reply, amounts);
      if (f.unknownAmounts.length && !amountRetry) {
        amountRetry = true;
        contents.push({ role: "model", parts: [{ text: raw.slice(0, 2000) }] });
        contents.push({
          role: "user",
          parts: [{
            text:
              "That reply quoted an amount no tool returned. Quote amounts only exactly as a tool returned them, or none.",
          }],
        });
        continue;
      }
      let reply = f.reply;
      for (const a of f.unknownAmounts) reply = reply.replace(a, "");
      reply = reply.replace(/\s{2,}/g, " ").trim() || unavailableReply();

      const action: Action = v.turn.proposedAction;
      return {
        reply,
        language: "en",
        action,
        flags: v.turn.safetyFlags,
        slotUpdates: v.turn.slotUpdates,
        model,
        location,
        usage,
        toolCalls,
        source: "model",
        requestId: action === "open_request" ? v.turn.requestId : null,
        page: action === "open_page" ? v.turn.page : null,
      };
    }
  } catch (err) {
    if (!(err instanceof LlmUnavailable)) throw err;
    deps.log("warn", "concierge.llm_unavailable", { attempts: err.attempts });
    return {
      ...fixed(unavailableReply(), language, "handoff_to_form", [], "llm_unavailable"),
      usage,
      toolCalls,
    };
  }
  return {
    ...fixed(unavailableReply(), language, "handoff_to_form", [], "schema_rejected"),
    usage,
    toolCalls,
    model,
    location,
  };
}
