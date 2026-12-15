<template>
  <div class="top-card">
    <search-box
      :tabindex="1"
      offers-kinds
      @did-select-place="searchBoxDidSelectPlace"
      @did-submit-search="
        (searchText) =>
          $router.push(`/search/${encodeURIComponent(searchText)}`)
      "
    >
      <q-btn-dropdown
        class="settings-button"
        flat
        no-ripple
        no-icon-animation
        dense
        text-color="dark"
        dropdown-icon="menu"
      >
        <q-list>
          <q-item v-if="aboutUrl && aboutLinkText">
            <q-btn
              dense
              icon="info"
              no-caps
              flat
              :href="aboutUrl"
              :label="aboutLinkText"
            />
          </q-item>
          <q-item>
            <q-btn
              dense
              icon="favorite"
              no-caps
              flat
              to="/attributions"
              :label="$t('attributions')"
            />
          </q-item>
          <q-item v-if="contactUrl && contactLinkText">
            <q-btn
              dense
              icon="mail"
              no-caps
              flat
              :href="contactUrl"
              :label="contactLinkText"
            />
          </q-item>
        </q-list>
      </q-btn-dropdown>
    </search-box>
  </div>
</template>

<script lang="ts">
import { getBaseMap } from 'src/components/BaseMap.vue';
import SearchBox from 'src/components/SearchBox.vue';
import Place, { PlaceStorage } from 'src/models/Place';
import Config from 'src/utils/Config';
import { defineComponent } from 'vue';

export default defineComponent({
  name: 'BaseMapPage',
  components: { SearchBox },
  data: function (): {
    aboutUrl?: string;
    aboutLinkText?: string;
    contactUrl?: string;
    contactLinkText?: string;
  } {
    return Config.shared;
  },
  mounted: function () {
    getBaseMap()?.removeAllMarkers();
  },
  methods: {
    searchBoxDidSelectPlace(place?: Place) {
      if (place) {
        PlaceStorage.preview(place);
        this.$router.push(`/place/${place.urlEncodedId()}`);
      }
    },
  },
});
</script>

<style lang="scss">
.front-page {
  .settings-button {
    padding-left: 12px;
    padding-right: 12px;
    // Only round the outer corners to make this button
    // feel like it's part of the text-input component
    border-top-left-radius: 0px;
    border-bottom-left-radius: 0px;
  }
}
</style>
