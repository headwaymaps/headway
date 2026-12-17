<template>
  <div class="top-card">
    <trip-search
      ref="tripSearch"
      :stops="stops"
      :loading="isLoadingStops"
      :collapses-stops="collapsesStops"
      :current-mode="mode"
      :initial-search="transitQuery.params"
      :mode-query="modeQuery"
      :did-change-stops="didChangeStops"
      :search-did-change="searchDidChange"
      @expand-stops="collapsesStops = false"
    />
  </div>
  <div v-if="shownPlace" class="bottom-card">
    <place-card :place="shownPlace" :did-press-close="closePlace">
      <template #actions>
        <button
          class="stop-action-button add-stop-button"
          @click="addStop(shownPlace)"
        >
          <svg
            viewBox="0 0 24 24"
            width="18"
            height="18"
            fill="none"
            stroke="currentColor"
            stroke-width="1.5"
            stroke-linecap="round"
          >
            <circle cx="12" cy="12" r="9" />
            <path d="M12 8v8M8 12h8" />
          </svg>
          {{ $t('add_place_as_stop') }}
        </button>
      </template>
    </place-card>
  </div>
  <div v-else class="bottom-card" @scroll="scrolledTrips">
    <trip-corpus
      v-if="debugEnabled"
      url="/compare-routes/corpus.json"
      :from="fromPlace?.point"
      :to="toPlace?.point"
      @select="selectCorpusTrip"
    />
    <transit-unsupported-notice
      v-if="error?.errorCode == TripFetchErrorCode.UnsupportedTransitArea"
      :to-place="toPlace"
      :from-place="fromPlace"
      :transit-area-names="error.transitAreaNames"
      :uncovered-places="error.uncoveredPlaces"
    />
    <div v-else-if="error" class="search-error">
      <p>
        {{ errorText(error) }}
      </p>
      <div v-if="error && mode == TravelMode.Transit">
        <router-link
          :to="{
            name: 'alternates',
            params: { mode: 'car', to, from },
            query: modeQuery,
          }"
          >{{ $t('try_driving_directions') }}</router-link
        >
      </div>
    </div>
    <q-linear-progress v-if="isLoading" indeterminate />
    <q-list v-if="trips.length > 0" class="trip-list">
      <trip-group-list-item
        v-for="(group, idx) in tripGroups"
        :key="group.first.raw.startTime + (group.first.raw.tripKey ?? idx)"
        :group="group"
        :active="selectedTrip"
        @select="clickTrip"
        @steps="showTripSteps"
        @focus-leg="focusLeg"
        @focus-stop="focusStop"
      />
    </q-list>
    <trip-duration-labels
      :groups="tripGroups"
      :selected-trip="selectedTrip"
      @select="clickTrip"
    />
  </div>
</template>
<script lang="ts">
import {
  baseMapPromise,
  getBaseMap,
  map as rawMap,
  type BaseMapInterface,
} from 'src/components/BaseMap.vue';
import { defineComponent, markRaw, Ref, ref } from 'vue';
import Place, { PlaceId, PlaceStorage } from 'src/models/Place';
import { TravelMode } from 'src/utils/models';
import TripGroupListItem from 'src/components/TripGroupListItem.vue';
import TripSearch from 'src/components/TripSearch.vue';
import PlaceCard from 'src/components/PlaceCard.vue';
import TripStop from 'src/models/TripStop';
import TripCorpus from 'src/components/TripCorpus.vue';
import { debugEnabled } from 'src/utils/debug';
import TransitUnsupportedNotice from 'src/components/TransitUnsupportedNotice.vue';
import Trip, {
  fetchBestTrips,
  TripFetchError,
  TripFetchErrorCode,
} from 'src/models/Trip';
import TripDurationLabels from 'src/components/TripDurationLabels.vue';
import TripGroup from 'src/models/TripGroup';
import TripLayerId from 'src/models/TripLayerId';
import BikeParking from 'src/models/BikeParking';
import VehicleOverlay from 'src/models/VehicleOverlay';
import env from 'src/utils/env';
import Prefs from 'src/utils/Prefs';
import { GradeShades } from 'src/utils/grade';
import Markers, {
  focusTripStep,
  hideTripStepCallout,
  showSteepClimbBadges,
} from 'src/utils/Markers';
import { useRoute, type LocationQueryRaw } from 'vue-router';
import TransitQuery, { TransitQueryParams } from 'src/models/TransitQuery';
import { LngLat, Marker, Popup } from 'maplibre-gl';
import type { MapMouseEvent, Point } from 'maplibre-gl';
import { throttle } from 'lodash';
import { supportsHover } from 'src/utils/misc';
import { placeDisplayName } from 'src/i18n/utils';

