// The SOS queue's rules on the console side: which alerts are open, what the console offers on
// each, and the tap-to-call link for the raiser's number. Pure and import-free at runtime (type
// imports only), so `node --test` can load it.

import type { SosStatus } from '../mocks/types';

/** Open is every status before closing: the set raise_sos and sos_contact_phone treat as open. */
export function isOpenSos(status: SosStatus): boolean {
  return status !== 'resolved' && status !== 'false_alarm';
}

/** What the console offers on an alert. `update_sos_incident` itself accepts more. */
export interface SosActions {
  acknowledge: boolean;
  dispatch: boolean;
  addNote: boolean;
  close: boolean;
}

export function sosActions(status: SosStatus): SosActions {
  // Any change to an alert nobody has acknowledged stamps the acknowledgement and stops the
  // escalation, so before Acknowledge only Acknowledge and closing are offered.
  const handled = status === 'acknowledged' || status === 'dispatched';
  return {
    acknowledge: status === 'active',
    dispatch: status === 'acknowledged',
    addNote: handled,
    close: isOpenSos(status),
  };
}

/** A tel: link for an E.164 number, or undefined when the value is not one. */
export function telHref(phone: string): string | undefined {
  const compact = phone.replace(/[\s().-]/g, '');
  return /^\+[1-9]\d{6,14}$/.test(compact) ? `tel:${compact}` : undefined;
}
