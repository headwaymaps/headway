<template>
  <div class="top-card">
    <div
      style="display: flex; flex-direction: row; gap: 16px; align-items: center"
    >
      <q-btn round icon="arrow_back" @click="() => goToAlternates()" />
      <div v-if="shownTrip" class="steps-summary">
        <span class="hw-figure">{{ shownTrip.durationFormatted }}</span>
        <span class="hw-secondary">{{ shownTrip.summaryFormatted }}</span>
      </div>
    </div>
  </div>
  <div ref="stepsCard" class="bottom-card steps-page-bottom-card">
    <div class="steps-stops">
      <div
        v-for="(place, idx) in stopPlaces"
        :key="idx"
        class="steps-stop"
        :class="{
          'steps-stop--first': idx === 0,
          'steps-stop--last': idx === stopPlaces.length - 1,
        }"
        @click="place && clickedStop(idx, place)"
      >
        <!-- Like the trip planner's rail, but nothing to drag. -->
        <div class="steps-rail">
          <!-- eslint-disable vue/no-v-html -->
          <span
            v-if="idx === stopPlaces.length - 1"
            class="steps-rail-pin"
            v-html="pinSvg"
          />
          <!-- eslint-enable vue/no-v-html -->
          <span
            v-else
            class="steps-rail-dot"
            :class="idx === 0 ? 'steps-rail-dot--start' : 'steps-rail-dot--via'"
          />
        </div>
        <search-box
          :hint="stopHint(idx)"
          :style="{ flex: 1 }"
          :initial-place="place"
          readonly
        />
      </div>
    </div>
    <multi-modal-steps
      v-if="
        shownTrip &&
        shownTrip.mode == TravelMode.Transit &&
        fromPlace &&
        toPlace
      "
      :trip="shownTrip"
      :from="fromPlace"
      :to="toPlace"
      :vias="viaPlaces"
    />
    <single-mode-steps v-else-if="shownTrip" :trip="shownTrip" />
  </div>
</template>

<script lang="ts">
import { getBaseMap, map as rawMap } from 'src/components/BaseMap.vue';
import type { BaseMapInterface } from 'src/components/BaseMap.vue';
import { TravelMode } from 'src/utils/models';
import Prefs from 'src/utils/Prefs';
import Place, { PlaceStorage } from 'src/models/Place';
import { defineComponent, markRaw, Ref, ref } from 'vue';
import Trip, { fetchBestTrips } from 'src/models/Trip';
import SingleModeSteps from 'src/components/SingleModeSteps.vue';
import MultiModalSteps from 'src/components/MultiModalSteps.vue';
import SearchBox from 'src/components/SearchBox.vue';
import TripLayerId from 'src/models/TripLayerId';
import BikeParking from 'src/models/BikeParking';
import VehicleOverlay from 'src/models/VehicleOverlay';
import Markers, {
  focusTripStep,
  showSteepClimbBadges,
  PIN_COLOR,
} from 'src/utils/Markers';
import { placeDisplayName } from 'src/i18n/utils';
import { useRoute } from 'vue-router';
import { LngLat, Marker } from 'maplibre-gl';
import TransitQuery from 'src/models/TransitQuery';

