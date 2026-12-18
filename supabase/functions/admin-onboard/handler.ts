// An admin opens an account for a person or a business (owner brief 2026-12-10).
//
// Only the Auth admin API can create a sign-in, so this runs in three steps, and the order is
// the point:
//   1. `admin_onboarding_authorise` runs **as the admin**, so the database checks the second
//      factor, the role (super admin, or a country admin for that country) and the country.
//   2. Only then does the service role create the sign-in: confirmed, no password. Sign-in is
//      email and password since 1.5.0, so an email is required: the person sets their password
//      with Forgot password. A phone is optional and is kept on the account for contact.
//   3. `gateway_complete_onboarding` (service role) names the account, sets up the provider
//      profile or the business, and records who onboarded whom.
// If step 3 refuses, the sign-in from step 2 is deleted, so a refusal leaves nothing behind.

import { MAX_CLIENT_JSON_BYTES, readJsonObject } from "../_shared/body.ts";
import { errorResponse, json } from "../_shared/http.ts";

export type OnboardPayload = {
  account_kind: "individual" | "business";
  purpose: "customer" | "provider";
  country_code: string;
  full_name: string;
  email?: string;
  phone?: string;
  legal_name?: string;
  registration_number?: string;
  business_type?: string;
  tax_id?: string;
  industry?: string;
  address_line?: string;
  city?: string;
  state_region?: string;
  contact_email?: string;
  contact_phone?: string;
};

export type OnboardDeps = {
  /** The caller's user id, from the verified token. */
  actorId(): string;
  /** `admin_onboarding_authorise` as the caller; raises the wire code. */
  authorise(country: string): Promise<void>;
  /** Creates a confirmed sign-in; returns its id, or throws AccountExistsError. */
  createUser(
    input: { email?: string; phone?: string; country: string },
  ): Promise<string>;
  /** `gateway_complete_onboarding` as the service role; raises the wire code. */
  complete(
    actor: string,
    userId: string,
    payload: OnboardPayload,
  ): Promise<{ organization_id: string | null }>;
  /** Undoes step 2 when step 3 refuses. */
  deleteUser(userId: string): Promise<void>;
  log(
    level: "info" | "warn" | "error",
    message: string,
    fields?: Record<string, unknown>,
  ): void;
};

export class WireError extends Error {
  constructor(readonly code: string) {
    super(code);
  }
}
export class AccountExistsError extends Error {}

const EMAIL = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;
const PHONE = /^\+[0-9]{7,15}$/;
const COUNTRY = /^[A-Z]{2}$/;
const BUSINESS_TYPES = new Set([
  "limited_company",
  "public_company",
  "sole_proprietorship",
  "partnership",
  "ngo",
  "government",
  "other",
]);

const STATUS_FOR: Record<string, number> = {
  ERR_UNAUTHENTICATED: 401,
  ERR_PERMISSION_DENIED: 403,
  ERR_COUNTRY_NOT_SUPPORTED: 400,
  ERR_INVALID_ARGUMENT: 400,
  ERR_ORGANIZATION_ALREADY_REGISTERED: 409,
  ERR_ALREADY_IN_ORGANIZATION: 409,
  ERR_ACCOUNT_EXISTS: 409,
};

function str(v: unknown, max: number): string | undefined {
  if (v === undefined || v === null || v === "") return undefined;
  if (typeof v !== "string") throw new WireError("ERR_INVALID_ARGUMENT");
  const t = v.trim();
  if (t.length === 0) return undefined;
  if (t.length > max) throw new WireError("ERR_INVALID_ARGUMENT");
  return t;
}

