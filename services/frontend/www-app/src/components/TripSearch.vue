<template>
  <div>
    <div ref="stopsWrap" class="trip-search-stops-wrap">
      <!-- One line behind every row, so moving a row doesn't take a piece of it along. -->
      <div
        v-if="railLine"
        class="trip-search-rail-line"
        :style="{ top: `${railLine.top}px`, height: `${railLine.height}px` }"
      />
      <transition-group
        tag="div"
        name="trip-search-stop"
        class="trip-search-stops"
        @before-leave="fixHeight"
        @enter="growIn"
        @after-enter="unfixHeight"
      >
        <div
          v-for="(row, index) in rows"
          :key="rowKey(row)"
          class="trip-search-stop"
        >
          <div
            class="trip-search-rail"
            :class="{ 'trip-search-rail--stop': isStop(row) }"
            role="button"
            :aria-label="$t('trip_search_reorder_stop')"
            @pointerdown="startReorder($event, index)"
            @pointermove="moveReorder"
            @pointerup="endReorder"
            @pointercancel="cancelReorder"
            @lostpointercapture="cancelReorder"
            @click="clickedRail(row)"
          >
            <q-icon v-if="row === ADD_STOP" :name="addIcon" size="20px" />
            <q-icon
              v-else-if="row === COLLAPSED"
              name="chevron_right"
              size="20px"
              class="trip-search-rail-expand"
            />
            <!-- eslint-disable vue/no-v-html -->
            <span
              v-else-if="railMarker(row) === 'end'"
              class="trip-search-rail-pin"
              v-html="pinSvg"
            />
            <!-- eslint-enable vue/no-v-html -->
            <span
              v-else
              :class="`trip-search-rail-dot trip-search-rail-dot--${railMarker(row)}`"
            />
          </div>
          <q-btn
            v-if="row === ADD_STOP"
            flat
            no-caps
            dense
            :label="$t('add_stop')"
            class="trip-search-add-stop"
            @click="addStop"
          />
          <q-btn
            v-else-if="row === COLLAPSED"
            flat
            no-caps
            dense
            :label="$t('$count_more_stops', { count: stops.length - 2 })"
            class="trip-search-add-stop"
            @click="$emit('expandStops')"
          />
          <search-box
            v-else
            ref="searchBoxes"
            :hint="stopHint(row)"
            :style="{ flex: 1 }"
            :initial-place="row.place"
            :loading="loading && !row.place"
            :tabindex="index + 1"
            :removable="canRemoveStops || isNewStop(row)"
            :autofocus="isNewStop(row)"
            offers-current-location
            @did-select-place="(place?: Place) => didSelectStop(row, place)"
            @did-remove="didRemoveStop(row)"
          />
        </div>
      </transition-group>
    </div>
    <travel-mode-bar
      style="margin-top: 16px"
      :current-mode="currentMode"
      :to-place="toPlace"
      :from-place="fromPlace"
      :directions-path="directionsPath"
      :query="modeQuery"
    />
    <div v-if="isTransit()" style="margin-top: 8px; margin-bottom: -8px">
      <div v-if="searchTime || searchDate">
        <q-btn
          v-if="!arriveBy"
          :label="$t('trip_search_depart_at')"
          icon="arrow_drop_down"
          outline
          style="padding-left: 4px; padding-right: 8px; margin-right: 8px"
          dense
          size="sm"
          @click="didClickDepartAt"
        />
        <q-btn
          v-if="arriveBy"
          :label="$t('trip_search_arrive_by')"
          icon="arrow_drop_down"
          outline
          style="padding-left: 4px; padding-right: 8px; margin-right: 8px"
          dense
          size="sm"
          @click="didClickArriveBy"
        />
        <input
          type="time"
          :value="initialSearch.searchTime"
          @change="
            (event) => (searchTime = (event.target as HTMLInputElement).value)
          "
        />
        <input
          type="date"
          :value="initialSearch.searchDate"
          @change="
            (event) => (searchDate = (event.target as HTMLInputElement).value)
          "
        />
      </div>
      <q-btn
        v-else
        :label="$t('trip_search_depart_now')"
        icon="arrow_drop_down"
        outline
        style="padding-left: 4px; padding-right: 8px"
        dense
        size="sm"
        @click="didClickDepartNow"
      />
      <q-checkbox
        v-model="transitWithBicycle"
        :label="$t('trip_search_transit_with_bike')"
      />
    </div>
  </div>
