<template>
  <main class="place-icons">
    <header>
      <h1>Place icons</h1>
      <input v-model="filter" placeholder="Filter icons" autofocus />
      <button v-if="filter" type="button" @click="filter = ''">Clear</button>
      <span>{{ visibleIcons.length }} icons</span>
    </header>
    <div class="icons">
      <article v-for="icon in visibleIcons" :key="icon.name">
        <div class="examples">
          <svg
            class="scene"
            viewBox="0 0 240 130"
            preserveAspectRatio="xMidYMid slice"
            aria-hidden="true"
          >
            <template v-if="icon.scene === 'park'">
              <path class="park" d="M0 0H240V130H0z" />
              <path class="wood" d="M0 0H96Q84 34 46 38T0 62z" />
              <path class="wood" d="M240 130H170Q182 104 212 102T240 84z" />
              <path class="path" d="M-5 112Q60 84 116 106T245 34" />
            </template>
            <template v-else-if="icon.scene === 'water'">
              <path class="water" d="M0 0H240V130H0z" />
              <path class="land" d="M0 130V112Q70 98 130 112T240 104V130z" />
              <path class="land" d="M112 62H122V116H112z" />
            </template>
            <template v-else>
              <path class="casing" d="M-5 112H245M116 -5V135" />
              <path class="road" d="M-5 112H245M116 -5V135" />
              <template v-if="icon.scene === 'building'">
                <path class="wall" d="M10 20H100V98H10zM134 14H230V98H134z" />
                <path class="roof" d="M10 14H100V92H10zM134 8H230V92H134z" />
              </template>
              <template v-else>
                <path class="wall" d="M0 0H92V38H0zM140 0H240V30H140z" />
                <path class="roof" d="M0 0H92V32H0zM140 0H240V24H140z" />
              </template>
            </template>
          </svg>
          <div>
            <img :src="icon.normal" alt="" class="normal" /><small>Map</small>
          </div>
          <div>
            <img :src="icon.selected" alt="" class="selected" /><small
              >Selected</small
            >
          </div>
        </div>
        <span>{{ icon.name }}</span>
      </article>
    </div>
  </main>
</template>

<script setup lang="ts">
import { computed, ref } from 'vue';

const normal = import.meta.glob<string>(
  '../../../../tileserver/assets/sprites/poi_*.svg',
  { eager: true, query: '?url', import: 'default' },
);
const selected = import.meta.glob<string>('../assets/selected/poi_*.svg', {
  eager: true,
  query: '?url',
  import: 'default',
});
type Scene = 'building' | 'park' | 'street' | 'water';
const scenes: Record<Exclude<Scene, 'building'>, string[]> = {
  park: [
    'american_football',
    'artwork',
    'attraction',
    'baseball',
    'basketball',
    'campsite',
    'cemetery',
    'dog_park',
    'drinking_water',
    'garden',
    'golf',
    'monument',
    'park',
    'picnic_site',
    'pitch',
    'playground',
    'shelter',
    'soccer',
    'tennis',
    'theme_park',
    'zoo',
  ],
  street: [
    'bicycle_parking',
    'bicycle_rental',
    'bus',
    'charging_station',
    'entrance',
    'fuel',
    'parking',
    'recycling',
    'waste_basket',
  ],
  water: ['ferry_terminal', 'harbor', 'swimming'],
};
const sceneByName = new Map(
  Object.entries(scenes).flatMap(([scene, names]) =>
    names.map((name) => [name, scene as Scene] as const),
  ),
);

const icons = Object.entries(normal)
  .map(([path, url]) => {
    const filename = path.split('/').pop()!;
    const name = filename.replace(/^poi_|\.svg$/g, '');
    return {
      name,
      scene: sceneByName.get(name) ?? 'building',
      normal: url,
      selected: selected[`../assets/selected/${filename}`],
    };
  })
  .sort((a, b) => a.name.localeCompare(b.name));
const filter = ref('');
const visibleIcons = computed(() =>
  icons.filter((icon) => icon.name.includes(filter.value.toLowerCase().trim())),
);
</script>

<style scoped>
.place-icons {
  min-height: 100vh;
  padding: 16px;
  font-family: sans-serif;
  background: #f5f5f5;
}
header {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 12px;
  margin-bottom: 16px;
}
h1 {
  font-size: 20px;
  margin: 0;
}
.icons {
  display: grid;
  grid-template-columns: repeat(auto-fill, minmax(220px, 1fr));
  gap: 12px;
}
article {
  padding-bottom: 12px;
  overflow: hidden;
  text-align: center;
  background: white;
  border: 1px solid #ddd;
  border-radius: 6px;
  overflow-wrap: anywhere;
}
.examples {
  position: relative;
  display: flex;
  align-items: end;
  justify-content: space-around;
  height: 130px;
  margin-bottom: 12px;
  padding-bottom: 12px;
  background: rgb(241, 239, 231);
}
.scene {
  position: absolute;
  inset: 0;
  width: 100%;
  height: 100%;
}
.park {
  fill: rgb(170, 226, 141);
}
.wood {
  fill: rgb(145, 212, 111);
}
.water {
  fill: rgb(141, 220, 248);
}
.land {
  fill: rgb(241, 239, 231);
}
.roof {
  fill: rgb(220, 225, 209);
}
.wall {
  fill: rgb(196, 202, 186);
}
.path,
.road,
.casing {
  fill: none;
  stroke: hsl(0, 0%, 86%);
  stroke-width: 14;
}
.casing {
  stroke: hsl(0, 0%, 74%);
  stroke-width: 16;
}
.path {
  stroke: hsl(0, 0%, 96%);
  stroke-width: 3;
  stroke-dasharray: 6 3;
}
.examples div {
  position: relative;
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 4px;
}
.normal {
  width: 32.5px;
  height: 32.5px;
}
.selected {
  width: 75px;
  height: 75px;
}
small {
  color: #444;
}
</style>