/** Validates the body into a payload, or throws ERR_INVALID_ARGUMENT. */
export function parsePayload(body: unknown): OnboardPayload {
  if (body === null || typeof body !== "object") {
    throw new WireError("ERR_INVALID_ARGUMENT");
  }
  const b = body as Record<string, unknown>;
  const kind = b.account_kind;
  const purpose = b.purpose;
  if (
    (kind !== "individual" && kind !== "business") ||
    (purpose !== "customer" && purpose !== "provider")
  ) {
    throw new WireError("ERR_INVALID_ARGUMENT");
  }
  const country = str(b.country_code, 2)?.toUpperCase();
  const fullName = str(b.full_name, 80);
  const email = str(b.email, 254)?.toLowerCase();
  const phone = str(b.phone, 16)?.replace(/[\s-]/g, "");
  if (!country || !COUNTRY.test(country) || !fullName) {
    throw new WireError("ERR_INVALID_ARGUMENT");
  }
  if (!email || !EMAIL.test(email)) throw new WireError("ERR_INVALID_ARGUMENT");
  if (phone && !PHONE.test(phone)) throw new WireError("ERR_INVALID_ARGUMENT");
  const p: OnboardPayload = {
    account_kind: kind,
    purpose,
    country_code: country,
    full_name: fullName,
    email,
    phone,
  };
  if (kind === "business") {
    p.legal_name = str(b.legal_name, 160);
    p.registration_number = str(b.registration_number, 40);
    p.business_type = str(b.business_type, 40);
    if (
      !p.legal_name || !p.registration_number || !p.business_type ||
      !BUSINESS_TYPES.has(p.business_type)
    ) {
      throw new WireError("ERR_INVALID_ARGUMENT");
    }
    p.tax_id = str(b.tax_id, 40);
    p.industry = str(b.industry, 80);
    p.address_line = str(b.address_line, 200);
    p.city = str(b.city, 80);
    p.state_region = str(b.state_region, 80);
    p.contact_email = str(b.contact_email, 254);
    p.contact_phone = str(b.contact_phone, 16);
  }
  return p;
}

export function createOnboardHandler(deps: OnboardDeps) {
  return async (req: Request): Promise<Response> => {
    if (req.method !== "POST") {
      return errorResponse(405, "ERR_METHOD_NOT_ALLOWED");
    }
    const body = await readJsonObject(req, MAX_CLIENT_JSON_BYTES);
    if (!body.ok) return body.response;
    let payload: OnboardPayload;
    try {
      payload = parsePayload(body.value);
    } catch {
      return errorResponse(400, "ERR_INVALID_ARGUMENT");
    }

    const actor = deps.actorId();
    try {
      await deps.authorise(payload.country_code);
    } catch (err) {
      return refuse(deps, err, "authorise");
    }

    let userId: string;
    try {
      userId = await deps.createUser({
        email: payload.email,
        phone: payload.phone,
        country: payload.country_code,
      });
    } catch (err) {
      if (err instanceof AccountExistsError) {
        return errorResponse(409, "ERR_ACCOUNT_EXISTS");
      }
      // Auth's message can repeat the email or phone it refused, so only the error's name.
      deps.log("error", "admin-onboard: create user failed", { error_name: errorName(err) });
      throw err;
    }

    try {
      const done = await deps.complete(actor, userId, payload);
      deps.log("info", "admin-onboard: account opened", {
        kind: payload.account_kind,
        purpose: payload.purpose,
        country: payload.country_code,
      });
      return json({
        user_id: userId,
        organization_id: done.organization_id ?? null,
      });
    } catch (err) {
      try {
        await deps.deleteUser(userId);
      } catch (cleanup) {
        deps.log(
          "error",
          "admin-onboard: could not remove a half-made account",
          { user_id: userId, error_name: errorName(cleanup) },
        );
      }
      return refuse(deps, err, "complete");
    }
  };
}

/** A refusal with a code is the admin's to act on; anything else is ours, and is rethrown. */
function refuse(deps: OnboardDeps, err: unknown, step: string): Response {
  if (err instanceof WireError) {
    return errorResponse(STATUS_FOR[err.code] ?? 400, err.code);
  }
  deps.log("error", `admin-onboard: ${step} failed`, { error_name: errorName(err) });
  throw err;
}

function errorName(err: unknown): string {
  return err instanceof Error ? err.name : typeof err;
}
