// A point as the server sends it, for the console's raw table reads (the same decoder as
// apps/web-customer/src/lib/supabase/mappers.ts).

import type { GeoPoint } from '@/mocks/types';

import type { Row } from './gateway';

/**
 * A point as the server sends it. A `geography` column read through PostgREST arrives as hex
 * EWKB (`0101000020E6100000…`), because PostGIS gives `geography` no JSON cast, and every spatial
 * column in the schema is a `geography`. An RPC that builds GeoJSON sends
 * `{type: 'Point', coordinates: [lng, lat]}`. Both are read; anything else is no point (audit
 * 2026-12-19b, A.17).
 */
export function geoPointFromWire(value: unknown): GeoPoint | undefined {
  if (typeof value === 'string') return geoPointFromEwkbHex(value);
  if (value === null || typeof value !== 'object' || Array.isArray(value)) {
    return undefined;
  }
  const coords = (value as Row)['coordinates'];
  if (!Array.isArray(coords) || coords.length < 2) return undefined;
  const lng = typeof coords[0] === 'number' ? coords[0] : undefined;
  const lat = typeof coords[1] === 'number' ? coords[1] : undefined;
  if (lat === undefined || lng === undefined) return undefined;
  return validPoint(lat, lng);
}

/**
 * (E)WKB: a byte-order byte, a uint32 geometry type (bit 0x20000000 says a 4-byte SRID follows),
 * then x (longitude) and y (latitude) as float64s.
 */
function geoPointFromEwkbHex(hex: string): GeoPoint | undefined {
  if (hex.length < 42 || hex.length % 2 !== 0 || !/^[0-9a-fA-F]+$/.test(hex)) return undefined;
  const bytes = new Uint8Array(hex.length / 2);
  for (let i = 0; i < bytes.length; i++) bytes[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  if (bytes[0] !== 0 && bytes[0] !== 1) return undefined;
  const little = bytes[0] === 1;
  const view = new DataView(bytes.buffer);
  const type = view.getUint32(1, little);
  // 1 is a point; ISO WKB writes a point with Z or M as 1001, 2001 or 3001.
  if ((type & 0x0fffffff) % 1000 !== 1) return undefined;
  const at = (type & 0x20000000) !== 0 ? 9 : 5;
  if (bytes.length < at + 16) return undefined;
  return validPoint(view.getFloat64(at + 8, little), view.getFloat64(at, little));
}

function validPoint(lat: number, lng: number): GeoPoint | undefined {
  return Number.isFinite(lat) && Number.isFinite(lng) && Math.abs(lat) <= 90 && Math.abs(lng) <= 180
    ? { latitude: lat, longitude: lng }
    : undefined;
}
