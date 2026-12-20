// Rules that run before and after the model, and that it cannot overrule (ai-design §6.4).
//
// Distress is rules first: a phrase list in English and Pidgin, matched on the raw message before
// redaction. Either this or the model's flag shows the SOS card. False positives are acceptable
// here and misses are not, so the list is broad on purpose and the response is an offer of help,
// never an accusation.

const DISTRESS = [
  /\b(help me|save me|i('| a)?m in danger|in danger|i('| a)?m scared|i am scared|being followed|following me)\b/i,
  /\b(kidnap\w*|abduct\w*|rap(e|ed|ing)|assault\w*|attack(ed|ing)?|stab(bed)?|shot|gun|bleeding|robb(ed|ery|ers?))\b/i,
  /\b(he|she|they|someone|somebody|man|driver|rider) (is |are )?(hitting|beating|touching|threatening)\b/i,
  /\b(dem|e|im|una) (wan|dey) (kill|kidnap|beat|attack) me\b/i,
  /\b(e don happen to me|dem don hold me|i no fit comot|abeg help|help o+|somebody dey follow me|dey follow me)\b/i,
  /\b(call (the )?police|police!|emergency)\b/i,
];

export function looksLikeDistress(text: string): boolean {
  return DISTRESS.some((rule) => rule.test(text));
}

// English only (ADR-0032): every fixed reply is in English, including to somebody who writes in
// Pidgin, whose distress phrases above are still recognised.
// It is also the reply when the model raises the distress flag (handler.ts), and the bare word
// "emergency" matches above, so it has to hold for somebody who is only asking a question. Only a
// customer has an SOS button, and nothing is paused: the next message is answered as usual.
export function sosReply(): string {
  return "Your safety comes first. If you are in danger, call the emergency services now: Suskii is not an emergency service. If you are the customer on an errand that is under way, the red SOS button on its screen alerts Suskii's safety team. Your request can wait.";
}

export function unavailableReply(): string {
  return "Ask Suskii isn't available right now. You can still post your errand: tap “Use the form”.";
}

// Why Ask Suskii is not answering this message, from concierge_begin_turn (20261103120200). Each
// says when it comes back, and every one leaves the form working, so the assistant never looks
// broken when it is only rationed.
export function limitReply(reason: string): string {
  const form = " What we have so far is on the form: tap “Use the form” to finish.";
  switch (reason) {
    case "day":
      return "You have reached your daily Suskii AI usage limit. Please come back tomorrow." + form;
    case "month":
      return "You have used your monthly AI allowance. Each message comes back 30 days after you sent it." + form;
    case "budget":
      return "Suskii AI is taking a short break. Please try again later." + form;
    case "suspended":
      return "Suskii AI isn't available on your account right now. Contact support if you think this is a mistake." +
        form;
    case "minute":
    case "cooldown":
      return "You're sending messages a little fast. Please wait a moment and send it again.";
    default:
      return "This conversation has reached its limit." + form;
  }
}