/// An X in a circle, like the stop fields' clear buttons.
const REMOVE_ICON =
  '<svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" ' +
  'stroke-width="1.5" stroke-linecap="round">' +
  '<circle cx="12" cy="12" r="9"/><path d="M9 9l6 6M15 9l-6 6"/></svg>';

/// How near, in pixels, a press has to land to a route to drag it.
const ROUTE_GRAB_PIXELS = 5;

export default defineComponent({
  name: 'AlternatesPage',
  components: {
    TripGroupListItem,
    TripSearch,
    TripCorpus,
    PlaceCard,
    TransitUnsupportedNotice,
    TripDurationLabels,
  },
  props: {
    mode: {
      type: String as () => TravelMode,
      required: true,
    },
    to: {
      type: String,
      default: '_',
    },
    from: {
      type: String,
      default: '_',
    },
  },
  setup: function () {
    const route = useRoute();
    const transitQuery: Ref<TransitQuery> = ref(
      TransitQuery.parseFromQuery(route.query),
    );
    // A row for each stop in the URL from the start, so the list keeps its shape as their
    // places load.
    const stopCount = 2 + transitQuery.value.vias.length;
    const stops = ref(Array.from({ length: stopCount }, () => new TripStop()));

    return {
      stops,
      /// A place picked on the map, which can be added as a stop.
      placeDetails: ref<Place | undefined>(undefined),
      transitQuery,
      viaMarkers: [] as Marker[],
      editSeq: 0,
      /// Dragging the route and its stops is only for a mouse. On a touchscreen a drag is the
      /// map's pan, so stops are added from a place's details and reordered in the list.
      editsByMouse: supportsHover(),
      /// Says what dragging or clicking what's under the mouse will do.
      editTooltip: new Popup({
        closeButton: false,
        closeOnClick: false,
        className: 'route-edit-tooltip',
        offset: 14,
      }),
      /// A stop's name and a button to remove it, shown while the stop or the popup is hovered.
      stopPopup: new Popup({
        closeButton: false,
        focusAfterOpen: false,
        className: 'route-stop-popup',
        offset: 14,
      }),
      /// Clicking a stop keeps its popup open until the map is clicked or Esc pressed.
      stopPopupPinned: false,
      stopPopupCloseTimer: undefined as
        ReturnType<typeof setTimeout> | undefined,
      /// Whether a route or via is being dragged, which the tooltip would only get in the way of.
      dragging: false,
      /// Replans as a via is dragged, at most every so often.
      replanWhileDragging: throttle((replan: () => void) => replan(), 500),
    };
  },
  data(): {
    trips: Trip[];
    tripMarkers: string[];
    error?: TripFetchError;
    activeTrip?: Trip;
    isLoading: boolean;
    isLoadingStops: boolean;
    vehicleOverlay?: VehicleOverlay;
    TravelMode: typeof TravelMode;
    TripFetchErrorCode: typeof TripFetchErrorCode;
    /// Whether the stops between the ends are folded away, to make room for the trips.
    collapsesStops: boolean;
  } {
    return {
      trips: [],
      tripMarkers: [],
      error: undefined,
      activeTrip: undefined,
      isLoading: false,
      isLoadingStops: false,
      vehicleOverlay: undefined,
      TravelMode: TravelMode,
      TripFetchErrorCode: TripFetchErrorCode,
      collapsesStops: false,
    };
  },
  computed: {
    fromPlace(): Place | undefined {
      return this.stops[0]!.place;
    },
    toPlace(): Place | undefined {
      return this.stops[this.stops.length - 1]!.place;
    },
    /// The stops between the ends, which always have a place.
    viaStops(): TripStop[] {
      return this.stops.slice(1, -1);
    },
    vias(): LngLat[] {
      return this.viaStops.map((via) => via.place!.point);
    },
    modeQuery(): LocationQueryRaw {
      const { via } = this.transitQuery.searchQuery();
      return via ? { via } : {};
    },
    // Reactive unwrapping loses the class's private members, so the template can't pass it as is.
    shownPlace(): Place | undefined {
      return this.placeDetails as Place | undefined;
    },
    debugEnabled: () => debugEnabled.value,
    // Reactive unwrapping loses the class's private members, so the template can't pass it as is.
    selectedTrip(): Trip | undefined {
      return this.activeTrip as Trip | undefined;
    },
    tripGroups(): TripGroup[] {
      return TripGroup.group(this.trips as Trip[]);
    },
    /// Where a bike trip stops on the way, then ends: the places to leave the bike.
    bikeStops(): LngLat[] {
      if (this.mode !== TravelMode.Bike || !this.toPlace) return [];
      return [...this.vias, this.toPlace.point];
    },
  },
  watch: {
    bikeStops(stops: LngLat[]) {
      if (rawMap) BikeParking.showNear(rawMap, stops);
    },
    mode: async function (): Promise<void> {
      // A new mode starts over from the trip's stops, leaving behind a place picked on the map.
      this.closePlace();
      await this.updateTrips();
    },
  },
  unmounted: function () {
    if (rawMap) BikeParking.hide(rawMap);
    this.stopVehicleOverlay();
    showSteepClimbBadges([]);
    hideTripStepCallout();
    this.replanWhileDragging.cancel();
    rawMap?.off('mousedown', this.startViaDrag);
    rawMap?.off('mousemove', this.hoverRoute);
    rawMap?.getCanvas().removeEventListener('mouseleave', this.hideTooltip);
    getBaseMap()?.setPlaceSelectionHandler(undefined);
    getBaseMap()?.removeMarker('active_marker');
    this.hideTooltip();
    this.stopPopup.remove();
    for (const marker of this.viaMarkers) marker.remove();
  },
  mounted: async function () {
    // The stops first, so one picked right away isn't planned without the others.
    await Promise.all([this.loadStops(), this.listenToMap()]);
  },
  methods: {
    async loadStops() {
      this.isLoadingStops = true;
      const fetchPlace = async (id: string) =>
        id == '_' ? undefined : PlaceStorage.fetchFromSerializedId(id);
      const [from, to, vias] = await Promise.all([
        fetchPlace(this.from),
        fetchPlace(this.to),
        this.transitQuery.viaPlaces(),
      ]).finally(() => (this.isLoadingStops = false));
      const places = [from, ...vias, to];
      this.stops = this.stops.map((stop, i) => stop.withPlace(places[i]));
      void this.fillStart();
      await this.rewriteUrl();
    },
    async listenToMap() {
      // A place picked on the map is shown alongside the trip, to add as a stop.
      (await baseMapPromise).setPlaceSelectionHandler(this.showPlace);
      const map = rawMap!;
      this.stopPopup.on('open', () =>
        document.addEventListener('keydown', this.closeStopPopupOnEscape),
      );
      this.stopPopup.on('close', () => {
        this.stopPopupPinned = false;
        document.removeEventListener('keydown', this.closeStopPopupOnEscape);
      });
      if (this.editsByMouse) {
        map.on('mousedown', this.startViaDrag);
        map.on('mousemove', this.hoverRoute);
        map.getCanvas().addEventListener('mouseleave', this.hideTooltip);
      }
    },
    /// On a narrow screen, scrolling the trips says there isn't room to see them.
    scrolledTrips(event: Event) {
      const narrow = window.matchMedia('(max-width: 799px)').matches;
      if (narrow && (event.target as HTMLElement).scrollTop > 8) {
        this.collapsesStops = true;
      }
    },
    errorText(error: TripFetchError): string {
      if (error.errorCode == TripFetchErrorCode.UnsupportedNonTransitArea) {
        return this.$t('routing_area_not_supported');
      } else if (error.message) {
        return this.$t('other_routing_error_with_$message', {
          message: error.message,
        });
      } else {
        return this.$t('routing_error_unknown');
      }
    },
    stopVehicleOverlay() {
      this.vehicleOverlay?.stop();
      this.vehicleOverlay = undefined;
    },
    /// Draw the vehicles serving the trips on screen, for the feeds that report where they are.
    startVehicleOverlay(
      map: BaseMapInterface,
      from: LngLat,
      to: LngLat,
      trips: Trip[],
      selected: Trip,
    ) {
      this.stopVehicleOverlay();
      const overlay = new VehicleOverlay(map, from, to, trips, (trip) =>
        this.clickTrip(trip),
      );
      this.vehicleOverlay = markRaw(overlay);
      overlay.start();
      overlay.selectTrip(selected);
    },
    /// Zooms to where a step of `trip` begins, and says what the step is - once the trip is
    /// selected. Until then, picking a step just picks its trip, like the rest of the row.
    focusLeg(trip: Trip, legIdx: number) {
      if (this.activeTrip !== trip) {
        this.clickTrip(trip);
        return;
      }
      const leg = trip.legs[legIdx]!;
      focusTripStep(leg.sourceLngLat, leg.stepCallout);
    },
    /// Zooms to the stop leg `legIdx` sets off from.
    focusStop(trip: Trip, legIdx: number) {
      if (this.activeTrip !== trip) {
        this.clickTrip(trip);
        return;
      }
      const leg = trip.legs[legIdx]!;
      const vias = this.viaStops.map((stop) => stop.place!);
      focusTripStep(leg.sourceLngLat, [leg.stopName(vias)]);
    },
    clickTrip(trip: Trip) {
      hideTripStepCallout();
      this.$data.activeTrip = trip;
      this.renderTrips(trip);
    },
    didChangeStops(stops: TripStop[]) {
      const clearedStart = this.fromPlace && !stops[0]!.place;
      this.setStops(stops);
      if (!clearedStart) void this.fillStart();
      this.rewriteUrl();
    },
    async selectCorpusTrip(from: LngLat, to: LngLat) {
      const [fromPlace, toPlace] = await Promise.all(
        [from, to].map((p) => PlaceStorage.fetchFromId(PlaceId.location(p))),
      );
      this.setStops([
        this.stops[0]!.withPlace(fromPlace),
        this.stops[this.stops.length - 1]!.withPlace(toPlace),
      ]);
      await this.rewriteUrl();
    },
    /// Starts a trip that only has a destination from the user's location, or if we can't tell
    /// where that is, readies the start's field for them to pick one.
    async fillStart() {
      if (this.fromPlace || !this.toPlace) return;
      const blankStart = this.stops[0];
      const position = await env.geolocation.positionIfPermitted();
      const search = this.$refs.tripSearch as
        InstanceType<typeof TripSearch> | undefined;
      const hasMovedOn = !search || this.stops[0] !== blankStart;
      if (hasMovedOn || search.isTypingStart()) return;
      if (!position) {
        search.focusStart();
        return;
      }
      const start = Place.atPosition(position, this.$t('my_location'));
      this.setStops([this.stops[0]!.withPlace(start), ...this.stops.slice(1)]);
      await this.rewriteUrl({ replace: true });
    },
    /// Only the ends can be blank; a blank stop between them is dropped.
    setStops(stops: TripStop[]) {
      this.stops = stops.filter(
        (stop, i) => i === 0 || i === stops.length - 1 || stop.place,
      );
      this.transitQuery = this.transitQuery.withVias(
        this.viaStops.map((via) => via.place!.id),
      );
    },
    async showPlace(id: PlaceId) {
      const place = await PlaceStorage.fetchFromId(id);
      this.placeDetails = place;
      getBaseMap()?.pushMarker(
        'active_marker',
        Markers.active(place.id.kind).setLngLat(place.point),
      );
    },
    closePlace() {
      this.placeDetails = undefined;
      getBaseMap()?.removeMarker('active_marker');
    },
    /// Fills a blank end with `place`, or else adds it between the stops it detours least from.
    addStop(place: Place) {
      this.closePlace();
      const first = this.stops[0]!;
      const last = this.stops[this.stops.length - 1]!;
      if (!first.place || !last.place) {
        this.didChangeStops([
          first.place ? first : first.withPlace(place),
          ...this.viaStops,
          first.place ? last.withPlace(place) : last,
        ]);
        return;
      }
      const index = this.viaIndex(
        first.place.point,
        last.place.point,
        place.point,
        this.vias,
      );
      this.setVias(inserted(this.viaStops, index, new TripStop(place)));
    },
    isOnMarker(e: MapMouseEvent): boolean {
      return !!(e.originalEvent.target as Element).closest(
        '.maplibregl-marker',
      );
    },
    /// Where among `vias` adding `via` lengthens the straight path through them least.
    viaIndex(from: LngLat, to: LngLat, via: LngLat, vias: LngLat[]): number {
      const stops = [from, ...vias, to];
      const detours = stops
        .slice(1)
        .map(
          (next, i) =>
            stops[i]!.distanceTo(via) +
            via.distanceTo(next) -
            stops[i]!.distanceTo(next),
        );
      return detours.indexOf(Math.min(...detours));
    },
    /// The route lines on the map, which can be dragged to add a via.
    routeLayerIds(): string[] {
      return (this.tripGroups as TripGroup[]).flatMap((group, groupIdx) =>
        group.first.legs.flatMap((_, legIdx) =>
          [
            TripLayerId.selectedLeg(groupIdx, legIdx),
            TripLayerId.unselectedLeg(groupIdx, legIdx),
          ]
            .map((id) => id.toString())
            .filter((id) => rawMap?.getLayer(id)),
        ),
      );
    },
    /// Whether a route is within `r` pixels of `point`.
    isNearRoute({ x, y }: Point, r = ROUTE_GRAB_PIXELS): boolean {
      return (
        rawMap!.queryRenderedFeatures(
          [
            [x - r, y - r],
            [x + r, y + r],
          ],
          { layers: this.routeLayerIds() },
        ).length > 0
      );
    },
    showTooltip(at: LngLat, text: string) {
      this.editTooltip.setLngLat(at).setText(text).addTo(rawMap!);
    },
    hideTooltip() {
      this.editTooltip.remove();
    },
    hoverRoute(e: MapMouseEvent) {
      if (this.dragging) return;
      // A stop's marker has its own popup, which this would show under as it closes.
      if (this.isOnMarker(e) || this.stopPopup.isOpen()) {
        this.hideTooltip();
        return;
      }
      if (this.isNearRoute(e.point)) {
        this.showTooltip(e.lngLat, this.$t('route_edit_drag_route'));
      } else {
        this.hideTooltip();
      }
    },
    /// Dragging any route adds a via where it's let go, between the stops it detours least from.
    startViaDrag(e: MapMouseEvent) {
      const map = rawMap!;
      const from = this.fromPlace?.point;
      const to = this.toPlace?.point;
      if (!from || !to) return;
      // The right button opens the map's menu.
      if (e.originalEvent.button !== 0) return;
      // A via's own marker drags that via.
      if (this.isOnMarker(e)) return;
      if (!this.isNearRoute(e.point)) return;
      e.preventDefault();
      this.dragging = true;
      this.hideTooltip();
      this.stopPopup.remove();
      const r = ROUTE_GRAB_PIXELS;

      const marker = Markers.via(false).setLngLat(e.lngLat).addTo(map);
      marker.getElement().style.pointerEvents = 'none';
      const before = this.vias;
      const follow = (move: MapMouseEvent) => {
        marker.setLngLat(move.lngLat);
        const index = this.viaIndex(from, to, move.lngLat, before);
        this.previewVias(inserted(before, index, move.lngLat));
      };
      map.on('mousemove', follow);
      map.once('mouseup', async (up: MapMouseEvent) => {
        this.dragging = false;
        map.off('mousemove', follow);
        if (up.point.dist(e.point) < r) {
          marker.remove();
          this.replanWhileDragging.cancel();
          return;
        }
        const index = this.viaIndex(from, to, up.lngLat, before);
        const place = await PlaceStorage.fetchFromId(
          PlaceId.location(up.lngLat),
        );
        marker.remove();
        this.setVias(inserted(this.viaStops, index, new TripStop(place)));
      });
    },
    removeVia(index: number) {
      this.setVias(this.viaStops.filter((_, i) => i !== index));
    },
    previewVias(vias: LngLat[]) {
      this.replanWhileDragging(() => this.replan(vias));
    },
    /// Replans through `vias`, keeping the map where the stops are being edited.
    setVias(vias: TripStop[]) {
      this.replanWhileDragging.cancel();
      this.setStops([
        this.stops[0]!,
        ...vias,
        this.stops[this.stops.length - 1]!,
      ]);
      this.$router.replace({ query: this.urlQuery() });
      this.drawViaMarkers();
      void this.replan(this.vias);
    },
    /// Names the stop at `marker`, with a button to remove it.
    showStopPopup(index: number, marker: Marker, pinned: boolean) {
      this.keepStopPopup();
      if (this.stopPopupPinned && !pinned) return;
      const name = document.createElement('div');
      name.className = 'route-stop-popup-name';
      name.textContent = placeDisplayName(this.viaStops[index]!.place!);
      const remove = document.createElement('button');
      remove.className = 'stop-action-button route-stop-popup-remove';
      remove.innerHTML = REMOVE_ICON;
      remove.append(this.$t('route_edit_remove_via'));
      remove.addEventListener('click', () => this.removeVia(index));
      const content = document.createElement('div');
      content.append(name, remove);
      // Crossing from the stop to the popup leaves one before entering the other.
      content.addEventListener('mouseenter', this.keepStopPopup);
      content.addEventListener('mouseleave', this.hideStopPopupSoon);
      this.hideTooltip();
      this.stopPopup
        .setLngLat(marker.getLngLat())
        .setDOMContent(content)
        .addTo(rawMap!);
      this.stopPopupPinned = pinned;
    },
    keepStopPopup() {
      clearTimeout(this.stopPopupCloseTimer);
    },
    hideStopPopupSoon() {
      if (this.stopPopupPinned) return;
      this.stopPopupCloseTimer = setTimeout(() => this.stopPopup.remove(), 300);
    },
    closeStopPopupOnEscape(e: KeyboardEvent) {
      if (e.key === 'Escape') this.stopPopup.remove();
    },
    drawViaMarkers() {
      this.stopPopup.remove();
      for (const marker of this.viaMarkers) marker.remove();
      this.viaMarkers = this.vias.map((via, i) => {
        const marker = Markers.via(this.editsByMouse)
          .setLngLat(via)
          .addTo(rawMap!);
        const element = marker.getElement();
        // A drag ends in a click too, which shouldn't also open the popup.
        let dragged = false;
        element.addEventListener('click', (e) => {
          e.stopPropagation();
          if (dragged) {
            dragged = false;
            return;
          }
          this.showStopPopup(i, marker, true);
        });
        if (!this.editsByMouse) return marker;
        const moved = () =>
          this.vias.map((v, j) => (j === i ? marker.getLngLat() : v));
        marker.on('dragstart', () => {
          dragged = true;
          this.dragging = true;
          this.hideTooltip();
          this.stopPopup.remove();
        });
        marker.on('drag', () => this.previewVias(moved()));
        marker.on('dragend', async () => {
          this.dragging = false;
          const place = await PlaceStorage.fetchFromId(
            PlaceId.location(marker.getLngLat()),
          );
          this.setVias(
            this.viaStops.map((via, j) =>
              j === i ? via.withPlace(place) : via,
            ),
          );
        });
        element.addEventListener('mousedown', () => (dragged = false));
        element.addEventListener('mouseenter', () => {
          if (!this.dragging) this.showStopPopup(i, marker, false);
        });
        element.addEventListener('mouseleave', this.hideStopPopupSoon);
        return marker;
      });
    },
    /// Replaces the trips with ones through `vias`, keeping the map's view as it is.
    async replan(vias: LngLat[]) {
      const map = getBaseMap();
      if (!map || !this.fromPlace || !this.toPlace) return;
      const from = this.fromPlace.point;
      const to = this.toPlace.point;
      const seq = ++this.editSeq;
      const result = await fetchBestTrips(
        from,
        vias,
        to,
        this.mode,
        Prefs.stored.distanceUnits(this.fromPlace, this.toPlace),
        this.transitQuery.params,
      );
      if (seq !== this.editSeq) return;
      if (!result.ok) {
        this.error = result.error;
        return;
      }
      this.error = undefined;
      const trips = result.value;
      if (trips.length === 0) return;
      map.removeAllLayers();
      map.removeMarkersExcept(['source_marker', 'destination_marker']);
      this.trips = trips;
      this.renderTrips(this.trips[0] as Trip, false);
      this.startVehicleOverlay(map, from, to, trips, trips[0]!);
    },
    showTripSteps(trip: Trip) {
      const index = this.$data.trips.indexOf(trip);
      if (index !== -1 && this.to && this.from) {
        const path = `/directions/${this.mode}/${encodeURIComponent(
          this.to,
        )}/${encodeURIComponent(this.from)}/${index}`;
        const query = this.transitQuery.searchQuery();
        this.$router.push({ path, query });
      }
    },
    searchDidChange(newValue: TransitQueryParams) {
      this.transitQuery = this.transitQuery.withParams(newValue);
      this.rewriteUrl();
    },

    rewriteUrl: async function ({ replace = false } = {}) {
      if (!this.fromPlace && !this.toPlace) {
        this.$router.push('/');
        return;
      }

      const fromEncoded = this.fromPlace?.urlEncodedId() ?? '_';
      const toEncoded = this.toPlace?.urlEncodedId() ?? '_';

      const path = `/directions/${this.mode}/${toEncoded}/${fromEncoded}`;

      this.$router.push({ path, query: this.urlQuery(), replace });
      await this.updateTrips();
    },
    urlQuery(): LocationQueryRaw {
      const query: LocationQueryRaw = this.transitQuery.searchQuery();
      // Keeps a debugging session's links shareable with the tools still on.
      if (debugEnabled.value) query.debug = null;
      return query;
    },
    async updateTrips(): Promise<void> {
      const map = getBaseMap();
      if (!map) {
        console.error('map was not set');
        return;
      }

      map.removeAllLayers();
      map.removeAllMarkers();
      this.stopVehicleOverlay();
      this.drawViaMarkers();
      // Supersedes any replan still in flight.
      const seq = ++this.editSeq;

      if (this.fromPlace && this.toPlace) {
        this.isLoading = true;
        this.trips = [];
        this.error = undefined;
        this.activeTrip = undefined;

        const result = await fetchBestTrips(
          this.fromPlace.point,
          this.vias,
          this.toPlace.point,
          this.mode,
          Prefs.stored.distanceUnits(this.fromPlace, this.toPlace),
          this.transitQuery.params,
        ).finally(() => {
          this.isLoading = false;
        });
        if (seq !== this.editSeq) return;

        if (result.ok) {
          const trips = result.value;
          this.trips = trips;
          // The reactive copy, which is what the rows and their groups hold.
          this.renderTrips(this.trips[0] as Trip);
          this.startVehicleOverlay(
            map,
            this.fromPlace.point,
            this.toPlace.point,
            trips,
            trips[0]!,
          );
          this.error = undefined;
        } else {
          this.trips = [];
          this.error = result.error;
        }
      } else {
        this.trips = [];
        this.error = undefined;
        this.isLoading = false;
      }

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
      }
    },
    /// Under all of the trip's legs, so one leg's casing never cuts across the next leg's line.
    pushCasings(trip: Trip, groupIdx: number, selected: boolean) {
      const map = getBaseMap()!;
      trip.legs.forEach((leg, legIdx) => {
        const paint = leg.casingPaintStyle(selected);
        if (!paint) return;
        map.pushTripLayer(
          TripLayerId.legCasing(groupIdx, legIdx, selected),
          selected ? leg.selectedGeometry() : leg.geometry,
          paint,
        );
      });
    },
    /// Draws one line per group of departures, the selected trip's on top. Layers are keyed by
    /// group, so picking another departure of the same group redraws its line in place.
    renderTrips(selectedTrip: Trip, refit = true) {
      const map = getBaseMap();
      if (!map) {
        console.error('basemap was unexpectedly empty');
        return;
      }
      const groups = this.tripGroups as TripGroup[];
      const selectedIdx = groups.findIndex((group) =>
        group.includes(selectedTrip),
      );
      if (selectedIdx === -1) {
        console.error('selected trip is not among the trips');
        return;
      }
      this.activeTrip = selectedTrip;
      showSteepClimbBadges(selectedTrip.legs);

      for (let groupIdx = 0; groupIdx < groups.length; groupIdx++) {
        const trip = groups[groupIdx]!.first;
        if (
          groupIdx != selectedIdx &&
          !map.hasLayer(TripLayerId.unselectedLeg(groupIdx, 0))
        ) {
          this.pushCasings(trip, groupIdx, false);
        }
        for (let legIdx = 0; legIdx < trip.legs.length; legIdx++) {
          const leg = trip.legs[legIdx]!;
          if (groupIdx == selectedIdx) {
            for (const layerId of [
              TripLayerId.unselectedLeg(groupIdx, legIdx),
              TripLayerId.legCasing(groupIdx, legIdx, false),
            ]) {
              if (map.hasLayer(layerId)) {
                map.removeLayer(layerId);
              }
            }
            continue;
          }

          for (const layerId of [
            TripLayerId.legCasing(groupIdx, legIdx, true),
            TripLayerId.selectedLeg(groupIdx, legIdx),
            TripLayerId.legContext(groupIdx, legIdx),
            ...GradeShades.map((shade) =>
              TripLayerId.legSteep(groupIdx, legIdx, shade),
            ),
            TripLayerId.legRiddenStops(groupIdx, legIdx),
            TripLayerId.legContextStops(groupIdx, legIdx),
            TripLayerId.legOnOffStops(groupIdx, legIdx),
          ]) {
            if (map.hasLayer(layerId)) {
              map.removeLayer(layerId);
            }
          }

          if (map.hasLayer(TripLayerId.unselectedLeg(groupIdx, legIdx))) {
            continue;
          }

          const layerId = TripLayerId.unselectedLeg(groupIdx, legIdx);
          map.pushTripLayer(layerId, leg.geometry, leg.paintStyle(false));
          if (legIdx > 0 && !trip.transfersAtStop(legIdx)) {
            const transferLayerId = TripLayerId.legStart(groupIdx, legIdx);
            map.pushMarker(
              transferLayerId.toString(),
              Markers.transfer().setLngLat(leg.start),
            );
          }
          map.on('mouseover', layerId.toString(), () => {
            map.setCursor('pointer');
          });
          map.on('mouseout', layerId.toString(), () => {
            map.setCursor('');
          });
          // Resolved when the line is clicked rather than when it was drawn: a later search
          // replaces the trips, and selecting one looks them up by identity.
          map.on('click', layerId.toString(), () => {
            // Cast since reactive unwrapping loses the class's private members.
            const clicked = (this.tripGroups as TripGroup[])[groupIdx];
            if (clicked) {
              this.clickTrip(clicked.nextDeparture(new Date()));
            }
          });
        }
      }

      // Added last to be sure it's on top of the unselected trips. A layer already drawn for
      // another departure of the group is updated rather than replaced.
      this.pushCasings(selectedTrip, selectedIdx, true);
      for (let legIdx = 0; legIdx < selectedTrip.legs.length; legIdx++) {
        const leg = selectedTrip.legs[legIdx]!;
        const pushOrRemove = (
          layerId: TripLayerId,
          layer: { geometry: GeoJSON.Geometry } | undefined,
          push: (layerId: TripLayerId) => void,
        ) => {
          if (layer) {
            push(layerId);
          } else if (map.hasLayer(layerId)) {
            map.removeLayer(layerId);
          }
        };
        // Pushed before the leg's own layer so the ridden portion draws over it.
        const context = leg.contextLayer();
        pushOrRemove(
          TripLayerId.legContext(selectedIdx, legIdx),
          context,
          (layerId) =>
            map.pushTripLayer(layerId, context!.geometry, context!.paint),
        );
        map.pushTripLayer(
          TripLayerId.selectedLeg(selectedIdx, legIdx),
          leg.selectedGeometry(),
          leg.paintStyle(true),
        );
        const steepSections = leg.steepSectionLayers();
        for (const shade of GradeShades) {
          const steep = steepSections.find((steep) => steep.shade === shade);
          pushOrRemove(
            TripLayerId.legSteep(selectedIdx, legIdx, shade),
            steep,
            (layerId) =>
              map.pushTripLayer(layerId, steep!.geometry, steep!.paint),
          );
        }
        // Pushed after both lines, so the dots sit on top of them.
        for (const [layerId, stops] of [
          [
            TripLayerId.legContextStops(selectedIdx, legIdx),
            leg.contextStopsLayer(),
          ],
          [
            TripLayerId.legRiddenStops(selectedIdx, legIdx),
            leg.riddenStopsLayer(),
          ],
          [
            TripLayerId.legOnOffStops(selectedIdx, legIdx),
            leg.onOffStopsLayer(),
          ],
        ] as const) {
          pushOrRemove(layerId, stops, (layerId) =>
            map.pushTripStopsLayer(layerId, stops!.geometry, stops!.paint),
          );
        }
      }
      if (refit) getBaseMap()?.fitBounds(selectedTrip.bounds);

      this.vehicleOverlay?.selectTrip(selectedTrip);
    },
  },
});