</template>
<script lang="ts">
import { TravelMode } from 'src/utils/models';
import { defineComponent, PropType } from 'vue';
import TravelModeBar from 'src/components/TravelModeBar.vue';
import SearchBox from 'src/components/SearchBox.vue';
import Place from 'src/models/Place';
import TripStop from 'src/models/TripStop';
import { placeDisplayName } from 'src/i18n/utils';
import type { LocationQueryRaw } from 'vue-router';
import { Marker } from 'maplibre-gl';
import { focusTripStep, PIN_COLOR } from 'src/utils/Markers';

/// A plus in a circle, drawn like the fields' clear buttons.
const ADD_ICON =
  'img:data:image/svg+xml,' +
  encodeURIComponent(
    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" ' +
      'stroke="black" stroke-width="1.25" stroke-linecap="round">' +
      '<circle cx="12" cy="12" r="9"/><path d="M12 8v8M8 12h8"/></svg>',
  );

/// The "Add stop" row, which can be dragged to where the new stop should go.
const ADD_STOP = 'addStop';
/// The stops between the first and last, folded away.
const COLLAPSED = 'collapsedStops';
type Row = TripStop | typeof ADD_STOP | typeof COLLAPSED;

/// A row being dragged by its handle to another place in the list. Laid out straight on the
/// rows' elements, so the list doesn't re-render, and animate, under the pointer.
type Reorder = {
  rows: HTMLElement[];
  index: number;
  /// Where it would land if let go now.
  target: number;
  startY: number;
  dy: number;
  /// Each row's vertical center when the drag began.
  centers: number[];
  /// How far the others move to make room for it.
  step: number;
};

