import polyline from '@mapbox/polyline';
import bbox from '@turf/bbox';
import { LngLat, Marker, Popup } from 'maplibre-gl';
import { getBaseMap } from 'src/components/BaseMap.vue';
import type { StepCallout, TripLeg } from 'src/models/Trip';
import type PlaceKind from 'src/models/PlaceKind';
import RoutePill from 'src/components/RoutePill.vue';
import { h, render } from 'vue';
import type { SteepSection } from 'src/services/TravelmuxClient';
import { describeGrade, gradeColor } from 'src/utils/grade';
import { Palette } from 'src/utils/palette';
import './SteepClimbBadge.scss';
import './LegCallout.scss';
import './PinDrop.scss';
import './PinMedallion.scss';
import './SelectedBadge.scss';
import TripDurationLabel, {
  type LabelTail,
} from 'src/components/TripDurationLabel.vue';

/// Every place pin's color, on the map and off it.
export const PIN_COLOR = '#e0352b';

/// When the map was last held to drop a pin, so the pin shown for it drops in.
let pinDropRequestedAt = 0;

export function dropNextPin() {
  pinDropRequestedAt = Date.now();
}

/// How far up a medallion a pin stands, leaving its picture in view. PinMedallion.scss matches it.
const MEDALLION_RISE = 12.5;

/// How much bigger medallions are than usual, as the map style draws them.
export function medallionGrowth(zoom: number): number {
  return 1 + 0.25 * Math.min(Math.max((zoom - 16.5) / 0.5, 0), 1);
}

/// A pin, standing on the medallion of the kind of place it marks when that's known.
function pinOn(kind?: PlaceKind): Marker {
  const marker = new Marker({ color: PIN_COLOR });
  if (kind) {
    const { x, y } = marker.getOffset();
    marker.setOffset([x, y - MEDALLION_RISE]);
    const medallion = document.createElement('img');
    medallion.src = kind.iconUrl;
    medallion.alt = '';
    medallion.className = 'pin-medallion';
    marker.getElement().prepend(medallion);
  }
  return marker;
}

const Markers = {
  active: (kind?: PlaceKind): Marker => {
    const marker = pinOn(kind);
    marker.getElement().classList.add('cursor-pointer');
    // Long enough to look up the place held on, not so long a later pin drops instead.
    if (Date.now() - pinDropRequestedAt < 5000) {
      marker.getElement().classList.add('pin-drop');
      pinDropRequestedAt = 0;
    }
    return marker;
  },
  /// A medallion rising off the map to point at its place.
  selectedBadge: (medallion: HTMLImageElement): Marker => {
    const element = document.createElement('div');
    element.className = 'selected-badge';
    element.append(medallion);
    return new Marker({ element });
  },
  inactive: (): Marker => {
    const marker = new Marker({ color: `${PIN_COLOR}55` });
    marker.getElement().classList.add('cursor-pointer');
    return marker;
  },
  transfer: (): Marker => {
    const element = document.createElement('div');
    element.innerHTML =
      '<svg display="block" height="15" width="15"><circle cx="8" cy="8" r="5" stroke="#888" stroke-width="2" fill="white" /></svg>';
    return new Marker({ element });
  },
  tripStart: (): Marker => {
    const element = document.createElement('div');
    element.innerHTML =
      '<svg display="block" height="20" width="20"><circle cx="10" cy="10" r="7" stroke="#111" stroke-width="2" fill="white" /></svg>';
    return new Marker({ element });
  },
  /// A stop on the way, which the traveler can drag if `draggable`.
  via: (draggable: boolean): Marker => {
    const element = document.createElement('div');
    element.innerHTML = `<svg display="block" height="18" width="18"><circle cx="9" cy="9" r="6" stroke="${Palette.activeRoute}" stroke-width="3" fill="white" /></svg>`;
    element.className = 'route-stop-marker';
    if (draggable) element.style.cursor = 'grab';
    return new Marker({ element, draggable });
  },
  elevationScrubber: (): Marker => {
    const element = document.createElement('div');
    element.innerHTML =
      '<svg display="block" height="16" width="16"><circle cx="8" cy="8" r="5" stroke="#111" stroke-width="2" fill="white" /></svg>';
    element.style.cursor = 'grab';
    return new Marker({ element, draggable: true });
  },
  /// A pill showing the grade, like "9% ↗", standing where a steep climb begins. Clicking it says
  /// how steep the climb is.
  steepClimb: (grade: number): Marker => {
    const element = document.createElement('div');
    element.className = 'steep-climb-badge';
    element.style.borderColor = gradeColor(grade);
    element.innerHTML = `${Math.round(grade * 100)}<span class="steep-climb-badge-percent">%</span><span class="steep-climb-badge-arrow">↗</span>`;
    const popup = new Popup({
      anchor: 'bottom',
      offset: [0, -22],
      closeButton: false,
    }).setText(describeGrade(grade));
    return new Marker({ element, anchor: 'bottom', offset: [0, -2] }).setPopup(
      popup,
    );
  },
  /// A label pointing at where a step of the trip begins.
  legCallout: (callout: StepCallout): Marker => {
    const element = document.createElement('div');
    element.className = 'leg-callout';
    for (const part of callout) {
      if (typeof part == 'string') {
        element.append(part);
      } else {
        const pill = document.createElement('span');
        render(h(RoutePill, { badge: part }), pill);
        element.append(pill);
      }
    }
    return new Marker({ element, anchor: 'bottom', offset: [0, -10] });
  },
  /// How long a route takes, beside its line among the alternatives, sitting `labelAngle`
  /// degrees clockwise from straight up on screen.
  tripDuration: (
    duration: string,
    selected: boolean,
    labelAngle: number,
  ): Marker => {
    const angle = ((labelAngle % 360) + 360) % 360;
    // The corner the tail comes out of, which is also where the marker is pinned.
    const tail: LabelTail =
      angle < 90
        ? 'bottom-left'
        : angle < 180
          ? 'top-left'
          : angle < 270
            ? 'top-right'
            : 'bottom-right';
    const element = document.createElement('div');
    render(h(TripDurationLabel, { duration, selected, tail }), element);
    // Over the other routes' labels, which would otherwise stack in the order they were added.
    element.style.zIndex = selected ? '1' : '0';
    return new Marker({ element, anchor: tail });
  },
  tripEnd: pinOn,
  maneuver: (icon: string, rotation: number = 0): Marker => {
    const element = document.createElement('div');
    element.innerHTML = `
      <div style="
        background: #2196f3;
        border: 2px solid #1976d2;
        border-radius: 50%;
        width: 24px;
        height: 24px;
        display: flex;
        align-items: center;
        justify-content: center;
        transform: rotate(${rotation}deg);
      ">
        <i class="material-icons" style="font-size: 14px; color: white;">${icon}</i>
      </div>
    `;
    return new Marker({ element });
  },
};

