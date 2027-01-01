import type { DeliveryResult, NotificationMessage, NotificationSender, PushTarget } from "./sender.ts";

// The platform's own emails (ADR-0079), through Resend. The codes for signing up are not among them:
// Supabase Auth sends those itself. Read 2027-01-01 from Resend's reference (POST /emails, idempotency
// keys, errors): a request without a User-Agent is refused, and an Idempotency-Key is remembered for a day.

export interface ResendSenderOptions {
  apiKey: string;
  /** `dispatch_mail_address`: where it goes, or why it does not go. */
  address(userId: string): Promise<{ address: string | null; reason: string | null }>;
  fetch?: typeof fetch;
}

const SITE = "https://app.suskiierrand.com/en";
const FROM = "Suskii <no-reply@suskiierrand.com>";
const SUPPORT = "support@suskiierrand.com";

interface Mail {
  subject: string;
  text: string[];
  link: { label: string; url: string };
  after?: string;
}

/**
 * What each email says. Whoever else reads the mailbox learns that the person asked to work with Suskii,
 * and nothing more: no name, no kind of ID, no number, no reason.
 */
export const MAILS: Readonly<Record<string, Mail>> = {
  id_approved: {
    subject: "Your ID is approved",
    text: ["We checked your ID and approved it. You can now send offers for errands near you."],
    link: { label: "Open Suskii", url: `${SITE}/provider` },
    after: "With the Suskii app on your Android phone, the phone rings when there is a new errand near you.",
  },
  id_refused: {
    subject: "Please send your ID again",
    text: [
      "We looked at the ID you sent and could not approve it. Suskii tells you why, and you can send it again there.",
    ],
    link: { label: "See why and send it again", url: `${SITE}/provider/verification` },
  },
};

const FOOT =
  `You get this email because you asked to work with Suskii. We never ask for your password or your ID number by email. Questions: ${SUPPORT}`;

export class ResendSender implements NotificationSender {
  readonly name = "resend";
  readonly channel = "email" as const;
  private readonly fetchFn: typeof fetch;

  constructor(private readonly options: ResendSenderOptions) {
    this.fetchFn = options.fetch ?? fetch;
  }

  async send(message: NotificationMessage, _targets: PushTarget[], signal: AbortSignal): Promise<DeliveryResult> {
    const skip = (reason: string): DeliveryResult => ({ ok: false, skipped: true, provider: this.name, reason });
    // Both apps store email as on beside other switches, so the channel alone means nothing.
    const mail = Object.hasOwn(MAILS, message.mail ?? "") ? MAILS[message.mail!] : undefined;
    if (!mail) return skip("no_mail_for_this_notice");
    const { address, reason } = await this.options.address(message.userId);
    if (!address) return skip(reason ?? "mail_no_address");

    const response = await this.fetchFn("https://api.resend.com/emails", {
      method: "POST",
      headers: {
        authorization: `Bearer ${this.options.apiKey}`,
        "content-type": "application/json",
        "user-agent": "notifications-worker/1.0",
        // An answer that got lost is asked for again, and the person still gets one email.
        "idempotency-key": `notification-${message.notificationId}`,
      },
      body: JSON.stringify({
        from: FROM,
        to: [address],
        reply_to: SUPPORT,
        subject: mail.subject,
        text: plain(mail),
        html: html(mail),
      }),
      signal,
    });
    if (response.ok) return { ok: true, provider: this.name };
    const error = await errorName(response);
    // Sent before, with words that have changed since. It is in their mailbox.
    if (error === "invalid_idempotent_request") return { ok: true, provider: this.name };
    return { ok: false, provider: this.name, reason: `resend_${error || response.status}` };
  }
}

function plain(mail: Mail): string {
  return [...mail.text, `${mail.link.label}: ${mail.link.url}`, ...(mail.after ? [mail.after] : []), FOOT].join("\n\n");
}

function html(mail: Mail): string {
  const p = (text: string) => `<p>${text}</p>`;
  return [
    `<h2>${mail.subject}</h2>`,
    ...mail.text.map(p),
    p(`<a href="${mail.link.url}">${mail.link.label}</a>`),
    ...(mail.after ? [p(mail.after)] : []),
    `<p style="font-size:13px;color:#555555">${FOOT}</p>`,
  ].join("\n");
}

/** The name of Resend's error, in the form `reason_key` takes. */
async function errorName(response: Response): Promise<string> {
  try {
    const { name } = await response.json() as { name?: unknown };
    return typeof name === "string" ? name.toLowerCase().replace(/[^a-z0-9_]/g, "").slice(0, 40) : "";
  } catch {
    return "";
  }
}