export default defineComponent({
  name: 'TripSearch',
  components: { SearchBox, TravelModeBar },
  props: {
    /// From start to end; always at least two, though either end can be blank.
    stops: {
      type: Array as PropType<TripStop[]>,
      required: true,
    },
    /// While the stops' places are being looked up, e.g. from ids in the URL.
    loading: Boolean,
    /// Folds the stops between the first and last away, to make room for the trips.
    collapsesStops: Boolean,
    currentMode: { type: String as () => TravelMode, required: true },
    directionsPath: {
      type: String,
      default: '/directions',
    },
    /// Carried along when switching modes.
    modeQuery: {
      type: Object as PropType<LocationQueryRaw>,
      default: () => ({}),
    },
    didChangeStops: {
      type: Function as PropType<(stops: TripStop[]) => void>,
      required: true,
    },
    initialSearch: {
      type: Object as PropType<{
        searchTime?: string;
        searchDate?: string;
        arriveBy?: boolean;
        transitWithBicycle?: boolean;
      }>,
      required: true,
    },
    searchDidChange: {
      type: Function as PropType<
        (newValue: {
          searchTime?: string;
          searchDate?: string;
          arriveBy?: boolean;
          transitWithBicycle: boolean;
        }) => void
      >,
      required: true,
    },
  },
  emits: ['expandStops'],
  data(): {
    searchTime?: string;
    searchDate?: string;
    arriveBy?: boolean;
    transitWithBicycle: boolean;
    addIcon: string;
    ADD_STOP: typeof ADD_STOP;
    COLLAPSED: typeof COLLAPSED;
    reorder?: Reorder;
    /// Where the rail's line runs, from the first stop's marker to the last's.
    railLine?: { top: number; height: number };
    railObserver?: ResizeObserver;
    /// Whether the pointer moved since it went down on a rail marker, so letting go isn't a click.
    railDragged: boolean;
    /// The blank field "Add stop" opens, in its place.
    newStop?: TripStop;
    /// The stop "Add stop" was dragged above, or undefined when it's after the last. Stops
    /// added there go above that stop too, so "Add stop" stays where it was put.
    newStopBefore?: number;
  } {
    return {
      addIcon: ADD_ICON,
      ADD_STOP,
      COLLAPSED,
      reorder: undefined,
      railLine: undefined,
      railObserver: undefined,
      railDragged: false,
      newStop: undefined,
      newStopBefore: undefined,
      searchTime: this.initialSearch.searchTime,
      searchDate: this.initialSearch.searchDate,
      arriveBy: this.initialSearch.arriveBy,
      transitWithBicycle: this.initialSearch.transitWithBicycle ?? false,
    };
  },
  computed: {
    rows(): Row[] {
      // Folding saves room only with two or more stops in between.
      const stopRows: Row[] =
        this.collapsesStops && this.stops.length >= 4
          ? [this.stops[0]!, COLLAPSED, this.stops[this.stops.length - 1]!]
          : this.stops;
      const newRow =
        this.newStop ?? (this.fromPlace && this.toPlace && ADD_STOP);
      if (!newRow) return stopRows;
      const before = stopRows.findIndex(
        (row) => this.isStop(row) && row.key === this.newStopBefore,
      );
      return inserted(
        stopRows,
        before === -1 ? stopRows.length : before,
        newRow,
      );
    },
    /// Where a stop added with "Add stop" goes.
    newStopIndex(): number {
      const index = this.stops.findIndex(
        (stop) => stop.key === this.newStopBefore,
      );
      return index === -1 ? this.stops.length : index;
    },
    fromPlace(): Place | undefined {
      return this.stops[0]!.place;
    },
    toPlace(): Place | undefined {
      return this.stops[this.stops.length - 1]!.place;
    },
    /// The end's pin.
    pinSvg(): string {
      return new Marker({ color: PIN_COLOR }).getElement().innerHTML;
    },
    /// A trip always has a start and an end, even if they're blank.
    canRemoveStops(): boolean {
      return this.stops.length > 2;
    },
  },
  watch: {
    searchTime: function () {
      this.emitSearch();
    },
    searchDate: function () {
      this.emitSearch();
    },
    arriveBy: function () {
      this.emitSearch();
    },
    transitWithBicycle: function () {
      this.emitSearch();
    },
  },
  mounted() {
    // Rows grow, shrink, come, and go, animated, so follow their size rather than the data.
    this.railObserver = new ResizeObserver(() => this.measureRail());
    this.railObserver.observe(this.$refs.stopsWrap as HTMLElement);
    this.measureRail();
  },
  updated() {
    this.measureRail();
  },
  beforeUnmount() {
    this.railObserver?.disconnect();
  },
  methods: {
    emitSearch() {
      const { searchTime, searchDate, arriveBy, transitWithBicycle } = this;
      this.searchDidChange({
        searchTime,
        searchDate,
        arriveBy,
        transitWithBicycle,
      });
    },
    isTransit(): boolean {
      return this.currentMode == TravelMode.Transit;
    },
    didClickDepartAt() {
      this.arriveBy = true;
    },
    didClickArriveBy() {
      this.arriveBy = false;
      this.searchTime = undefined;
      this.searchDate = undefined;
    },
    didClickDepartNow() {
      // BRITTLE: search date needs to be set first
      // beacuse OTP will error if a time is set without a date.
      this.searchDate = dateToInput(new Date());
      this.searchTime = timeToInput(new Date());
    },
    /// Gives a leaving stop a height to collapse from.
    fixHeight(el: Element) {
      this.setHeight(el as HTMLElement, (el as HTMLElement).offsetHeight);
    },
    /// The height an added row opens to from nothing, so the rows below slide down to make
    /// room rather than jump.
    growIn(el: Element) {
      const row = el as HTMLElement;
      row.classList.remove('trip-search-stop-enter-from');
      this.setHeight(row, row.offsetHeight);
      row.classList.add('trip-search-stop-enter-from');
    },
    setHeight(row: HTMLElement, height: number) {
      row.style.height = `${height}px`;
      row.style.setProperty('--row-height', `${height}px`);
    },
    unfixHeight(el: Element) {
      (el as HTMLElement).style.height = '';
    },
    /// Lays the rail's line from the first stop's marker to the last's, where the rows sit
    /// untransformed: a row being dragged doesn't move it.
    measureRail() {
      if (this.reorder) return;
      const wrap = this.$refs.stopsWrap as HTMLElement | undefined;
      if (!wrap) return;
      const rails = [
        ...wrap.querySelectorAll<HTMLElement>(
          '.trip-search-stop:not(.trip-search-stop-leave-active) > .trip-search-rail--stop',
        ),
      ];
      const centers = rails.map((rail) => {
        let top = rail.offsetHeight / 2;
        for (let el: HTMLElement | null = rail; el && el !== wrap;) {
          top += el.offsetTop;
          el = el.offsetParent as HTMLElement | null;
        }
        return top;
      });
      const top = centers[0];
      const bottom = centers[centers.length - 1];
      const line =
        top === undefined || bottom === undefined
          ? undefined
          : { top, height: bottom - top };
      if (
        line?.top !== this.railLine?.top ||
        line?.height !== this.railLine?.height
      ) {
        this.railLine = line;
      }
    },
    /// How a stop is marked on the rail, like its marker on the map.
    railMarker(row: TripStop): 'start' | 'via' | 'end' | 'unset' {
      const index = this.stops.indexOf(row);
      if (index === -1 || !row.place) return 'unset';
      if (index === 0) return 'start';
      if (index === this.stops.length - 1) return 'end';
      return 'via';
    },
    isStop(row: Row): row is TripStop {
      return row !== ADD_STOP && row !== COLLAPSED;
    },
    rowKey(row: Row): string | number {
      if (row === COLLAPSED) return COLLAPSED;
      return row === ADD_STOP || this.isNewStop(row) ? ADD_STOP : row.key;
    },
    /// The stops the rows stand for, in order.
    stopsIn(rows: Row[]): TripStop[] {
      return rows.flatMap((row) => {
        if (row === ADD_STOP) return [];
        if (row === COLLAPSED) return this.stops.slice(1, -1);
        return [row];
      });
    },
    /// A click, rather than a drag, adds a stop at "Add stop", unfolds the stops, or shows a
    /// stop on the map.
    clickedRail(row: Row) {
      if (this.railDragged) {
        this.railDragged = false;
        return;
      }
      if (row === ADD_STOP) {
        this.addStop();
      } else if (row === COLLAPSED) {
        this.$emit('expandStops');
      } else if (row.place) {
        focusTripStep(row.place.point, [placeDisplayName(row.place)]);
      }
    },
    stopHint(row: TripStop): string {
      if (this.isNewStop(row)) return this.$t('add_stop');
      if (row === this.stops[0]) return this.$t('search.from');
      if (row === this.stops[this.stops.length - 1])
        return this.$t('search.to');
      return '';
    },
    startBox(): InstanceType<typeof SearchBox> {
      return (this.$refs.searchBoxes as InstanceType<typeof SearchBox>[])[0]!;
    },
    focusStart() {
      this.startBox().focus();
    },
    isTypingStart(): boolean {
      return !!this.startBox().inputText;
    },
    addStop() {
      this.newStop = new TripStop();
    },
    isNewStop(row: Row): boolean {
      return this.isStop(row) && row.key === this.newStop?.key;
    },
    didSelectStop(row: TripStop, place?: Place) {
      if (this.isNewStop(row)) {
        this.newStop = undefined;
        this.didChangeStops(
          inserted(this.stops, this.newStopIndex, row.withPlace(place)),
        );
      } else {
        this.didChangeStops(
          this.stops.map((stop) =>
            stop.key === row.key ? row.withPlace(place) : stop,
          ),
        );
      }
    },
    didRemoveStop(row: TripStop) {
      if (this.isNewStop(row)) {
        this.newStop = undefined;
      } else {
        this.didChangeStops(this.stops.filter((stop) => stop.key !== row.key));
      }
    },
    startReorder(event: PointerEvent, index: number) {
      event.preventDefault();
      this.railDragged = false;
      if (this.newStop || this.rows[index] === COLLAPSED) return;
      (event.currentTarget as Element).setPointerCapture(event.pointerId);
      const rows = [
        ...(this.$el as HTMLElement).querySelectorAll<HTMLElement>(
          '.trip-search-stops > .trip-search-stop',
        ),
      ];
      rows[0]!.parentElement!.classList.add('trip-search-stops--reordering');
      rows[index]!.classList.add('trip-search-stop--dragged');
      const centers = rows.map((row) => {
        const { top, height } = row.getBoundingClientRect();
        return top + height / 2;
      });
      const gap = parseFloat(getComputedStyle(rows[0]!.parentElement!).rowGap);
      this.reorder = {
        rows,
        index,
        target: index,
        startY: event.clientY,
        dy: 0,
        centers,
        step: rows[index]!.offsetHeight + gap,
      };
    },
    moveReorder(event: PointerEvent) {
      const reorder = this.reorder;
      if (!reorder) return;
      reorder.dy = event.clientY - reorder.startY;
      if (Math.abs(reorder.dy) > 3) this.railDragged = true;
      const center = reorder.centers[reorder.index]! + reorder.dy;
      reorder.target = reorder.centers.filter(
        (c, i) => i !== reorder.index && c < center,
      ).length;
      reorder.rows.forEach((row, i) => {
        row.style.transform = `translateY(${this.reorderOffset(reorder, i)}px)`;
      });
      this.layRailForDrop(reorder);
    },
    /// Runs the rail's line between the stops as they'd sit if dropped now, so a stop moved
    /// aside to make room stays on it.
    layRailForDrop(reorder: Reorder) {
      const wrap = this.$refs.stopsWrap as HTMLElement;
      const wrapTop = wrap.getBoundingClientRect().top;
      const centers = this.rows.flatMap((row, i) => {
        if (row === ADD_STOP) return [];
        const center =
          i === reorder.index
            ? reorder.centers[reorder.target]!
            : reorder.centers[i]! + this.reorderOffset(reorder, i);
        return [center - wrapTop];
      });
      const top = Math.min(...centers);
      this.railLine = { top, height: Math.max(...centers) - top };
    },
    async endReorder() {
      const reorder = this.reorder;
      this.reorder = undefined;
      if (!reorder) return;
      if (reorder.target === reorder.index) {
        this.settle(reorder);
        return;
      }
      const dragged = reorder.rows[reorder.index]!;
      const container = dragged.parentElement!;
      const droppedAt = dragged.getBoundingClientRect().top;
      // The others are already where they're going; only the dropped one has any way to go.
      container.classList.add('trip-search-stops--dropping');
      container.classList.remove('trip-search-stops--reordering');
      for (const row of reorder.rows) row.style.transform = '';

      const rows = [...this.rows];
      const [moved] = rows.splice(reorder.index, 1);
      rows.splice(reorder.target, 0, moved!);
      const stops = this.stopsIn(rows);
      const addAt = rows.indexOf(ADD_STOP);
      if (addAt !== -1) {
        this.newStopBefore = this.stopsIn(rows.slice(addAt))[0]?.key;
      }
      if (stops.some((stop, i) => stop !== this.stops[i])) {
        this.didChangeStops(stops);
      }
      await this.$nextTick();

      container.classList.remove('trip-search-stops--dropping');
      this.glide(dragged, droppedAt - dragged.getBoundingClientRect().top);
    },
    cancelReorder() {
      const reorder = this.reorder;
      this.reorder = undefined;
      if (reorder) this.settle(reorder);
    },
    /// How far row `i` is shifted: the dragged one follows the pointer, and the others make room.
    reorderOffset(
      { index: from, target: to, dy, step }: Reorder,
      i: number,
    ): number {
      if (i === from) return dy;
      if (from < i && i <= to) return -step;
      if (to <= i && i < from) return step;
      return 0;
    },
    /// Slides every row back to where it was before the drag.
    settle({ rows }: Reorder) {
      rows[0]!.parentElement!.classList.remove('trip-search-stops--reordering');
      rows.forEach((row) => this.glide(row, 0));
      this.measureRail();
    },
    /// Slides `row` from `dy` off its place into it.
    glide(row: HTMLElement, dy: number) {
      if (dy !== 0) row.style.transform = `translateY(${dy}px)`;
      void row.offsetHeight;
      row.style.transition = 'transform 150ms ease-out';
      row.style.transform = '';
      setTimeout(() => {
        row.style.transition = '';
        row.classList.remove('trip-search-stop--dragged');
      }, 150);
    },
    placeDisplayName,
  },
});