export default defineComponent({
  name: 'StepsPage',
  components: { SearchBox, SingleModeSteps, MultiModalSteps },
  props: {
    mode: {
      type: String as () => TravelMode,
      required: true,
    },
    to: {
      type: String,
      required: true,
    },
    from: {
      type: String,
      required: true,
    },
    tripIdx: {
      type: String,
      required: true,
    },
  },
  setup: function () {
    const toPlace: Ref<Place | undefined> = ref(undefined);
    const fromPlace: Ref<Place | undefined> = ref(undefined);

    const route = useRoute();
    const transitQuery: Ref<TransitQuery> = ref(
      TransitQuery.parseFromQuery(route.query),
    );

    return {
      toPlace,
      fromPlace,
      viaPlaces: ref<Place[]>([]),
      transitQuery,
    };
  },
  data: function (): {
    trip?: Trip | undefined;
    tripMarkers: string[];
    vehicleOverlay?: VehicleOverlay;
    TravelMode: typeof TravelMode;
    focusTripStep: typeof focusTripStep;
    placeDisplayName: typeof placeDisplayName;
  } {
    return {
      TravelMode,
      focusTripStep,
      placeDisplayName,
      trip: undefined,
      tripMarkers: [],
      vehicleOverlay: undefined,
    };
  },
  computed: {
    // Reactive unwrapping loses the class's private members, so the template can't pass it as is.
    /// From start to end, through each stop on the way.
    stopPlaces(): (Place | undefined)[] {
      return [this.fromPlace, ...this.viaPlaces, this.toPlace];
    },
    /// The end's pin.
    pinSvg(): string {
      return new Marker({ color: PIN_COLOR }).getElement().innerHTML;
    },
    shownTrip(): Trip | undefined {
      return this.trip as Trip | undefined;
    },
  },
  mounted: async function () {
    [this.fromPlace, this.toPlace, this.viaPlaces] = await Promise.all([
      PlaceStorage.fetchFromSerializedId(this.$props.from),
      PlaceStorage.fetchFromSerializedId(this.$props.to),
      this.transitQuery.viaPlaces(),
    ]);
    await this.rewriteUrl();

    const map = getBaseMap();
    if (!map) {
      console.error('map was not set');
      return;
    }

    setTimeout(() => {
      const map = getBaseMap();
      if (!map) {
        console.error('map was not set');
        return;
      }
      if (!this.trip) {
        console.error('trip was not set');
        return;
      }
      map.fitBounds(this.trip.bounds);
    });

    map.removeMarkersExcept(this.tripMarkers);
    if (this.fromPlace) {
      map.pushMarker(
        'source_marker',
        Markers.tripStart().setLngLat(this.fromPlace.point),
      );
    }

    if (this.toPlace) {
      map.pushMarker(
        'destination_marker',
        Markers.tripEnd(this.toPlace.id.kind).setLngLat(this.toPlace.point),
      );
      if (this.mode === TravelMode.Bike && rawMap) {
        const stops = [...this.viaPlaces, this.toPlace].map(
          (place) => place.point,
        );
        new BikeParking(stops).show(rawMap);
      }
    }
    this.viaPlaces.forEach((place, idx) => {
      map.pushMarker(
        `via_marker_${idx}`,
        Markers.via(false).setLngLat(place.point),
      );
    });
  },
  unmounted: function () {
    if (rawMap) BikeParking.hide(rawMap);
    this.stopVehicleOverlay();
    showSteepClimbBadges([]);
  },
  methods: {
    stopHint(idx: number): string {
      if (idx === 0) return this.$t('search.from');
      if (idx === this.stopPlaces.length - 1) return this.$t('search.to');
      return '';
    },
    /// Shows a stop on the map, and its step in the timeline.
    clickedStop(idx: number, place: Place) {
      focusTripStep(place.point, [placeDisplayName(place)]);
      const card = this.$refs.stepsCard as HTMLElement;
      const step =
        card.querySelector(`[data-stop-idx="${idx}"]`) ??
        this.nearestManeuver(card, place);
      step?.scrollIntoView({ block: 'center', behavior: 'smooth' });
    },
    /// A walk, ride, or drive lists no stops, so the turn nearest one stands in for it.
    nearestManeuver(card: HTMLElement, place: Place): Element | undefined {
      const maneuvers =
        this.shownTrip?.legs[0]?.raw.nonTransitLeg?.maneuvers ?? [];
      const distances = maneuvers.map((maneuver) =>
        place.point.distanceTo(new LngLat(...maneuver.startPoint)),
      );
      const nearest = distances.indexOf(Math.min(...distances));
      return card.querySelectorAll('.maneuver')[nearest];
    },
    goToAlternates() {
      const fromEncoded = this.fromPlace?.urlEncodedId() ?? '_';
      const toEncoded = this.toPlace?.urlEncodedId() ?? '_';
      const path = `/directions/${this.mode}/${toEncoded}/${fromEncoded}`;
      const query = this.transitQuery.searchQuery();
      this.$router.push({ path, query });
    },

    rewriteUrl: async function () {
      const map = getBaseMap();
      if (!map) {
        console.error('map was not set');
        return;
      }

      const fromEncoded = this.fromPlace?.urlEncodedId() ?? '_';
      const toEncoded = this.toPlace?.urlEncodedId() ?? '_';
      this.$router.push({
        path: `/directions/${this.mode}/${toEncoded}/${fromEncoded}/${this.tripIdx}`,
        query: this.transitQuery.searchQuery(),
      });

      if (this.fromPlace && this.toPlace) {
        const result = await fetchBestTrips(
          this.fromPlace.point,
          this.viaPlaces.map((via) => via.point),
          this.toPlace.point,
          this.mode,
          Prefs.stored.distanceUnits(this.fromPlace, this.toPlace),
          this.transitQuery.params,
        );
        if (!result.ok) {
          console.error('fetchBestTrips.error', result.error);
          this.goToAlternates();
          return;
        }

        const trips = result.value;
        const idx = parseInt(this.tripIdx);
        const trip = trips[idx];
        console.assert(trip);
        this.$data.trip = trip;
        this.renderTripLayer();
        if (trip) {
          this.startVehicleOverlay(map, trip);
        }
      }
    },
    stopVehicleOverlay() {
      this.vehicleOverlay?.stop();
      this.vehicleOverlay = undefined;
    },
    /// Draw the vehicles serving this trip, and only this one - the alternates the traveler
    /// passed over have no bearing on the route they're now reading the steps for.
    startVehicleOverlay(map: BaseMapInterface, trip: Trip) {
      this.stopVehicleOverlay();
      const overlay = new VehicleOverlay(
        map,
        trip.legs[0]!.sourceLngLat,
        trip.legs[trip.legs.length - 1]!.destinationLngLat,
        [trip],
      );
      this.vehicleOverlay = markRaw(overlay);
      overlay.start();
      overlay.selectTrip(trip);
    },
    renderTripLayer() {
      const map = getBaseMap();
      if (!map) {
        console.error('map was not set');
        return;
      }
      const trip = this.trip;
      if (!trip) {
        console.error('trip was not set');
        return;
      }
      const tripIdx = parseInt(this.tripIdx);

      // TODO: add a map.filterLayers((layerName: string) => boolean) method so
      // we can keep the layer we need and remove the others based on a prefix/regex/w.e.
      const layerIds = [];
      // Under all of the trip's legs, so one leg's casing never cuts across the next leg's line.
      for (const [legIdx, leg] of trip.legs.entries()) {
        const casing = leg.casingPaintStyle(true);
        if (!casing) continue;
        const casingLayerId = TripLayerId.legCasing(tripIdx, legIdx, true);
        layerIds.push(casingLayerId);
        if (!map.hasLayer(casingLayerId)) {
          map.pushTripLayer(casingLayerId, leg.selectedGeometry(), casing);
        }
      }
      for (let legIdx = 0; legIdx < trip.legs.length; legIdx++) {
        const leg = trip.legs[legIdx]!;

        // Pushed before the leg's own layer so the ridden portion draws over it.
        const context = leg.contextLayer();
        if (context) {
          const contextLayerId = TripLayerId.legContext(tripIdx, legIdx);
          layerIds.push(contextLayerId);
          if (!map.hasLayer(contextLayerId)) {
            map.pushTripLayer(contextLayerId, context.geometry, context.paint);
          }
        }

        const layerId = TripLayerId.selectedLeg(tripIdx, legIdx);
        layerIds.push(layerId);

        if (!map.hasLayer(layerId)) {
          map.pushTripLayer(
            layerId,
            leg.selectedGeometry(),
            leg.paintStyle(true),
          );
        }

        for (const steep of leg.steepSectionLayers()) {
          const steepLayerId = TripLayerId.legSteep(
            tripIdx,
            legIdx,
            steep.shade,
          );
          layerIds.push(steepLayerId);
          if (!map.hasLayer(steepLayerId)) {
            map.pushTripLayer(steepLayerId, steep.geometry, steep.paint);
          }
        }

        // Pushed after both lines, so the dots sit on top of them.
        const contextStops = leg.contextStopsLayer();
        if (contextStops) {
          const contextStopsLayerId = TripLayerId.legContextStops(
            tripIdx,
            legIdx,
          );
          layerIds.push(contextStopsLayerId);
          if (!map.hasLayer(contextStopsLayerId)) {
            map.pushTripStopsLayer(
              contextStopsLayerId,
              contextStops.geometry,
              contextStops.paint,
            );
          }
        }

        const riddenStops = leg.riddenStopsLayer();
        if (riddenStops) {
          const riddenStopsLayerId = TripLayerId.legRiddenStops(
            tripIdx,
            legIdx,
          );
          layerIds.push(riddenStopsLayerId);
          if (!map.hasLayer(riddenStopsLayerId)) {
            map.pushTripStopsLayer(
              riddenStopsLayerId,
              riddenStops.geometry,
              riddenStops.paint,
            );
          }
        }

        const onOffStops = leg.onOffStopsLayer();
        if (onOffStops) {
          const onOffStopsLayerId = TripLayerId.legOnOffStops(tripIdx, legIdx);
          layerIds.push(onOffStopsLayerId);
          if (!map.hasLayer(onOffStopsLayerId)) {
            map.pushTripStopsLayer(
              onOffStopsLayerId,
              onOffStops.geometry,
              onOffStops.paint,
            );
          }
        }

        const transferLayerId = TripLayerId.legStart(tripIdx, legIdx);
        if (
          legIdx > 0 &&
          !trip.transfersAtStop(legIdx) &&
          !this.tripMarkers.includes(transferLayerId.toString())
        ) {
          this.tripMarkers.push(transferLayerId.toString());
          if (!map.hasMarker(transferLayerId.toString())) {
            map.pushMarker(
              transferLayerId.toString(),
              Markers.transfer().setLngLat(leg.start),
            );
          }
        }
      }
      map.removeLayersExcept(layerIds);

      for (const key of showSteepClimbBadges(trip.legs)) {
        if (!this.tripMarkers.includes(key)) {
          this.tripMarkers.push(key);
        }
      }
    },
  },
});
</script>

