<template>
  <div id="map"></div>
  <div
    v-if="contextMenu"
    class="map-context-menu"
    :style="{ left: `${contextMenu.x}px`, top: `${contextMenu.y}px` }"
  >
    <a
      :href="contextMenu.osmUrl"
      target="_blank"
      rel="noopener"
      @click="contextMenu = null"
      >{{ $t('view_in_osm') }}</a
    >
    <a
      v-if="debugEnabled"
      :href="contextMenu.streetViewUrl"
      target="_blank"
      rel="noopener"
      @click="contextMenu = null"
      >View this in Google Street View</a
    >
  </div>
  <MapDebugPanel v-if="debugEnabled && mapReady" :map="mapForDebug()" />
</template>

<script lang="ts">
import { defineComponent } from 'vue';
import ScaleControl from 'src/ui/ScaleControl';
import {
  LngLat,
  AttributionControl,
  GeoJSONSource,
  Map as MaplibreMap,
  NavigationControl,
  setWorkerUrl,
} from 'maplibre-gl';
// As of maplibre-gl 6.0.0, the worker imports a sibling `maplibre-gl-shared.mjs`
// chunk. `?worker&url` bundles those imports into the emitted worker; a plain
// `?url` would copy the file verbatim, leaving the sibling import to 404.
import maplibreWorkerUrl from 'maplibre-gl/dist/maplibre-gl-worker.mjs?worker&url';
setWorkerUrl(maplibreWorkerUrl);
import type {
  CircleLayerSpecification,
  FitBoundsOptions,
  FlyToOptions,
  LayerSpecification,
  LineLayerSpecification,
  LngLatBounds,
  LngLatBoundsLike,
  LngLatLike,
  MapLayerEventType,
  MapMouseEvent,
  MapOptions,
  MapTouchEvent,
  Marker,
  SourceSpecification,
} from 'maplibre-gl';
import 'maplibre-gl/dist/maplibre-gl.css';
import Prefs from 'src/utils/Prefs';
import Config from 'src/utils/Config';
import { mapFeatureToPlace } from 'src/utils/models';
import { debounce } from 'lodash';
import { medallionGrowth } from 'src/utils/Markers';
import Place, { PlaceId, PlaceStorage } from 'src/models/Place';
import PlaceKindLayer from 'src/models/PlaceKindLayer';
import TripLayerId from 'src/models/TripLayerId';
import env from 'src/utils/env';
import WrapperControl from 'src/ui/WrapperControl';
import DebugControl from 'src/ui/DebugControl';
import LocationControl from 'src/ui/LocationControl';
import MapDebugPanel from 'src/components/MapDebugPanel.vue';
import { debugEnabled } from 'src/utils/debug';
import { supportsHover } from 'src/utils/misc';
import { dropNextPin } from 'src/utils/Markers';

export let map: MaplibreMap | null = null;
const mapContainerId = 'map';
// A longer flight is a dizzying detour, so we jump instead.
const MAX_FLIGHT_DURATION_MS = 2500;
/// How close to look at a place.
const PLACE_ZOOM = 16;

function boundsPadding(): number {
  return Math.min(window.innerWidth, window.innerHeight) / 8;
}
export const mapStyle =
  process.env.HEADWAY_LOCAL_STYLE === 'true'
    ? '/local-style/basic-v5.json'
    : '/tileserver/style/basic-v5';

