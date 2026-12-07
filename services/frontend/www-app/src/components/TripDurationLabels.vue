<script lang="ts">
import along from '@turf/along';
import { feature } from '@turf/helpers';
import length from '@turf/length';
import nearestPointOnLine from '@turf/nearest-point-on-line';
import { minBy } from 'lodash';
import { LngLat } from 'maplibre-gl';
import { defineComponent, markRaw, PropType } from 'vue';
import { getBaseMap, map as rawMap } from 'src/components/BaseMap.vue';
import Trip from 'src/models/Trip';
import type TripGroup from 'src/models/TripGroup';
import Markers from 'src/utils/Markers';

/// Where a trip's label goes on the map.
interface Placement {
  point: LngLat;
  /// Which way the label sits from its point, clockwise from north.
  bearing: number;
}

/// Each group's line labeled on the map with how long it takes. Placed once per set of trips, so
/// picking another trip doesn't move them.
export default defineComponent({
  name: 'TripDurationLabels',
  props: {
    groups: { type: Array as PropType<TripGroup[]>, required: true },
    selectedTrip: { type: Object as PropType<Trip>, default: undefined },
  },
  emits: {
    select: (trip: Trip) => trip instanceof Trip,
  },
  data() {
    return {
      placed: undefined as
        { groups: TripGroup[]; placements: Placement[] } | undefined,
    };
  },
  watch: {
    groups: 'show',
    selectedTrip: 'show',
  },
  methods: {
    show() {
      const selectedIdx = this.groups.findIndex(
        (group) => this.selectedTrip && group.includes(this.selectedTrip),
      );
      if (selectedIdx === -1) return;
      const map = getBaseMap()!;
      const placements = this.placements();
      const mapBearing = rawMap?.getBearing() ?? 0;
      for (const [groupIdx, group] of this.groups.entries()) {
        const selected = groupIdx == selectedIdx;
        const trip = selected ? this.selectedTrip! : group.first;
        const { point, bearing } = placements[groupIdx]!;
        const marker = Markers.tripDuration(
          trip.durationFormatted,
          selected,
          bearing - mapBearing,
        ).setLngLat(point);
        if (!selected) {
          marker.getElement().addEventListener('click', (e) => {
            e.stopPropagation();
            this.$emit('select', group.nextDeparture(new Date()));
          });
        }
        map.pushMarker(`trip-duration-${groupIdx}`, marker);
      }
    },
    placements(): Placement[] {
      if (this.placed?.groups !== this.groups) {
        const lines = this.groups.map((group) => this.tripLine(group.first));
        const points: LngLat[] = [];
        const placements = lines.map((line, idx) => {
          const others = lines.filter((_, otherIdx) => otherIdx != idx);
          const placement = this.placement(line, others, points);
          points.push(placement.point);
          return placement;
        });
        this.placed = markRaw({ groups: this.groups, placements });
      }
      return this.placed.placements;
    },
    tripLine(trip: Trip): GeoJSON.LineString {
      return {
        type: 'LineString',
        coordinates: trip.legs.flatMap((leg) => leg.geometry.coordinates),
      };
    },
    /// Where to label `line` among `others`: towards its middle, clear of their lines and of the
    /// labels already `placed`, leaning off the line to whichever side is emptiest.
    placement(
      line: GeoJSON.LineString,
      others: GeoJSON.LineString[],
      placed: LngLat[],
    ): Placement {
      const meters = length(feature(line), { units: 'meters' });
      const othersLine: GeoJSON.MultiLineString = {
        type: 'MultiLineString',
        coordinates: others.map((other) => other.coordinates),
      };
      const lineClearance = Math.max(25, meters * 0.02);
      const labelClearance = meters * 0.1;
      const sampleCount = 40;
      const samples = Array.from({ length: sampleCount }, (_, i) => {
        // Off the ends, where the trips meet and the pins stand.
        const fraction = 0.1 + (0.8 * (i + 0.5)) / sampleCount;
        const [lng, lat] = along(line, fraction * meters, {
          units: 'meters',
        }).geometry.coordinates;
        const point = new LngLat(lng!, lat!);
        const separation =
          others.length == 0
            ? Infinity
            : nearestPointOnLine(othersLine, point.toArray(), {
                units: 'meters',
              }).properties.dist;
        const clearOfLabels = placed.every(
          (label) => label.distanceTo(point) > labelClearance,
        );
        return { point, fraction, separation, clearOfLabels };
      });
      const unlabeled = samples.filter((sample) => sample.clearOfLabels);
      const candidates = unlabeled.length > 0 ? unlabeled : samples;
      const clear = candidates.filter(
        (sample) => sample.separation > lineClearance,
      );
      const best =
        clear.length > 0
          ? minBy(clear, (sample) => Math.abs(sample.fraction - 0.5))!
          : minBy(candidates, (sample) => -sample.separation)!;
      return {
        point: best.point,
        bearing: this.clearestDiagonal(
          best.point,
          [line, ...others],
          placed,
          labelClearance,
        ),
      };
    },
    /// Of the four diagonals from `point`, the one least crowded by lines and labels nearby,
    /// preferring above the line to below it.
    clearestDiagonal(
      point: LngLat,
      lines: GeoJSON.LineString[],
      labels: LngLat[],
      radius: number,
    ): number {
      const linePoints = lines.flatMap((line) => {
        const meters = length(feature(line), { units: 'meters' });
        return Array.from(
          { length: Math.floor(meters / (radius / 8)) + 1 },
          (_, i) => {
            const [lng, lat] = along(line, (i * radius) / 8, {
              units: 'meters',
            }).geometry.coordinates;
            return new LngLat(lng!, lat!);
          },
        );
      });
      const crowding = (bearing: number): number => {
        const weighed = (obstacle: LngLat, weight: number): number => {
          const distance = point.distanceTo(obstacle);
          if (distance <= radius * 0.05 || distance >= radius) return 0;
          const off = this.angleBetween(
            this.bearingTo(point, obstacle),
            bearing,
          );
          if (Math.abs(off) >= 45) return 0;
          return weight * (1 - distance / radius);
        };
        return (
          linePoints.reduce((sum, p) => sum + weighed(p, 1), 0) +
          labels.reduce((sum, p) => sum + weighed(p, 4), 0)
        );
      };
      const northEast = 45;
      return minBy([northEast, 315, 135, 225], crowding)!;
    },
    /// Degrees clockwise from north, close enough over a label's reach.
    bearingTo(from: LngLat, to: LngLat): number {
      const east = (to.lng - from.lng) * Math.cos((from.lat * Math.PI) / 180);
      const north = to.lat - from.lat;
      return (Math.atan2(east, north) * 180) / Math.PI;
    },
    /// The signed difference between two bearings, from -180 to 180.
    angleBetween(a: number, b: number): number {
      return ((((b - a + 540) % 360) + 360) % 360) - 180;
    },
  },
  render: () => null,
});
</script>
