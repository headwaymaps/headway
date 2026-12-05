<template>
  <div :class="['trip-duration-label', `tail-${tail}`, { selected }]">
    <span class="trip-duration-label-tail" />
    <span class="trip-duration-label-body">{{ duration }}</span>
  </div>
</template>

<script lang="ts">
import { defineComponent, PropType } from 'vue';

/// The corner a label's tail comes out of, pointing back at what it labels.
export type LabelTail =
  'bottom-left' | 'top-left' | 'top-right' | 'bottom-right';

/// How long a trip takes, e.g. "11 min", beside its line on the map.
export default defineComponent({
  name: 'TripDurationLabel',
  props: {
    duration: { type: String, required: true },
    selected: { type: Boolean, required: true },
    tail: { type: String as PropType<LabelTail>, required: true },
  },
});
</script>

<style lang="scss" scoped>
$tail-size: 7px;
// A shade under the route line, to read as its label rather than part of it.
$label-blue: mix($hw-active-route, black, 85%);

.trip-duration-label {
  --label-background: white;
  --label-text: #{$label-blue};
  filter: drop-shadow(0 1px 2px rgba(0, 0, 0, 0.3));
  cursor: pointer;

  &.selected {
    --label-background: #{$label-blue};
    --label-text: white;
    cursor: default;
  }

  &.tail-bottom-left,
  &.tail-top-left {
    padding-left: $tail-size;
  }
  &.tail-bottom-right,
  &.tail-top-right {
    padding-right: $tail-size;
  }
  &.tail-bottom-left,
  &.tail-bottom-right {
    padding-bottom: $tail-size;
  }
  &.tail-top-left,
  &.tail-top-right {
    padding-top: $tail-size;
  }
}

.trip-duration-label-body {
  display: block;
  padding: 4px 9px;
  border-radius: 8px;
  background: var(--label-background);
  color: var(--label-text);
  font-size: 14px;
  font-weight: 600;
  line-height: 1.3;
  white-space: nowrap;
}

// Its tip on the route. Drawn for the bottom left, then mirrored.
.trip-duration-label-tail {
  position: absolute;
  width: $tail-size * 2.6;
  height: $tail-size * 2.6;
  background: var(--label-background);
  clip-path: polygon(0 100%, 100% 61.5%, 38.5% 0);

  .tail-bottom-left > & {
    left: 0;
    bottom: 0;
  }
  .tail-bottom-right > & {
    right: 0;
    bottom: 0;
    transform: scaleX(-1);
  }
  .tail-top-left > & {
    left: 0;
    top: 0;
    transform: scaleY(-1);
  }
  .tail-top-right > & {
    right: 0;
    top: 0;
    transform: scale(-1);
  }
}
</style>