async function loadMap(): Promise<MaplibreMap> {
  let initialCenter: LngLatLike = [0, 0];
  let initialZoom = 1;

  const mostRecentMapCenter = Prefs.stored.mostRecentMapCenter;
  if (mostRecentMapCenter) {
    initialCenter = mostRecentMapCenter;
    const mostRecentMapZoom = Prefs.stored.mostRecentMapZoom;
    if (mostRecentMapZoom) {
      initialZoom = Math.min(10, mostRecentMapZoom);
    }
  }

  const mapOptions: MapOptions = {
    container: mapContainerId,
    style: mapStyle,
    center: initialCenter, // starting position [lng, lat]
    zoom: initialZoom, // starting zoom
    // Keeps the viewport in the URL as `#map=zoom/lat/lng`, the same format openstreetmap.org uses.
    hash: 'map',
    attributionControl: false,
    canvasContextAttributes: {
      antialias: true,
    },
    transformRequest: (url, resourceType) => {
      if (resourceType === 'Tile' && url.includes('areamap')) {
        return {
          url,
          headers: { Accept: 'application/vnd.maplibre-tile' },
        };
      }
      return { url };
    },
  };

  const bounds = Config.maxBounds;
  if (bounds) {
    const center: [number, number] = [
      (bounds[2] + bounds[0]) / 2,
      (bounds[3] + bounds[1]) / 2,
    ];
    const scaleFactor = 1.0 / Math.cos((3.14159 / 180) * center[1]);
    const extents = [bounds[2] - bounds[0], bounds[3] - bounds[1]];
    const maxExtent = Math.max(...extents) * scaleFactor;
    const maxBounds: LngLatBoundsLike = [
      center[0] - maxExtent,
      center[1] - maxExtent,
      center[0] + maxExtent,
      center[1] + maxExtent,
    ];
    mapOptions.maxBounds = maxBounds;
  }

  map = new MaplibreMap(mapOptions);
  return map;
}

const mapTouchTimeouts: NodeJS.Timeout[] = [];

type BaseMapEventType = 'click' | 'longpress' | 'poi_click';
type BaseMapEventHandler = (
  event: (MapMouseEvent | MapTouchEvent) & {
    features?: GeoJSON.Feature[] | undefined;
  },
) => void;

function clearAllTimeouts() {
  mapTouchTimeouts.forEach((timeout) => clearTimeout(timeout));
  mapTouchTimeouts.length = 0;
}

export interface BaseMapInterface {
  getZoom: () => number;
  getCenter: () => LngLat;
  getBounds: () => LngLatBounds;
  coveredWidth: () => number;
  flyTo: (location: LngLatLike, options?: FlyToOptions) => void;
  panBy: (offset: [number, number]) => void;
  slideUnder: (lngLat: LngLatLike, previous?: LngLatLike) => void;
  flyToPlace: (place: Place, options?: FlyToOptions) => void;
  fitBounds: (bounds: LngLatBoundsLike, options?: FitBoundsOptions) => void;
  setCursor: (key: string) => void;
  pushMarker: (key: string, marker: Marker) => void;
  hasMarker(key: string): boolean;
  removeMarker: (key: string) => void;
  removeAllMarkers: () => void;
  releaseMarker: (key: string) => void;
  removeMarkersExcept: (keys: string[]) => void;
  pushLayer: (
    key: TripLayerId,
    source: SourceSpecification,
    layer: LayerSpecification,
    beforeLayerType: string,
  ) => void;
  pushTripLayer: (
    layerId: TripLayerId,
    geometry: GeoJSON.Geometry,
    paint: LineLayerSpecification['paint'],
  ) => void;
  pushTripStopsLayer: (
    layerId: TripLayerId,
    geometry: GeoJSON.Geometry,
    paint: CircleLayerSpecification['paint'],
  ) => void;
  hasLayer: (layerId: TripLayerId) => boolean;
  removeLayersExcept: (layerIds: TripLayerId[]) => void;
  /// returns wether a layer was removed
  removeLayer: (layerId: TripLayerId) => boolean;
  removeAllLayers(): void;
  on: (
    type: keyof MapLayerEventType,
    layerId: string,
    listener: (ev: unknown) => void,
  ) => void;
  // Screen/world conversion and map-level (rather than layer-level) events, for
  // overlays that have to track the map as it moves - see TransitZonePage.
  project: (lngLat: LngLatLike) => { x: number; y: number };
  unproject: (point: [number, number]) => LngLat;
  onMapEvent: (
    type: 'move' | 'moveend' | 'click',
    listener: () => void,
  ) => void;
  offMapEvent: (
    type: 'move' | 'moveend' | 'click',
    listener: () => void,
  ) => void;
  // Dragging the map and dragging a box on top of it are the same gesture, so
  // a page that wants the latter has to turn the former off.
  setDragPan: (enabled: boolean) => void;
  // Holding the map, or clicking a place's label, opens that place's page. A handler shows the
  // place on the current page instead.
  setPlaceSelectionHandler: (handler?: (id: PlaceId) => void) => void;
}