<style lang="scss">
.steps-page-bottom-card {
  @media screen and (max-width: 799px) {
    max-height: 60%;
  }
}

.steps-stops {
  display: flex;
  flex-direction: column;
  gap: 8px;
  padding: 16px 16px 0;
}

.steps-stop {
  display: flex;
  align-items: center;
  cursor: pointer;
}

$steps-rail-width: 28px;

// A line like the route's on the map, through each stop's marker.
.steps-rail {
  flex-shrink: 0;
  align-self: stretch;
  position: relative;
  display: flex;
  align-items: center;
  justify-content: center;
  width: $steps-rail-width;

  // Reaching into the gap between rows, so each row's piece meets the next's.
  &::before,
  &::after {
    content: '';
    position: absolute;
    left: calc(50% - 2px);
    width: 4px;
    background: $hw-active-route;
  }
  &::before {
    top: -8px;
    bottom: 50%;
  }
  &::after {
    top: 50%;
    bottom: -8px;
  }
  .steps-stop--first &::before,
  .steps-stop--last &::after {
    display: none;
  }

  > * {
    position: relative;
    z-index: 1;
  }
}

.steps-rail-dot {
  width: 16px;
  height: 16px;
  border-radius: 50%;
  background: white;

  &--start {
    border: solid 2px #111;
  }
  &--via {
    border: solid 3px $hw-active-route;
  }
}

.steps-rail-pin {
  display: flex;

  svg {
    width: auto;
    height: 30px;
  }
}

.steps-summary {
  display: flex;
  align-items: baseline;
  gap: 8px;
}
</style>