function inserted<T>(list: T[], index: number, item: T): T[] {
  return [...list.slice(0, index), item, ...list.slice(index)];
}

function dateToInput(date: Date) {
  return (
    date.getFullYear() +
    '-' +
    ('0' + (date.getMonth() + 1)).slice(-2) +
    '-' +
    ('0' + date.getDate()).slice(-2)
  );
}

function timeToInput(date: Date) {
  return (
    ('0' + date.getHours()).slice(-2) +
    ':' +
    ('0' + date.getMinutes()).slice(-2)
  );
}
</script>

<style lang="scss" scoped>
$handle-width: 28px;
$stop-gap: 4px;

$stops-gap: 8px;

.trip-search-stops {
  display: flex;
  flex-direction: column;
  gap: $stops-gap;
}

.trip-search-stop {
  display: flex;
  align-items: center;
  gap: $stop-gap;

  &--dragged {
    position: relative;
    z-index: 1;
  }
}

// The others make room for the stop being dragged.
.trip-search-stops--reordering
  > .trip-search-stop:not(.trip-search-stop--dragged) {
  transition: transform 150ms ease-out;
}

// Moved into place by the drag already.
.trip-search-stops--dropping > .trip-search-stop-move {
  transition: none;
}

.trip-search-stop-move {
  transition: transform 200ms ease-out;
}