let baseMapMethods: BaseMapInterface | undefined = undefined;

// There really has to be a better way to do this, but we only ever have 1 base map so I guess it works.
export function getBaseMap(): BaseMapInterface | undefined {
  return baseMapMethods;
}

let baseMapPromiseResolver: (baseMap: BaseMapInterface) => void;
export const baseMapPromise = new Promise<BaseMapInterface>((resolver) => {
  baseMapPromiseResolver = resolver;
});

// tsc was failing with:
//     TS2589: Type instantiation is excessively deep and possibly infinite
// So I added a simpler type here.
// If we need, we can expose more of the maplibre-gl.Marker methods or
// maybe a future version of TSC will be smart enough to deal with reverting
// this.
interface SimpleMarker {
  remove: () => void;
}

export default defineComponent({
  name: 'BaseMap',
  components: { MapDebugPanel },
  props: {
    /// Whether a panel lies over the map's left side, on desktop.
    hasPanel: { type: Boolean, required: true },
  },
  data: function (): {
    pendingCameraMove?: () => void;
    markers: Map<string, SimpleMarker>;
    layers: string[];
    loaded: boolean;
    mapReady: boolean;
    touchHandlers: Map<BaseMapEventType, Array<BaseMapEventHandler>>;
    touchHandlerIdx: number;
    placeSelectionHandler?: (id: PlaceId) => void;
    contextMenu: {
      x: number;
      y: number;
      osmUrl: string;
      streetViewUrl: string;
    } | null;
  } {
    return {
      pendingCameraMove: undefined,
      markers: new Map(),
      layers: [],
      loaded: false,
      mapReady: false,
      touchHandlers: new Map(),
      touchHandlerIdx: 0,
      placeSelectionHandler: undefined,
      contextMenu: null,
    };
  },
  computed: {
    debugEnabled: () => debugEnabled.value,
  },
  watch: {
    hasPanel: { handler: 'panelDidToggle', flush: 'post' },
  },
  mounted: async function () {
    const map = await loadMap();
    map.setPadding({ left: this.coveredWidth() });
    this.mapReady = true;
    // This might be the ugliest thing in this whole web app. Expose methods through an internal thing.
    baseMapMethods = {
      getCenter: () => map.getCenter(),
      getBounds: () => map.getBounds(),
      coveredWidth: this.coveredWidth,
      getZoom: () => map.getZoom(),
      setCursor: this.setCursor,
      flyToPlace: this.flyToPlace,
      flyTo: this.flyTo,
      panBy: (offset: [number, number]) => map.panBy(offset),
      slideUnder: this.slideUnder,
      fitBounds: this.fitBounds,
      pushMarker: this.pushMarker,
      hasMarker: this.hasMarker,
      removeMarker: this.removeMarker,
      removeAllMarkers: this.removeAllMarkers,
      releaseMarker: this.releaseMarker,
      removeMarkersExcept: this.removeMarkersExcept,
      pushLayer: this.pushLayer,
      pushTripLayer: this.pushTripLayer,
      pushTripStopsLayer: this.pushTripStopsLayer,
      hasLayer: this.hasLayer,
      removeLayer: this.removeLayer,
      removeLayersExcept: this.removeLayersExcept,
      removeAllLayers: this.removeAllLayers,
      on: this.on,
      project: (lngLat) => map.project(lngLat),
      unproject: (point) => map.unproject(point),
      onMapEvent: (type, listener) => map.on(type, listener),
      offMapEvent: (type, listener) => map.off(type, listener),
      setDragPan: (enabled) =>
        enabled ? map.dragPan.enable() : map.dragPan.disable(),
      setPlaceSelectionHandler: (handler) =>
        (this.placeSelectionHandler = handler),
    };

    // Ironically the "compact" representation takes up a lot more vertical space, since we have other
    // controls in the bottom right, this the compact version is taking up a more contentious resource.
    const attributionControl = new AttributionControl({ compact: false });
    const scaleControl = new ScaleControl({ maxWidth: 120 });
    const geolocate = new LocationControl({
      positionOptions: { enableHighAccuracy: true },
      showAccuracyCircle: true,
      showUserLocation: true,
      trackUserLocation: true,
    });
    env.geolocation.register(geolocate);

    const nav = new NavigationControl({
      visualizePitch: true,
      showCompass: true,
      showZoom: true,
    });
    map.addControl(nav, 'top-right');

    map.addControl(attributionControl, 'bottom-right');

    const wrapperControl = new WrapperControl();
    wrapperControl.pushChild(scaleControl);
    wrapperControl.pushChild(geolocate);
    map.addControl(wrapperControl, 'bottom-right');
    if (process.env.DEV) {
      map.addControl(new DebugControl(), 'bottom-left');
    }

    map.on('load', () => {
      this.loaded = true;
      this.pendingCameraMove?.();
      this.pendingCameraMove = undefined;
    });
    map.on('click', (event: MapMouseEvent) => {
      this.touchHandlers.get('click')?.forEach((value) => value(event));
    });
    map.on('mousedown', (event: MapMouseEvent) => {
      clearAllTimeouts();
      mapTouchTimeouts.push(
        setTimeout(() => {
          // A page that claimed the mousedown, e.g. to drag something, owns the gesture.
          if (event.defaultPrevented) return;
          this.touchHandlers.get('longpress')?.forEach((value) => value(event));
        }, 700),
      );
    });
    map.on('touchstart', (event: MapTouchEvent) => {
      clearAllTimeouts();
      mapTouchTimeouts.push(
        setTimeout(() => {
          this.touchHandlers.get('longpress')?.forEach((value) => value(event));
        }, 700),
      );
    });
    map.on('contextmenu', (event: MapMouseEvent) => {
      event.preventDefault();
      // A touchscreen sends this for a long press, which already opens the place held on.
      if (!supportsHover()) return;
      const { lat, lng } = event.lngLat;
      const zoom = Math.round(map.getZoom()) + 1;
      this.contextMenu = {
        x: event.originalEvent.clientX,
        y: event.originalEvent.clientY,
        osmUrl: `https://www.openstreetmap.org/?mlat=${lat.toFixed(6)}&mlon=${lng.toFixed(6)}#map=${zoom}/${lat.toFixed(6)}/${lng.toFixed(6)}`,
        streetViewUrl: `https://www.google.com/maps/@?api=1&map_action=pano&viewpoint=${lat.toFixed(6)},${lng.toFixed(6)}`,
      };
    });
    const closeContextMenu = () => (this.contextMenu = null);
    map.on('click', closeContextMenu);
    map.on('movestart', closeContextMenu);
    const growMedallions = () =>
      map
        .getContainer()
        .style.setProperty(
          '--medallion-growth',
          `${medallionGrowth(map.getZoom())}`,
        );
    map.on('zoom', growMedallions);
    growMedallions();
    map.on('mouseup', () => clearAllTimeouts());
    map.on('mousemove', () => clearAllTimeouts());
    map.on('touchend', () => clearAllTimeouts());
    map.on('touchcancel', () => clearAllTimeouts());
    map.on('move', () => clearAllTimeouts());
    map.on(
      'moveend',
      debounce(() => {
        Prefs.stored.setMostRecentMapCenter(map.getCenter());
        Prefs.stored.setMostRecentMapZoom(map.getZoom());
      }, 2000),
    );

    const mapElement = document.getElementById(mapContainerId);
    if (!mapElement) {
      console.error('mapElement not found');
      return;
    }
    new ResizeObserver(() => {
      // This seems more robust than using maplibre's built-in trackResize.
      // I think maybe trackResize only works when the browser resizes, but we
      // also resize our map element frequently (on mobile especially), in
      // order to fit the content before and after the map.
      // Without this resize, I was finding that "fitBounds" would provide
      // incorrect results.
      map.resize();
      // Setting it stops whatever move is under way.
      const left = this.coveredWidth();
      if (map.getPadding().left !== left) map.setPadding({ left });
    }).observe(mapElement);

    this.pushTouchHandler('longpress', (event) => {
      dropNextPin();
      navigator.vibrate?.(10);
      this.selectPlace(PlaceId.location(event.lngLat));
    });
    this.pushTouchHandler('poi_click', async (event) => {
      if (!event.features || event.features.length === 0) {
        console.warn('poi_click without features');
        return;
      }
      const feature = event.features[0]!;
      if (!this.placeSelectionHandler) {
        const { coordinates } = feature.geometry as GeoJSON.Point;
        const point = LngLat.convert(coordinates as [number, number]);
        const preview = new Place(PlaceId.location(point), point, undefined, {
          name: feature.properties?.name,
        });
        const details = mapFeatureToPlace(feature).then(
          (place) => place ?? PlaceStorage.fetchFromId(preview.id),
          () => PlaceStorage.fetchFromId(preview.id),
        );
        PlaceStorage.preview(preview, details);
        this.selectPlace(preview.id);
        return;
      }
      const place = await mapFeatureToPlace(feature);
      if (place?.id.gid) {
        this.selectPlace(PlaceId.gid(place.id.gid));
      } else {
        // There are certain OSM features that fail to reverse-geocode - maybe OSM
        // entities which aren't in pelias? In that case, we just use its lng/lat
        // so the person can still get routing directions to it.
        console.warn(
          'Could not canonicalize map feature, falling back to lon/lat',
        );
        const { coordinates } = feature.geometry as GeoJSON.Point;
        this.selectPlace(
          PlaceId.location(LngLat.convert(coordinates as [number, number])),
        );
      }
    });

    map.on('load', () => {
      const layers: LayerSpecification[] = map.getStyle().layers;
      if (!layers) {
        throw new Error('layers must not be empty');
      }

      for (const layer of layers) {
        if (layer.id.startsWith('place_') || layer.id.startsWith('poi_')) {
          this.on('mouseover', layer.id, (event) => {
            if (event.features && event.features[0]) {
              this.setCursor('pointer');
            } else {
              console.warn('hovered place without feature', layer, event);
            }
          });
          this.on('mouseout', layer.id, () => {
            this.setCursor('');
          });
          this.on('click', layer.id, (event) => {
            if (PlaceKindLayer.covers(map, event.point)) return;
            if (event.features && event.features[0]) {
              this.touchHandlers
                .get('poi_click')
                ?.forEach((value) => value(event));
            } else {
              console.warn('clicked place without feature', layer, event);
            }
          });
        }
      }

      if (!baseMapMethods) {
        throw new Error('baseMapMethods must remain set');
      }
      baseMapPromiseResolver(baseMapMethods);
    });
  },
  methods: {
    mapForDebug(): MaplibreMap {
      if (!map) {
        throw new Error('Map is not ready');
      }
      return map;
    },
    ensureMapLoaded(fn: (map: MaplibreMap) => void) {
      const mapCapture = map;
      if (mapCapture && this.loaded) {
        fn(mapCapture);
      } else if (mapCapture) {
        mapCapture.on('load', () => fn(mapCapture));
      }
    },
    pushMarker(key: string, marker: Marker) {
      const oldMarker = this.markers.get(key);
      if (oldMarker) {
        oldMarker.remove();
      }
      this.markers.set(key, marker);
      this.ensureMapLoaded((map) => marker.addTo(map));
    },
    hasMarker(key: string): boolean {
      return this.markers.has(key);
    },
    removeMarker(key: string): boolean {
      const marker = this.markers.get(key);
      if (marker) {
        this.markers.delete(key);
        marker.remove();
        return true;
      } else {
        return false;
      }
    },
    removeAllMarkers() {
      this.markers.forEach((marker) => marker.remove());
      this.markers = new Map();
    },
    releaseMarker(key: string) {
      this.markers.delete(key);
    },
    removeMarkersExcept(keys: string[]) {
      this.markers.forEach((marker, key) => {
        if (keys.indexOf(key) === -1) {
          marker.remove();
          this.markers.delete(key);
        }
      });
    },
    hasLayer(layerId: TripLayerId): boolean {
      return this.layers.includes(layerId.toString());
    },
    removeAllLayers(): void {
      this.removeLayersExcept([]);
    },
    removeLayer(layerId: TripLayerId): boolean {
      const index = this.layers.indexOf(layerId.toString());
      if (index === -1) {
        return false;
      } else {
        this.layers.splice(index, 1);
        this.ensureMapLoaded((map: MaplibreMap) => {
          map.removeLayer(layerId.toString());
          map.removeSource(layerId.toString());
        });
        return true;
      }
    },
    pushTripLayer(
      layerId: TripLayerId,
      geometry: GeoJSON.Geometry,
      paint: LineLayerSpecification['paint'],
    ): void {
      this.pushLayer(
        layerId,
        {
          type: 'geojson',
          data: {
            type: 'Feature',
            properties: {},
            geometry,
          },
        },
        {
          id: layerId.toString(),
          type: 'line',
          source: layerId.toString(),
          layout: {
            'line-join': 'round',
            'line-cap': 'round',
          },
          paint,
        },
        'symbol',
      );
    },
    pushTripStopsLayer(
      layerId: TripLayerId,
      geometry: GeoJSON.Geometry,
      paint: CircleLayerSpecification['paint'],
    ): void {
      this.pushLayer(
        layerId,
        {
          type: 'geojson',
          data: {
            type: 'Feature',
            properties: {},
            geometry,
          },
        },
        {
          id: layerId.toString(),
          type: 'circle',
          source: layerId.toString(),
          paint,
        },
        'symbol',
      );
    },
    pushLayer(
      layerId: TripLayerId,
      source: SourceSpecification,
      newLayer: LayerSpecification,
      beforeLayerType: string,
    ) {
      const sourceKey = layerId.toString();
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
      if ((newLayer as any).source) {
        // eslint-disable-next-line @typescript-eslint/no-explicit-any
        (newLayer as any).source = sourceKey;
      }
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
      if ((newLayer as any).id) {
        // eslint-disable-next-line @typescript-eslint/no-explicit-any
        (newLayer as any).id = sourceKey;
      }
      this.ensureMapLoaded((map: MaplibreMap) => {
        // Updated in place, the old drawing stays up until the new data is ready, rather than
        // the map drawing a frame with neither.
        const existing = map.getSource(sourceKey);
        if (
          existing instanceof GeoJSONSource &&
          source.type === 'geojson' &&
          map.getLayer(sourceKey)
        ) {
          existing.setData(source.data);
          type SetPaint = Parameters<MaplibreMap['setPaintProperty']>;
          const paint =
            ('paint' in newLayer ? newLayer.paint : undefined) ?? {};
          for (const [property, value] of Object.entries(paint)) {
            map.setPaintProperty(
              sourceKey,
              property as SetPaint[1],
              value as SetPaint[2],
            );
          }
          return;
        }
        if (map.getLayer(sourceKey)) {
          map.removeLayer(sourceKey);
        }
        if (map.getSource(sourceKey)) {
          map.removeSource(sourceKey);
        }
        map.addSource(sourceKey, source);
        let beforeLayerId = undefined;
        if (beforeLayerType) {
          for (const key in map.style._layers) {
            const layer = map.style._layers[key]!;
            if (layer.type === beforeLayerType) {
              beforeLayerId = layer.id;
              break;
            }
          }
        }
        map.addLayer(newLayer, beforeLayerId);
        this.layers.push(layerId.toString());
      });
    },
    removeLayersExcept(keep: TripLayerId[]) {
      const keepStrings = keep.map((layerId) => layerId.toString());
      const newLayers: string[] = [];
      this.layers.forEach((layerId: string) => {
        if (keepStrings.includes(layerId)) {
          if (!newLayers.includes(layerId)) {
            newLayers.push(layerId);
          }
        } else {
          if (map?.getLayer(layerId.toString())) {
            map.removeLayer(layerId.toString());
          }
          if (map?.getSource(layerId.toString())) {
            map.removeSource(layerId.toString());
          }
        }
      });
      this.layers = newLayers;
    },
    selectPlace(id: PlaceId) {
      if (this.placeSelectionHandler) {
        this.placeSelectionHandler(id);
      } else {
        this.$router.push({
          name: 'place',
          params: { placeId: id.serialized() },
        });
      }
    },
    setCursor(value: string): void {
      this.ensureMapLoaded((map) => {
        map.getCanvas().style.cursor = value;
      });
    },
    /// Centers on the place, zooming in if need be. Only zooms out for one that isn't in view.
    flyToPlace(place: Place, options: FlyToOptions = {}): void {
      this.moveCamera(() => {
        if (!map) return;
        const zoom = map.getZoom();
        const closeUp = { maxZoom: PLACE_ZOOM, ...options };
        // Bounds keep us from "overzooming" on a large entity like an entire city.
        const placeZoom = place.bbox
          ? map.cameraForBounds(place.bbox, {
              padding: boundsPadding(),
              ...closeUp,
            })!.zoom!
          : PLACE_ZOOM;
        if (zoom >= placeZoom && map.getBounds().contains(place.point)) {
          map.easeTo({ ...options, center: place.point });
        } else if (place.bbox) {
          this.fitBounds(place.bbox, closeUp);
        } else {
          this.flyTo(place.point, {
            zoom: Math.max(zoom, PLACE_ZOOM),
            ...options,
          });
        }
      });
    },
    /// Pans, without zooming, so that `lngLat` lands where `previous` is on screen: a point being
    /// scrubbed holds still while the map slides under it. A `previous` out of view is first
    /// brought just into it.
    slideUnder(lngLat: LngLatLike, previous?: LngLatLike): void {
      if (!map) {
        return;
      }
      const margin = 24;
      const { clientWidth: width, clientHeight: height } = map.getContainer();
      const left = this.coveredWidth() + margin;
      const dot = map.project(previous ?? lngLat);
      const anchorX = Math.min(Math.max(dot.x, left), width - margin);
      const anchorY = Math.min(Math.max(dot.y, margin), height - margin);
      const point = map.project(lngLat);
      map.panBy([point.x - anchorX, point.y - anchorY], { animate: false });
    },
    flyTo: function (location: LngLatLike, options: FlyToOptions = {}): void {
      this.moveCamera(() =>
        map?.flyTo({
          ...options,
          center: location,
          maxDuration: MAX_FLIGHT_DURATION_MS,
        }),
      );
    },
    fitBounds: function (
      bounds: LngLatBoundsLike,
      options: FitBoundsOptions = {},
    ): void {
      this.moveCamera(() =>
        map?.fitBounds(bounds, {
          padding: boundsPadding(),
          ...options,
          maxDuration: MAX_FLIGHT_DURATION_MS,
        }),
      );
    },
    /// How much of the map's left side is under the panel.
    coveredWidth(): number {
      const isDesktop = window.matchMedia('(min-width: 800px)').matches;
      if (!this.hasPanel || !isDesktop) return 0;
      return document.querySelector<HTMLElement>('.bottom-card')!.offsetWidth;
    },
    /// Centers the map on what's left uncovered, without moving the picture.
    panelDidToggle() {
      if (!map) return;
      const { clientWidth: width, clientHeight: height } = map.getContainer();
      const left = this.coveredWidth();
      map.jumpTo({
        center: map.unproject([(left + width) / 2, height / 2]),
        padding: { left },
      });
    },
    /// Moves now, or once the map has loaded; only the latest move before then is kept.
    moveCamera(move: () => void): void {
      if (this.loaded) {
        // The cards around it may have just changed size, and a move aims by the map's.
        map?.resize();
        move();
      } else {
        this.pendingCameraMove = move;
      }
    },

    //
    // Event Handling
    //

    on(
      type: keyof MapLayerEventType,
      layerId: string,
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
      listener: (ev: any) => void,
    ) {
      this.ensureMapLoaded((map: MaplibreMap) => {
        map.on(type, layerId.toString(), listener);
      });
    },
    pushTouchHandler: function (
      event: BaseMapEventType,
      handler: BaseMapEventHandler,
    ): void {
      let eventList = this.touchHandlers.get(event);
      if (!eventList) {
        eventList = [];
        this.touchHandlers.set(event, eventList);
      }
      eventList.push(handler);
    },
  },
});
</script>

