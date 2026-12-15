<template>
  <div class="app-container" :class="appClass">
    <router-view />
    <base-map :has-panel="appClass !== 'front-page'" />
  </div>
</template>

<script lang="ts">
import { defineComponent } from 'vue';
import BaseMap from 'src/components/BaseMap.vue';

export default defineComponent({
  name: 'MainLayout',
  components: { BaseMap },
  props: {
    appClass: {
      type: String,
      default: undefined,
    },
  },
  mounted() {
    this.$q.screen.setSizes({ md: 800 });
  },
});
</script>

<style lang="scss">
body.mobile {
  .app-container {
    @media screen and (max-width: 799px) {
      // -webkit-fill-available is a well supported way to fill the viewport
      // while avoiding the address bar on iOS.
      //
      // The rule exists on chrome on android but, it doesn't behave the same.
      //
      // 100dvh is a cross platform alternative to -webkit-fill-available that
      // seems to behave equally on Safari on iOS and Chrome on Android,
      // but it's still pretty new, and not yet supported at all on Firefox.
      height: calc(100vh - 55px);
      height: -webkit-fill-available;
      height: -moz-fill-available;
      height: 100dvh;
    }
  }
}

.app-container {
  width: 100%;
  height: 100vh;
  display: flex;
  flex-direction: column;
  @media screen and (min-width: 800px) {
    position: relative;
  }
}

.top-card {
  border-bottom: solid #ccc 1px;
  padding: 16px;
  // needs z-index for:
  //   - casting shadow onto map
  //   - search results autocomplete menu rendered above .bottom-card
  z-index: 2;
  @media screen and (max-width: 799px) {
    order: 1;

    box-shadow: 0px 0px 5px #00000088;
  }
  @media screen and (min-width: 800px) {
    order: 1;
    width: var(--left-panel-width);
    background: white;
  }
}

.bottom-card {
  overflow-y: scroll;
  @media screen and (max-width: 799px) {
    order: 3;
    width: 100%;
    box-shadow: 0px 0px 5px #00000088;
    // need z-index to cast shadow onto map
    z-index: 1;
  }

  @media screen and (min-width: 800px) {
    order: 2;
    width: var(--left-panel-width);
    flex: 1;
    // over the map
    z-index: 1;
    background: white;
  }
}

:root {
  --left-panel-max-width: 500px;
  --left-panel-min-width: 370px;
  --left-panel-width: min(
    max(33%, var(--left-panel-min-width)),
    var(--left-panel-max-width)
  );
}

#map {
  z-index: 0;

  @media screen and (max-width: 799px) {
    // This is tall enough to keep the map UI from overlapping.
    // Ironically the "wide"/"desktop" layout is slightly less tall than the
    // "mobile optimized" layout, which only needs about 170px
    min-height: 190px;
    width: 100%;
    order: 2;
    flex: 1;
  }

  // The map fills the window, with the panel lying over its left side.
  @media screen and (min-width: 800px) {
    position: absolute;
    inset: 0;

    .maplibregl-ctrl-bottom-left {
      left: var(--left-panel-width);
    }
  }
}

// Interface casts shadows on map
#map:before {
  // Left inner shadow
  @media screen and (min-width: 800px) {
    content: '';
    position: absolute;
    left: var(--left-panel-width);
    pointer-events: none;
    // need z-index to cast shadow onto map
    z-index: 1;
    height: 100%;
    width: 10px;
    box-shadow: inset 5px 0px 5px -5px #00000088;
  }
}
</style>
