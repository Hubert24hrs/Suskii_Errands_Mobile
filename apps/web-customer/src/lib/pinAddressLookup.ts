// The address under the map's pin: one lookup once the map has come to rest, none for a nudge, and
// no late answer for a spot the pin has left. Mirrors PinAddressLookup in
// apps/mobile/lib/app/maps.dart.

import type { GeoPoint } from '@/mocks/types';

/** How long the map must rest before the pin's address is looked up. */
export const ADDRESS_DEBOUNCE_MS = 1200;
/** Smaller moves keep the address the pin already has. */
export const ADDRESS_MIN_MOVE_METRES = 25;
/** A lookup that takes longer than this counts as one that found nothing. */
export const ADDRESS_LIMIT_MS = 10_000;

/** Metres between two points; equirectangular, exact enough for tens of metres. */
export function metresBetween(a: GeoPoint, b: GeoPoint): number {
  const rad = Math.PI / 180;
  const x = (b.longitude - a.longitude) * rad * Math.cos(((a.latitude + b.latitude) / 2) * rad);
  const y = (b.latitude - a.latitude) * rad;
  return 6_371_000 * Math.sqrt(x * x + y * y);
}

export class PinAddressLookup {
  private last: { point: GeoPoint; within: number } | undefined;
  private timer: ReturnType<typeof setTimeout> | undefined;
  private request = 0;
  private asking = false;
  private waiting = false;

  constructor(
    private readonly page: {
      lookUp: (point: GeoPoint) => Promise<string | null>;
      onAddress: (label: string) => void;
      /** No address was found, whatever the reason; `left`: the pin is not where the last one was. */
      onNothing?: (left: boolean) => void;
      /** The pin's address is on its way: from its coming to rest on a new spot to the answer. */
      onWaiting?: (waiting: boolean) => void;
    },
  ) {}

  /**
   * `point` came with its address: a saved one, or one that was searched for. Nothing is looked up
   * there or `within` metres of it, and a lookup on its way for the spot before is dropped.
   */
  mark(point: GeoPoint | undefined, within = ADDRESS_MIN_MOVE_METRES): void {
    this.cancel();
    this.request++;
    this.asking = false;
    this.last = point && { point, within };
    this.tell();
  }

  /** The pin came to rest on `point`. */
  settled(point: GeoPoint): void {
    // What was waiting was for a spot the pin has left.
    this.cancel();
    if (!this.near(point)) this.timer = setTimeout(() => void this.now(point), ADDRESS_DEBOUNCE_MS);
    this.tell();
  }

  /** Looks `point` up straight away ("Use my location"). */
  async now(point: GeoPoint): Promise<void> {
    this.cancel();
    const request = ++this.request;
    // Without an answer, the spot asked about last has no address to keep either.
    const left = this.asking || !this.near(point);
    this.last = { point, within: ADDRESS_MIN_MOVE_METRES };
    this.asking = true;
    this.tell();
    let label: string | null = null;
    let limit: ReturnType<typeof setTimeout> | undefined;
    try {
      label = await Promise.race([
        this.page.lookUp(point),
        new Promise<null>((resolve) => {
          limit = setTimeout(() => resolve(null), ADDRESS_LIMIT_MS);
        }),
      ]);
    } catch {
      // No geocoder, the allowance spent or no network: the customer types.
    }
    clearTimeout(limit);
    if (request !== this.request) return;
    this.asking = false;
    if (label) this.page.onAddress(label);
    else this.page.onNothing?.(left);
    this.tell();
  }

  private near(point: GeoPoint): boolean {
    return this.last !== undefined && metresBetween(this.last.point, point) < this.last.within;
  }

  private cancel(): void {
    clearTimeout(this.timer);
    this.timer = undefined;
  }

  private tell(): void {
    const waiting = this.asking || this.timer !== undefined;
    if (waiting === this.waiting) return;
    this.waiting = waiting;
    this.page.onWaiting?.(waiting);
  }
}