<style lang="scss">
.map-context-menu {
  position: fixed;
  z-index: 3000;
  padding: 6px 12px;
  background: white;
  border-radius: 4px;
  box-shadow: 0 2px 8px rgba(0, 0, 0, 0.3);

  a {
    display: block;
    color: inherit;
    text-decoration: none;
  }

  a + a {
    margin-top: 6px;
  }
}

.headway-device-orientation-indicator svg {
  position: relative;
  top: 3px;
  transition: transform 0.2s ease;
}

.headway-ctrl-scale {
  display: flex;
  flex-direction: row;
  align-items: baseline;
  gap: 4px;
  padding-left: 4px;
  cursor: pointer;
}

.headway-ctrl-scale-text {
  color: black;
  text-shadow:
    0px 0px 2px white,
    0px 0px 2px white,
    0px 0px 2px white;
}

.headway-ctrl-scale-ruler {
  height: 4px;
  border: solid black 1.5px;
  border-top: none;
}

.headway-ctrl-debug {
  display: flex;
  align-items: center;
  gap: 4px;
  padding: 2px 6px;
  font-size: 12px;
  cursor: pointer;
}

.headway-ctrl-wrapper {
  float: right;
  gap: 16px;
  margin: 8px;
}

.headway-ctrl-wrapper {
  display: flex;
  flex-direction: row;
  align-items: center;
  clear: both;
  font-size: 80%;

  .maplibregl-ctrl {
    margin: 0;
  }
}

@keyframes hideElement {
  0% {
    visibility: visible;
  }
  100% {
    visibility: hidden;
    margin-top: -20px;
    position: relative;
    top: 20px;
  }
}

.maplibregl-ctrl-attrib {
  // The attribution becomes a click-hazard next to the geolocation button and takes up a lot of vertical space on mobile.
  // so we hide it after a delay (this is in line with OSM's attribution guidelines)
  animation: hideElement 0.2s forwards;
  animation-delay: 5s;
}

.headway-location-control-container {
  position: relative;

  .headway-location-disabled-banner {
    position: absolute;
    right: 0;
    bottom: 24px;
    width: 200px;
    padding: 8px;
    text-align: center;
    background: rgba(255, 185, 185, 0.96);
    // add shadow
    box-shadow: 0px 0px 4px rgba(0, 0, 0, 0.5);
  }

  .headway-location-control-click-interceptor {
    position: absolute;
    width: 100%;
    height: 100%;
    z-index: 1;
    pointer-events: all;
    cursor: pointer;
  }

  &:has(button[disabled]) {
    .headway-location-control-click-interceptor {
      cursor: not-allowed;
    }
  }
}
</style>