// A removed stop fades as it collapses, gap and all, so what's below it slides up with it.
// An added one does the reverse.
.trip-search-stop-enter-active,
.trip-search-stop-leave-active {
  overflow: hidden;
  transition:
    opacity 150ms ease-out,
    height 200ms ease-out,
    margin-bottom 200ms ease-out;
}

.trip-search-stop-enter-from,
.trip-search-stop-leave-to {
  height: 0 !important;
  margin-bottom: -$stops-gap;
  opacity: 0;
}

// Clipped as the row opens or closes, rather than squashed.
.trip-search-stop-enter-active > *,
.trip-search-stop-leave-active > * {
  min-height: var(--row-height);
}

.trip-search-add-stop {
  color: $dark;
  font-weight: 500;
}

// Down the stops' left: a line like the route's on the map, through each stop's marker.
.trip-search-rail {
  flex-shrink: 0;
  align-self: stretch;
  position: relative;
  display: flex;
  align-items: center;
  justify-content: center;
  width: $handle-width;
  color: $hw-field-label;
  cursor: grab;
  // Dragging a marker reorders; it mustn't also scroll the page.
  touch-action: none;

  > * {
    position: relative;
    z-index: 1;
  }

  .q-icon {
    background: white;
    border-radius: 50%;
  }
}

.trip-search-stops-wrap {
  position: relative;
}

.trip-search-rail-line {
  position: absolute;
  // Alongside the rows making room for one being dragged.
  transition:
    top 150ms ease-out,
    height 150ms ease-out;
  left: calc(#{$handle-width} / 2 - 2px);
  width: 4px;
  background: $hw-active-route;
}

// Above the line, which would otherwise draw over rows that aren't positioned.
.trip-search-stops {
  position: relative;
}

.trip-search-rail-expand {
  border-radius: 50%;
  background: white;
  border: solid 1.25px black;
}

.trip-search-rail-dot {
  width: 16px;
  height: 16px;
  border-radius: 50%;
  background: white;

  &--start {
    border: solid 2px #111;
  }
  &--via {
    border: solid 3px $hw-active-route;
  }
  &--unset {
    border: solid 2px $hw-field-label;
  }
}

.trip-search-rail-pin {
  display: flex;
  :deep(svg) {
    width: auto;
    height: 30px;
  }
}
</style>
