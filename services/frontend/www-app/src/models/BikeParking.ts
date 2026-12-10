import type {
  FilterSpecification,
  LngLat,
  Map as MaplibreMap,
} from 'maplibre-gl';
import badgeUrl from 'src/assets/bike-parking.svg?inline';

const SOURCE_ID = 'openmaptiles';
const LAYER_ID = 'bike_parking_near_stops';
const IMAGE_ID = 'bike_parking';
const WALKING_DISTANCE_METERS = 50;
const MIN_ZOOM = 15;

/// The bicycle parking within a short walk of where a bike trip stops, drawn only up close.
export default class BikeParking {
  /// What's on the map, so a badge that finishes loading after it's hidden draws nothing.
  private static shown?: BikeParking;

  /// Each stop after the start: the vias, then the destination.
  constructor(private stops: LngLat[]) {}

  /// Shows the parking near `stops`, or none when there aren't any.
  static showNear(map: MaplibreMap, stops: LngLat[]) {
    if (stops.length > 0) {
      new BikeParking(stops).show(map);
    } else {
      BikeParking.hide(map);
    }
  }

  static hide(map: MaplibreMap) {
    BikeParking.shown = undefined;
    if (map.getLayer(LAYER_ID)) map.removeLayer(LAYER_ID);
  }

  async show(map: MaplibreMap) {
    BikeParking.shown = this;
    if (!map.getSource(SOURCE_ID)) {
      map.once('load', () => BikeParking.shown === this && this.show(map));
      return;
    }
    const image = await loadBadge();
    if (BikeParking.shown !== this) return;
    if (!map.hasImage(IMAGE_ID)) {
      map.addImage(IMAGE_ID, image, { pixelRatio: 2 });
    }
    if (map.getLayer(LAYER_ID)) {
      map.setFilter(LAYER_ID, this.filter);
      return;
    }
    map.addLayer({
      id: LAYER_ID,
      type: 'symbol',
      source: SOURCE_ID,
      'source-layer': 'poi',
      minzoom: MIN_ZOOM,
      filter: this.filter,
      layout: {
        'icon-image': IMAGE_ID,
        'icon-allow-overlap': true,
      },
    });
  }

  private get filter(): FilterSpecification {
    const coordinates = this.stops.map(({ lng, lat }) => [lng, lat]);
    return [
      'all',
      ['==', ['get', 'class'], 'bicycle_parking'],
      [
        '<=',
        ['distance', { type: 'MultiPoint', coordinates }],
        WALKING_DISTANCE_METERS,
      ],
    ];
  }
}

/// Loads the badge once, for every map it's added to.
function loadBadge(): Promise<HTMLImageElement> {
  badge ??= (async () => {
    const image = new Image();
    image.src = badgeUrl;
    await image.decode();
    return image;
  })();
  return badge;
}
let badge: Promise<HTMLImageElement> | undefined;
