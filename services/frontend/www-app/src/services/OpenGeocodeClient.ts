import { LngLat } from 'maplibre-gl';

type FeatureCollection = GeoJSON.FeatureCollection<GeoJSON.Point>;

export default class OpenGeocodeClient {
  /// Suggestions for partial text. When `/autocomplete` has none, the text is
  /// tried as a complete place name, then as an address.
  static async autocomplete(
    text: string,
    focus?: LngLat,
  ): Promise<FeatureCollection> {
    const params = new URLSearchParams({ q: text });
    if (focus) {
      params.set('focus', `${focus.lng},${focus.lat}`);
    }
    for (const endpoint of ['autocomplete', 'places', 'geocode']) {
      const results = await OpenGeocodeClient.get(endpoint, params);
      if (results.features.length > 0) {
        return withBbox(results);
      }
    }
    return { type: 'FeatureCollection', features: [] };
  }

  static async findById(id: string): Promise<FeatureCollection> {
    return OpenGeocodeClient.get('places', new URLSearchParams({ ids: id }));
  }

  static async findByLocation(location: LngLat): Promise<FeatureCollection> {
    return OpenGeocodeClient.get(
      'reverse',
      new URLSearchParams({
        lon: location.lng.toString(),
        lat: location.lat.toString(),
      }),
    );
  }

  private static async get(
    endpoint: string,
    params: URLSearchParams,
  ): Promise<FeatureCollection> {
    const response = await fetch(`/opengeocode/${endpoint}?${params}`);
    if (!response.ok) {
      throw new Error(
        `error response from opengeocode ${endpoint}: ${response.status}`,
      );
    }
    return await response.json();
  }
}

function withBbox(results: FeatureCollection): FeatureCollection {
  const lngs = results.features.map((f) => f.geometry.coordinates[0]!);
  const lats = results.features.map((f) => f.geometry.coordinates[1]!);
  return {
    ...results,
    bbox: [
      Math.min(...lngs),
      Math.min(...lats),
      Math.max(...lngs),
      Math.max(...lats),
    ],
  };
}
