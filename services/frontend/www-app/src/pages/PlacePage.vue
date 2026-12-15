<template>
  <div class="top-card">
    <search-box
      :initial-place="place"
      offers-kinds
      @did-select-place="searchBoxDidSelectPlace"
      @did-submit-search="
        (searchText) =>
          $router.push(`/search/${encodeURIComponent(searchText)}`)
      "
    />
  </div>

  <div class="bottom-card">
    <place-card v-if="place" :place="place" />
  </div>
</template>

<script lang="ts">
import {
  baseMapPromise,
  getBaseMap,
  map as maplibreMap,
} from 'src/components/BaseMap.vue';
import { placeDisplayName } from 'src/i18n/utils';
import PlaceCard from 'src/components/PlaceCard.vue';
import { defineComponent, markRaw } from 'vue';
import { RouteLocation } from 'vue-router';
import SearchBox from 'src/components/SearchBox.vue';
import Place, { PlaceStorage } from 'src/models/Place';
import SelectedBadge from 'src/models/SelectedBadge';

const MARKER_KEY = 'active_marker';

function renderOnMap(place: Place) {
  const map = getBaseMap();
  if (!map) {
    console.error('map was unexpectedly unset');
    return;
  }

  map.flyToPlace(place);

  map.removeAllLayers();
  map.removeAllMarkers();
}

export default defineComponent({
  name: 'PlacePage',
  components: { PlaceCard, SearchBox },
  beforeRouteUpdate: async function (
    to: RouteLocation,
    from: RouteLocation,
    next: () => void,
  ) {
    const placeId = to.params.placeId as string;
    const place = await PlaceStorage.fetchFromSerializedId(placeId);
    if (place) {
      this.place = place;
    } else {
      console.warn(`unable to find Place with id: ${placeId}`);
    }

    next();
  },
  props: {
    placeId: {
      type: String,
      required: true,
    },
  },
  data: function (): {
    place?: Place;
    badge?: SelectedBadge;
    hasLeft: boolean;
  } {
    return {
      place: undefined,
      badge: undefined,
      hasLeft: false,
    };
  },
  watch: {
    place: {
      // Once its card has taken its space from the map.
      flush: 'post',
      async handler(newValue): Promise<void> {
        this.badge?.hide();
        this.badge = undefined;
        renderOnMap(newValue);
        const baseMap = await baseMapPromise;
        if (!maplibreMap || this.hasLeft || this.place !== newValue) return;
        this.badge = markRaw(
          new SelectedBadge(maplibreMap, baseMap, newValue, MARKER_KEY),
        );
        this.badge.show();
      },
    },
  },
  unmounted() {
    this.hasLeft = true;
    this.badge?.hide();
  },
  mounted: async function () {
    const placeId = this.$props.placeId as string;
    const place = await PlaceStorage.fetchFromSerializedId(placeId);
    if (place) {
      this.place = place;
    } else {
      console.warn(`unable to find Place with id: ${placeId}`);
    }
  },
  methods: {
    placeDisplayName,
    searchBoxDidSelectPlace(place?: Place) {
      if (place) {
        this.place = place;
      } else {
        this.$router.push('/');
      }
    },
  },
});
</script>
