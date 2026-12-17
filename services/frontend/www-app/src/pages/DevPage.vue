<template>
  <main class="dev-pages">
    <h1>Dev pages</h1>
    <ul>
      <li v-for="page in pages" :key="page.path">
        <router-link :to="page.path">{{ page.title }}</router-link>
      </li>
    </ul>
  </main>
</template>

<script setup lang="ts">
const pages = [
  { path: '/dev/places', title: 'Place icons' },
  { path: '/dev/shields', title: 'Road shields' },
  { path: '/dev/buildings', title: 'Building light' },
];
</script>

<style scoped>
.dev-pages {
  padding: 16px;
  font-family: sans-serif;
}
h1 {
  font-size: 20px;
  margin: 0 0 16px;
}
li {
  margin-bottom: 8px;
}
</style>
