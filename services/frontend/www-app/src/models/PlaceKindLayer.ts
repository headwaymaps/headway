import type {
  DataDrivenPropertyValueSpecification,
  Map as MaplibreMap,
  MapGeoJSONFeature,
  MapLayerMouseEvent,
  PointLike,
} from 'maplibre-gl';
import PlaceKind from 'src/models/PlaceKind';

const LAYER_ID = 'searched_poi';
const OTHER_PLACES_OPACITY = 0.3;

type OpacityProperty = 'icon-opacity' | 'text-opacity';
type Opacity = DataDrivenPropertyValueSpecification<number> | undefined;

/// Draws every place of one kind, and dims the rest.
export default class PlaceKindLayer {
  /// The style's own opacities of what's dimmed.
  private undimmed: [string, OpacityProperty, Opacity][] = [];

  constructor(
    private map: MaplibreMap,
    private onClick: (place: MapGeoJSONFeature) => void,
  ) {}

  /// Whether one of the drawn places is at `point` on screen, covering whatever else is there.
  static covers(map: MaplibreMap, point: PointLike): boolean {
    return map.queryRenderedFeatures(point, { layers: [LAYER_ID] }).length > 0;
  }

  show(kind: PlaceKind) {
    this.map.setFilter(LAYER_ID, ['==', ['get', 'subclass'], kind.subclass]);
    this.map.setLayoutProperty(LAYER_ID, 'visibility', 'visible');
    this.dimOtherPlaces();
    this.stopListening();
    this.map.on('click', LAYER_ID, this.didClick);
    this.map.on('mouseenter', LAYER_ID, this.didEnter);
    this.map.on('mouseleave', LAYER_ID, this.didLeave);
  }

  hide() {
    this.map.setLayoutProperty(LAYER_ID, 'visibility', 'none');
    this.undimOtherPlaces();
    this.stopListening();
    this.didLeave();
  }

  private didClick = ({ features }: MapLayerMouseEvent) => {
    this.onClick(features![0]!);
  };

  private didEnter = () => {
    this.map.getCanvas().style.cursor = 'pointer';
  };

  private didLeave = () => {
    this.map.getCanvas().style.cursor = '';
  };

  private stopListening() {
    this.map.off('click', LAYER_ID, this.didClick);
    this.map.off('mouseenter', LAYER_ID, this.didEnter);
    this.map.off('mouseleave', LAYER_ID, this.didLeave);
  }

  private dimOtherPlaces() {
    if (this.undimmed.length > 0) return;
    for (const { id } of this.map.getStyle().layers) {
      if (!id.startsWith('poi_')) continue;
      for (const property of ['icon-opacity', 'text-opacity'] as const) {
        this.undimmed.push([
          id,
          property,
          this.map.getPaintProperty(id, property) as Opacity,
        ]);
        this.map.setPaintProperty(id, property, OTHER_PLACES_OPACITY);
      }
    }
  }

  private undimOtherPlaces() {
    for (const [id, property, opacity] of this.undimmed) {
      this.map.setPaintProperty(id, property, opacity);
    }
    this.undimmed = [];
  }
}
