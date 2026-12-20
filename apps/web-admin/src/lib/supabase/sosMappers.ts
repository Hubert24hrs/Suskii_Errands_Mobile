// Row → view mapping for the SOS queue: `sos_status` and a country pack's emergency numbers.
// Pure and import-free at runtime (type imports only), so `node --test` can load it.

import type { SosEmergencyNumber, SosStatus } from '@/mocks/types';

type Row = Record<string, unknown>;

const STATUS: Record<string, SosStatus> = {
  open: 'active',
  acknowledged: 'acknowledged',
  dispatched: 'dispatched',
  resolved: 'resolved',
  false_alarm: 'false_alarm',
};

/** An unknown status reads as active: a queue that hides an alert it cannot read is worse. */
export function sosStatusFromWire(value: unknown): SosStatus {
  return STATUS[String(value)] ?? 'active';
}

/** `countries.config` → its `client.emergency_numbers`, skipping any entry without a number. */
export function emergencyNumbersFromConfig(config: unknown): SosEmergencyNumber[] {
  const client = isRow(config) ? config['client'] : undefined;
  const list = isRow(client) ? client['emergency_numbers'] : undefined;
  if (!Array.isArray(list)) return [];
  return list.flatMap((entry) => {
    if (!isRow(entry)) return [];
    const number = typeof entry['number'] === 'string' ? entry['number'].trim() : '';
    if (number === '') return [];
    const labelKey = typeof entry['label_key'] === 'string' ? entry['label_key'] : '';
    return [{ labelKey, number }];
  });
}

function isRow(value: unknown): value is Row {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}