function inserted<T>(list: T[], index: number, item: T): T[] {
  return [...list.slice(0, index), item, ...list.slice(index)];
}
</script>

<style lang="scss">
.search-error {
  padding: 16px;
}

// Room for the last row's glow inside the scroll container.
.trip-list {
  margin-bottom: 5px;
}

.route-stop-popup {
  .maplibregl-popup-content {
    padding: 8px 10px;
  }
}

.route-stop-popup-name {
  font-weight: 500;
}

// Adding a place as a stop, or removing one.
.stop-action-button {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  padding: 8px 14px 8px 10px;
  border: none;
  border-radius: 7px;
  background: $dark;
  color: white;
  font: inherit;
  font-size: 14px;
  font-weight: 500;
  cursor: pointer;

  &:hover {
    background: lighten($dark, 12%);
  }
}

// Sized for the popup's small type.
.stop-action-button.route-stop-popup-remove {
  margin-top: 6px;
  padding: 4px 10px 4px 6px;
  gap: 4px;
  border-radius: 5px;
  font-size: 12px;

  svg {
    width: 15px;
    height: 15px;
  }
}

// A fingertip needs more to aim at than a mouse does.
@media (pointer: coarse) {
  .route-stop-marker::before {
    content: '';
    position: absolute;
    inset: -13px;
  }

  .stop-action-button {
    padding: 12px 18px 12px 14px;
  }

  .stop-action-button.route-stop-popup-remove {
    padding: 8px 12px 8px 8px;
  }
}

.route-edit-tooltip {
  pointer-events: none;

  .maplibregl-popup-content {
    padding: 4px 8px;
    font-size: 12px;
  }
}
</style>
