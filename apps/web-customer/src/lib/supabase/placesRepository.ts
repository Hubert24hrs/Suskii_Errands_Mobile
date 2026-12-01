// PlacesRepository over `my_home_place` / `set_home_place` and the `geocode`
// Edge Function. Mirrors packages/suskii_data/lib/src/supabase/
// supabase_places_repository.dart.

import type { GeoPoint, HomePlace } from '@/mocks/types';

import type { SupabaseGateway } from './gateway';

export class SupabasePlacesRepository {
  constructor(private readonly gateway: SupabaseGateway) {}

  async getHomePlace(): Promise<HomePlace | null> {
    const rows = (await this.gateway.rpc('my_home_place')) as Array<Record<string, unknown>> | null;
    const row = rows?.[0];
    if (!row) return null;
    return {
      id: String(row['place_id']),
      label: String(row['label']),
      point: { latitude: Number(row['lat']), longitude: Number(row['lng']) },
    };
  }

  async setHomePlace(label: string, point: GeoPoint, idempotencyKey: string): Promise<HomePlace> {
    const id = await this.gateway.rpc('set_home_place', {
      p_idempotency_key: idempotencyKey,
      p_label: label.trim(),
      p_lat: point.latitude,
      p_lng: point.longitude,
    });
    return { id: String(id), label: label.trim(), point };
  }

  /** The Google Geocoding API through the function, whose key stays server-side. */
  async reverseGeocode(point: GeoPoint, language?: string): Promise<string | null> {
    const answer = await this.gateway.invokeFunction('geocode', {
      lat: point.latitude,
      lng: point.longitude,
      ...(language ? { language } : {}),
    });
    const label = answer['label'];
    return typeof label === 'string' && label.trim() !== '' ? label.trim() : null;
  }
}
