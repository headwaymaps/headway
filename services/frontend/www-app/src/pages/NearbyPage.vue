<template>
  <div class="top-card">
    <search-box
      :key="kind.id"
      :initial-input-text="kind.pluralName"
      offers-kinds
      @did-select-place="searchBoxDidSelectPlace"
      @did-submit-search="
        (searchText) =>
          $router.push(`/search/${encodeURIComponent(searchText)}`)
      "
    />
  </div>
</template>

<script lang="ts">
import { defineComponent, markRaw } from 'vue';
import type { MapGeoJSONFeature } from 'maplibre-gl';
import { baseMapPromise, map } from 'src/components/BaseMap.vue';
import SearchBox from 'src/components/SearchBox.vue';
import Place, { PlaceStorage } from 'src/models/Place';
import PlaceKind from 'src/models/PlaceKind';
import PlaceKindLayer from 'src/models/PlaceKindLayer';

/// The tiles carry no places when zoomed out further than this.
const MIN_ZOOM = 14;
const ARRIVAL_ZOOM = 15;

export default defineComponent({
  name: 'NearbyPage',
  components: { SearchBox },
  props: {
    kind: {
      type: PlaceKind,
      required: true,
    },
  },
  data(): { layer?: PlaceKindLayer; hasLeft: boolean } {
    return { layer: undefined, hasLeft: false };
  },
  watch: {
    kind() {
      this.showKind();
    },
  },
  mounted() {
    this.showKind();
  },
  unmounted() {
    this.hasLeft = true;
    this.layer?.hide();
  },
  methods: {
    async showKind() {
      const baseMap = await baseMapPromise;
      if (this.hasLeft || !map) return;
      baseMap.removeAllMarkers();
      this.layer ??= markRaw(new PlaceKindLayer(map, this.didClickPlace));
      this.layer.show(this.kind);
      if (baseMap.getZoom() < MIN_ZOOM) {
        baseMap.flyTo(baseMap.getCenter(), { zoom: ARRIVAL_ZOOM });
      }
    },
    didClickPlace(feature: MapGeoJSONFeature) {
      const place = Place.fromMapFeature(feature, this.kind);
      PlaceStorage.previewWithDetails(place);
      this.$router.push(`/place/${place.urlEncodedId()}`);
    },
    searchBoxDidSelectPlace(place?: Place) {
      this.$router.push(place ? `/place/${place.urlEncodedId()}` : '/');
    },
  },
});
</script>
