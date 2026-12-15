import { expression, latest } from '@maplibre/maplibre-gl-style-spec';
import type {
  ExpressionSpecification,
  FeatureIdentifier,
  GeoJSONFeature,
  Map as MaplibreMap,
  Marker,
} from 'maplibre-gl';
import type { BaseMapInterface } from 'src/components/BaseMap.vue';
import type Place from 'src/models/Place';
import Markers from 'src/utils/Markers';

const LAYER_ID = 'selected_poi';
const SOURCE_ID = 'openmaptiles';
const SOURCE_LAYER_ID = 'poi';
const SAME_SPOT_METERS = 1;
let finishLowering: (() => void) | undefined;

const medallionUrls = import.meta.glob<string>('../assets/selected/*.svg', {
  eager: true,
  query: '?url',
  import: 'default',
});

/// Marks the place being looked at by raising its badge, or with a pin until the map has its badge.
export default class SelectedBadge {
  private isHidden = false;
  private raised?: FeatureIdentifier;
  private marker?: Marker;

  constructor(
    private map: MaplibreMap,
    private baseMap: BaseMapInterface,
    private place: Place,
    private markerKey: string,
  ) {}

  show() {
    finishLowering?.();
    if (this.raise()) return;
    this.baseMap.pushMarker(
      this.markerKey,
      Markers.active(this.place.id.kind).setLngLat(this.place.point),
    );
    if (this.filter) this.map.on('idle', this.raise);
  }

  hide() {
    this.isHidden = true;
    this.map.off('idle', this.raise);
    this.map.setLayoutProperty(LAYER_ID, 'visibility', 'none');
    const raised = this.raised;
    const marker = this.marker;
    const animation = marker
      ?.getElement()
      .querySelector('img')
      ?.getAnimations()[0];
    if (!raised || !marker || !animation) {
      if (raised) this.map.removeFeatureState(raised);
      return;
    }

    // Keep the departing badge independent of page marker cleanup while it settles.
    this.baseMap.releaseMarker(this.markerKey);
    const finish = () => {
      if (finishLowering !== finish) return;
      finishLowering = undefined;
      marker.remove();
      this.map.removeFeatureState(raised);
    };
    finishLowering = finish;
    animation.reverse();
    animation.finished.then(finish, finish);
  }

  /// Whether the map has the place's badge.
  private raise = (): boolean => {
    const filter = this.filter;
    if (!filter) return false;
    const [feature] = this.map.querySourceFeatures(SOURCE_ID, {
      sourceLayer: SOURCE_LAYER_ID,
      filter,
    });
    const medallionUrl = feature && this.medallionUrl(feature);
    if (!medallionUrl) return false;
    this.map.off('idle', this.raise);
    this.map.setFilter(LAYER_ID, filter);
    this.map.setLayoutProperty(LAYER_ID, 'visibility', 'visible');

    const { coordinates } = feature.geometry as GeoJSON.Point;
    const medallion = new Image();
    medallion.src = medallionUrl;
    // The badge already there stays until there's something to raise in its place.
    const swap = () => {
      if (this.isHidden) return;
      this.raised = {
        source: SOURCE_ID,
        sourceLayer: SOURCE_LAYER_ID,
        id: feature.id!,
      };
      this.map.setFeatureState(this.raised, { selected: true });
      this.marker = Markers.selectedBadge(medallion).setLngLat(
        coordinates as [number, number],
      );
      this.baseMap.pushMarker(this.markerKey, this.marker);
    };
    medallion.decode().then(swap, swap);
    return true;
  };

  /// The style knows which medallion a place gets.
  private medallionUrl({ properties }: GeoJSONFeature): string | undefined {
    const icon = expression.createPropertyExpression(
      this.map.getLayoutProperty(LAYER_ID, 'icon-image'),
      'layout',
      latest.layout_symbol['icon-image'] as unknown as Parameters<
        typeof expression.createPropertyExpression
      >[2],
    );
    if (icon.result !== 'success') return undefined;
    const name = icon.value.evaluate(
      { zoom: this.map.getZoom() },
      { type: 1, properties },
    );
    return medallionUrls[`../assets/selected/${name}.svg`];
  }

  /// Picks the place out of the tiles. Undefined for what isn't from OpenStreetMap, like an address.
  private get filter(): ExpressionSpecification | undefined {
    const { location, kind } = this.place.id;
    const osmId = this.place.id.osmVenueId();
    if (osmId) return ['==', ['id'], osmId.tileFeatureId];
    if (!location) return undefined;
    const isHere: ExpressionSpecification = [
      '<=',
      ['distance', { type: 'Point', coordinates: location.toArray() }],
      SAME_SPOT_METERS,
    ];
    return kind
      ? ['all', ['==', ['get', 'subclass'], kind.subclass], isHere]
      : isHere;
  }
}
