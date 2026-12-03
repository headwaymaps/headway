<template>
  <q-item-label class="trip-legs">
    <span
      v-for="(legIdx, shownIdx) in shownLegIndices"
      :key="legIdx"
      class="trip-leg"
    >
      <template v-if="shownIdx > 0">
        <svg
          v-if="stopBefore(shownIdx) !== undefined"
          class="trip-leg-stop"
          viewBox="0 0 12 12"
          width="12"
          height="12"
          @click.stop="$emit('focusStop', stopBefore(shownIdx)!)"
        >
          <circle
            cx="6"
            cy="6"
            r="4"
            fill="white"
            :stroke="ROUTE_COLOR"
            stroke-width="2"
          />
        </svg>
        <q-icon v-else name="chevron_right" class="trip-leg-arrow" />
      </template>
      <route-pill
        :badge="badges[legIdx]!"
        :real-time="trip.legs[legIdx]!.realTime"
        :has-alerts="trip.legs[legIdx]!.alerts.length > 0"
        @click.stop="$emit('focusLeg', legIdx)"
      />
    </span>
  </q-item-label>
  <transit-alert-list
    v-if="trip.hasAlerts"
    :groups="trip.alertGroups"
    :hidden="!active"
  />
</template>
<script lang="ts">
import { defineComponent, PropType } from 'vue';
import Trip from 'src/models/Trip';
import TripGroup, { LegBadge } from 'src/models/TripGroup';
import RoutePill from 'src/components/RoutePill.vue';
import TransitAlertList from 'src/components/TransitAlertList.vue';
import { Palette } from 'src/utils/palette';

export default defineComponent({
  name: 'MultiModalListItem',
  components: { RoutePill, TransitAlertList },
  props: {
    trip: {
      type: Object as PropType<Trip>,
      required: true,
    },
    active: {
      type: Boolean,
      required: true,
    },
    /// Badges for the legs that cover every departure in the trip's group.
    legBadges: {
      type: Array as PropType<LegBadge[]>,
      default: undefined,
    },
  },
  emits: {
    focusLeg: (legIdx: number) => Number.isInteger(legIdx),
    /// The stop where leg `legIdx` sets off from.
    focusStop: (legIdx: number) => Number.isInteger(legIdx),
  },
  setup() {
    return { ROUTE_COLOR: Palette.activeRoute };
  },
  computed: {
    badges(): LegBadge[] {
      return (
        this.legBadges ?? TripGroup.group([this.trip as Trip])[0]!.legBadges
      );
    },
    /// The legs worth a pill: a short walk is too small to be worth the room, and one at either
    /// end of the trip more so.
    shownLegIndices(): number[] {
      const lastIdx = this.badges.length - 1;
      return this.badges.flatMap((badge, idx) => {
        if (badge.kind != 'selfPowered') {
          return [idx];
        }
        const atEnd = idx == 0 || idx == lastIdx;
        const tooShort = badge.minutes <= (atEnd ? 2 : 1);
        return tooShort ? [] : [idx];
      });
    },
  },
  methods: {
    /// The leg setting off from a stop on the way between the shown pill at `shownIdx` and the one
    /// before it, if there is one.
    stopBefore(shownIdx: number): number | undefined {
      const from = this.shownLegIndices[shownIdx - 1]!;
      const to = this.shownLegIndices[shownIdx]!;
      return this.trip.stopLegIndices.find((idx) => from < idx && idx <= to);
    },
  },
});
</script>

<style lang="scss">
.trip-legs {
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  // Room for the badges hanging above a wrapped row's pills.
  row-gap: 8px;
  padding-top: 4px;
}
.trip-leg {
  display: inline-flex;
  align-items: center;
  gap: 2px;
}
// Each separator sits midway between its pills, counting the gap after it.
.trip-leg-stop {
  margin: 0 5px 0 7px;
  cursor: pointer;
}
.trip-leg-arrow {
  color: $hw-dark-gray;
  // Clear of the badges hanging off the previous pill's corner.
  margin: 0 3px 0 5px;
}
</style>