const ELEVATION_SCRUBBER_KEY = 'elevation-scrubber';

/// The scrubber on the map, kept across updates so it can be dragged.
let elevationScrubber:
  | { marker: Marker; leg: TripLeg; onDrag: (fraction: number) => void }
  | undefined;

/// Marks the point `fraction` of the way along `leg`, sliding the map to keep it in view when
/// `keepInView`. Dragging the mark slides it along `leg`, reporting where it is to `onDrag`.
export function showElevationScrubber(
  leg: TripLeg,
  fraction: number,
  onDrag: (fraction: number) => void,
  keepInView: boolean,
) {
  const map = getBaseMap();
  if (!map) {
    return;
  }
  if (!elevationScrubber || !map.hasMarker(ELEVATION_SCRUBBER_KEY)) {
    const marker = Markers.elevationScrubber();
    marker.on('drag', () => {
      if (!elevationScrubber) {
        return;
      }
      const { leg, onDrag } = elevationScrubber;
      const dragged = leg.fractionNearest(marker.getLngLat());
      marker.setLngLat(leg.pointAlong(dragged));
      onDrag(dragged);
    });
    elevationScrubber = { marker, leg, onDrag };
    const lngLat = leg.pointAlong(fraction);
    marker.setLngLat(lngLat);
    map.pushMarker(ELEVATION_SCRUBBER_KEY, marker);
    if (keepInView) {
      map.slideUnder(lngLat);
    }
    return;
  }
  elevationScrubber.leg = leg;
  elevationScrubber.onDrag = onDrag;
  const previous = elevationScrubber.marker.getLngLat();
  const lngLat = leg.pointAlong(fraction);
  elevationScrubber.marker.setLngLat(lngLat);
  if (keepInView) {
    map.slideUnder(lngLat, previous);
  }
}

const TRIP_STEP_CALLOUT_KEY = 'trip-step-callout';

/// Zooms to where a step of the trip happens, and labels it with what the rider does there.
export function focusTripStep(position: LngLat, callout: StepCallout) {
  const map = getBaseMap();
  map?.pushMarker(
    TRIP_STEP_CALLOUT_KEY,
    Markers.legCallout(callout).setLngLat(position),
  );
  map?.flyTo(position, { zoom: 16 });
  // Clicking elsewhere on the map dismisses it.
  map?.offMapEvent('click', hideTripStepCallout);
  map?.onMapEvent('click', hideTripStepCallout);
}

export function hideTripStepCallout() {
  const map = getBaseMap();
  map?.removeMarker(TRIP_STEP_CALLOUT_KEY);
  map?.offMapEvent('click', hideTripStepCallout);
}

export function hideElevationScrubber() {
  getBaseMap()?.removeMarker(ELEVATION_SCRUBBER_KEY);
  elevationScrubber = undefined;
}

const steepClimbBadges = new Map<string, Marker>();

function steepClimbBadgeKey(section: SteepSection): string {
  return `steep-climb-${section.geometry}`;
}

/// Marks where each steep climb on `legs` begins, replacing any previous badges. Returns the
/// marker keys, for pages that prune markers they don't own.
export function showSteepClimbBadges(legs: Pick<TripLeg, 'raw'>[]): string[] {
  const map = getBaseMap();
  if (!map) {
    return [];
  }
  steepClimbBadges.forEach((_, key) => map.removeMarker(key));
  steepClimbBadges.clear();
  for (const leg of legs) {
    const sections = leg.raw.nonTransitLeg?.elevation?.steepSections ?? [];
    for (const section of sections.filter((section) => section.annotated)) {
      const [lng, lat] = polyline.toGeoJSON(section.geometry, 6)
        .coordinates[0]!;
      const key = steepClimbBadgeKey(section);
      const marker = Markers.steepClimb(section.averageGrade).setLngLat([
        lng!,
        lat!,
      ]);
      map.pushMarker(key, marker);
      steepClimbBadges.set(key, marker);
    }
  }
  return [...steepClimbBadges.keys()];
}

/// Zooms the map to `section`, highlighting its badge over the others.
export function focusSteepClimb(section: SteepSection) {
  const map = getBaseMap();
  if (!map) {
    return;
  }
  const focusedKey = steepClimbBadgeKey(section);
  steepClimbBadges.forEach((marker, key) => {
    const isFocused = key === focusedKey;
    const element = marker.getElement();
    element.classList.toggle('steep-climb-badge--focused', isFocused);
  });
  const [west, south, east, north] = bbox(
    polyline.toGeoJSON(section.geometry, 6),
  );
  map.fitBounds([west, south, east, north], { padding: 80, maxZoom: 17 });
}

export default Markers;
