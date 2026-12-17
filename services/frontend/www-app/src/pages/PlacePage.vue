<template>
  <div class="top-card">
    <search-box
      :initial-place="
        isLoadingPlace && !place?.name && !place?.address ? undefined : place
      "
      offers-kinds
      @did-select-place="searchBoxDidSelectPlace"
      @did-submit-search="
        (searchText) =>
          $router.push(`/search/${encodeURIComponent(searchText)}`)
      "
    />
  </div>

  <div class="bottom-card">
    <place-card v-if="place" :place="place" :loading="isLoadingPlace" />
    <q-card-section v-else-if="isLoadingPlace"
      ><q-skeleton type="text" width="60%"
    /></q-card-section>
    <q-card-section v-else>{{ $t('place_load_error') }}</q-card-section>
  </div>
</template>

<script lang="ts">
import { baseMapPromise, map as maplibreMap } from 'src/components/BaseMap.vue';
import { placeDisplayName } from 'src/i18n/utils';
import PlaceCard from 'src/components/PlaceCard.vue';
import { defineComponent, markRaw } from 'vue';
import SearchBox from 'src/components/SearchBox.vue';
import Place, { PlaceId, PlaceStorage } from 'src/models/Place';
import SelectedBadge from 'src/models/SelectedBadge';

const MARKER_KEY = 'active_marker';

export default defineComponent({
  name: 'PlacePage',
  components: { PlaceCard, SearchBox },
  props: {
    placeId: {
      type: String,
      required: true,
    },
  },
  data: function (): {
    place?: Place;
    mapPlace?: Place;
    badge?: SelectedBadge;
    hasLeft: boolean;
    request: number;
    isLoadingPlace: boolean;
  } {
    return {
      place: undefined,
      mapPlace: undefined,
      badge: undefined,
      hasLeft: false,
      request: 0,
      isLoadingPlace: false,
    };
  },
  watch: {
    placeId: 'loadPlace',
    mapPlace: {
      // Once its card has taken its space from the map.
      flush: 'post',
      async handler(newValue): Promise<void> {
        this.badge?.hide();
        this.badge = undefined;
        if (!newValue) return;
        const baseMap = await baseMapPromise;
        if (!maplibreMap || this.hasLeft || this.mapPlace !== newValue) return;
        baseMap.flyToPlace(newValue);
        baseMap.removeAllLayers();
        baseMap.removeAllMarkers();
        this.badge = markRaw(
          new SelectedBadge(maplibreMap, baseMap, newValue, MARKER_KEY),
        );
        this.badge.show();
      },
    },
  },
  created() {
    void this.loadPlace(this.placeId);
  },
  unmounted() {
    this.hasLeft = true;
    this.badge?.hide();
  },
  methods: {
    placeDisplayName,
    async loadPlace(id: string) {
      // `adoptId` changed the URL of the place already shown.
      if (this.place?.serializedId() === id) return;
      const request = ++this.request;
      this.isLoadingPlace = true;
      const placeId = PlaceId.deserialize(id);
      const preview =
        PlaceStorage.takePreview(id) ??
        (placeId.location
          ? new Place(placeId, placeId.location, undefined, {
              name: placeId.kind?.name,
            })
          : undefined);
      this.place = preview;
      this.mapPlace = preview;
      try {
        const place = await PlaceStorage.fetchFromSerializedId(id);
        if (this.hasLeft || request !== this.request) return;
        this.place = place;
        if (!preview) this.mapPlace = place;
        if (place.serializedId() !== id) await this.adoptId(place);
      } catch (error) {
        console.warn(`unable to find Place with id: ${id}`, error);
      } finally {
        if (request === this.request) this.isLoadingPlace = false;
      }
    },
    /// Puts the place's own id in the URL, so that a reload or a shared link finds it again.
    async adoptId(place: Place) {
      await this.$router.replace({
        name: 'place',
        params: { placeId: place.serializedId() },
        // Keeps the map's view, which MapLibre puts there.
        hash: window.location.hash,
      });
    },
    searchBoxDidSelectPlace(place?: Place) {
      if (place) {
        PlaceStorage.preview(place);
        this.$router.push(`/place/${place.urlEncodedId()}`);
      } else {
        this.$router.push('/');
      }
    },
  },
});
</script>
