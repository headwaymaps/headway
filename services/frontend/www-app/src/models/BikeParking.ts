import type {
  FilterSpecification,
  LngLat,
  Map as MaplibreMap,
} from 'maplibre-gl';

const SOURCE_ID = 'openmaptiles';
const LAYER_ID = 'bike_parking_near_stops';
const MEDALLION = 'poi_bicycle_parking';
/// A layer of the style's own, whose medallions these match in size.
const PLACES_LAYER_ID = 'poi_ranked';
const WALKING_DISTANCE_METERS = 50;
const MIN_ZOOM = 15;

/// The bicycle parking within a short walk of where a bike trip stops, drawn only up close.
export default class BikeParking {
  /// What's on the map, so parking hidden before the map loads stays hidden.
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

  show(map: MaplibreMap) {
    BikeParking.shown = this;
    if (!map.getSource(SOURCE_ID)) {
      map.once('load', () => BikeParking.shown === this && this.show(map));
      return;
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
        'icon-image': MEDALLION,
        'icon-size': map.getLayoutProperty(PLACES_LAYER_ID, 'icon-size'),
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
