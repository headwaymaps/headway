<template>
  <q-list>
    <q-item
      v-for="step in steps"
      :key="JSON.stringify(step)"
      :style="step.isDestination ? 'padding-bottom: 20px;' : ''"
      :data-stop-idx="step.stopIdx"
      clickable
      @click="clickedStep(step)"
    >
      <q-item-section
        :top="step.isMovement"
        class="col-3 timeline-time-mode"
        :class="step.isDestination ? 'timeline-destination' : ''"
        style="text-align: right; padding-right: 6px"
      >
        <route-pill
          v-if="step.badge"
          :badge="step.badge"
          :has-alerts="step.alertGroups.length > 0"
        />
        <span v-else-if="step.realTime">
          <q-icon name="rss_feed" />
          {{ step.leftColumn }}</span
        >
        <span v-else>
          {{ step.leftColumn }}
        </span>
      </q-item-section>
      <q-item-section class="col-1 timeline-column">
        <div
          v-if="step.lineAbove"
          :class="[...step.lineAbove.classes, 'timeline-line--above']"
          :style="{ borderLeftColor: step.lineAbove.color }"
        />
        <div
          v-if="step.lineBelow"
          :class="[...step.lineBelow.classes, 'timeline-line--below']"
          :style="{ borderLeftColor: step.lineBelow.color }"
        />
        <div
          v-if="!step.isDestination"
          :class="step.timelineClasses"
          :style="{ textAlign: 'center', borderLeftColor: step.timelineColor }"
        >
          {{ step.timeline }}
        </div>
        <div
          v-if="step.isDestination"
          :class="step.timelineClasses"
          style="text-align: center"
        >
          <svg display="block" height="41px" width="27px" viewBox="0 0 27 41">
            <g fill-rule="nonzero">
              <g :fill="PIN_COLOR">
                <path
                  d="M27,13.5 C27,19.074644 20.250001,27.000002 14.75,34.500002 C14.016665,35.500004 12.983335,35.500004 12.25,34.500002 C6.7499993,27.000002 0,19.222562 0,13.5 C0,6.0441559 6.0441559,0 13.5,0 C20.955844,0 27,6.0441559 27,13.5 Z"
                ></path>
              </g>
              <g transform="translate(8.0, 8.0)">
                <circle
                  fill="#000000"
                  opacity="0.25"
                  cx="5.5"
                  cy="5.5"
                  r="5.4999962"
                ></circle>
                <circle fill="#FFFFFF" cx="5.5" cy="5.5" r="5.4999962"></circle>
              </g>
            </g>
          </svg>
        </div>
      </q-item-section>
      <q-item-section
        :top="step.isMovement"
        :class="
          ['col-8', 'timeline-description'].concat(
            step.isDestination ? 'timeline-destination' : '',
          )
        "
        >{{ step.description }}
        <div v-if="step.detail" class="timeline-detail">{{ step.detail }}</div>
        <div v-if="step.waitTimeSeconds > 60" class="timeline-wait-time">
          {{
            $t('transit_timeline_wait_for_transit_$timeDuration', {
              timeDuration: formatDuration(step.waitTimeSeconds),
            })
          }}
        </div>
        <transit-alert-list
          v-if="step.alertGroups.length > 0"
          :groups="step.alertGroups"
        />
      </q-item-section>
    </q-item>
  </q-list>
</template>

<script lang="ts">
import { defineComponent, PropType } from 'vue';
import { formatDistance, formatDuration, formatTime } from 'src/utils/format';
import { LngLat } from 'maplibre-gl';
import {
  focusTripStep,
  hideTripStepCallout,
  PIN_COLOR,
} from 'src/utils/Markers';
import { i18n } from 'src/i18n/lang';
import Trip, { StepCallout, TransitAlertGroup, TripLeg } from 'src/models/Trip';
import Place from 'src/models/Place';
import { placeDisplayName } from 'src/i18n/utils';
import { DistanceUnits } from 'src/utils/models';
import TransitAlertList from 'src/components/TransitAlertList.vue';
import TripGroup, { LegBadge } from 'src/models/TripGroup';
import RoutePill from 'src/components/RoutePill.vue';

export default defineComponent({
  name: 'MultiModalSteps',
  components: { RoutePill, TransitAlertList },
  props: {
    trip: {
      type: Object as PropType<Trip>,
      required: true,
    },
    from: {
      type: Object as PropType<Place>,
      required: true,
    },
    to: {
      type: Object as PropType<Place>,
      required: true,
    },
    /// The stops on the way, which name the places the trip stops at.
    vias: {
      type: Array as PropType<Place[]>,
      required: true,
    },
  },
  setup() {
    return { PIN_COLOR };
  },
  data(): { steps: Step[] } {
    return {
      steps: buildSteps(this.trip, this.from, this.to, this.vias),
    };
  },
  unmounted() {
    hideTripStepCallout();
  },
  methods: {
    formatTime,
    formatDuration,
    clickedStep: (step: Step): void => {
      focusTripStep(step.position, step.callout);
    },
  },
});

type Step = {
  leftColumn: string;
  timeline: string;
  timelineClasses: string[];
  timelineColor?: string;
  /// A node's piece of the legs either side, from the edge of its row to its middle.
  lineAbove?: LegLine;
  lineBelow?: LegLine;
  description: string;
  /// A quieter second line under the description.
  detail?: string;
  /// What the rider does here, labelled on the map when the step is picked.
  callout: StepCallout;
  isMovement: boolean;
  /// For a leg, how the trip list badges it.
  badge?: LegBadge;
  alertGroups: TransitAlertGroup[];
  isDestination: boolean;
  /// Which of the trip's stops, from the start, the step is at, if any.
  stopIdx?: number;
  position: LngLat;
  realTime: boolean;
  waitTimeSeconds: number;
};

type LegLine = { classes: string[]; color?: string };

function legLine(leg: TripLeg): LegLine {
  return {
    classes: ['timeline-line', `timeline-edge-${leg.mode}`],
    color: leg.transitLeg ? leg.routeColor : undefined,
  };
}

/// What riding or walking a leg involves, beyond the pill beside it: "toward Lynnwood" over
/// "25 min · 9 stops", or for a walk, how far.
function movementDescription(
  leg: TripLeg,
  units: DistanceUnits,
): { description: string; detail?: string } {
  const t = i18n.global.t;
  if (!leg.transitLeg) {
    // Under a tenth of a mile or kilometer, the long unit would round to nothing.
    if (leg.distanceMeters < 100) {
      const shortUnits =
        units == DistanceUnits.Miles
          ? DistanceUnits.Feet
          : DistanceUnits.Meters;
      return {
        description: formatDistance(
          leg.distanceMeters,
          DistanceUnits.Meters,
          shortUnits,
          0,
        ),
      };
    }
    return {
      description: formatDistance(
        leg.distanceMeters,
        DistanceUnits.Meters,
        units,
      ),
    };
  }
  const facts = [formatDuration(leg.durationSeconds, 'shortform')];
  const stops = leg.stopsRidden;
  if (stops !== undefined) {
    facts.push(t('transit_timeline_$n_stops', { n: stops }, stops));
  }
  const detail = facts.join(' · ');
  const headsign = leg.raw.transitLeg?.headsign;
  if (!headsign) {
    return { description: detail };
  }
  return {
    description: t('transit_timeline_toward_$headsign', { headsign }),
    detail,
  };
}

function buildSteps(trip: Trip, from: Place, to: Place, vias: Place[]): Step[] {
  const firstLeg = trip.legs[0];
  if (!firstLeg) {
    console.error('Trip has no legs');
    return [];
  }

  function pairwiseForEach(
    list: TripLeg[],
    f: (prev: TripLeg, current: TripLeg | undefined) => void,
  ): void {
    for (let idx = 0; idx < list.length; idx++) {
      f(list[idx]!, list[idx + 1]);
    }
  }

  const originStep: Step = {
    leftColumn: formatTime(firstLeg.startTime),
    timeline: '',
    timelineClasses: ['timeline-node', 'timeline-origin'],
    lineBelow: legLine(firstLeg),
    stopIdx: 0,
    description: placeDisplayName(from),
    callout: firstLeg.stepCallout,
    isMovement: false,
    alertGroups: [],
    isDestination: false,
    position: firstLeg.sourceLngLat,
    realTime: firstLeg.realTime,
    waitTimeSeconds: 0,
  };

  const steps = [originStep];
  const badges = TripGroup.group([trip])[0]!.legBadges;

  pairwiseForEach(trip.legs, (prevLeg, currentLeg) => {
    let waitTimeSeconds = 0;
    if (currentLeg) {
      waitTimeSeconds =
        (currentLeg.startTime.getTime() - prevLeg.endTime.getTime()) / 1000;
    }
    steps.push({
      leftColumn: prevLeg.shortName,
      timeline: '',
      timelineClasses: ['timeline-edge', `timeline-edge-${prevLeg.mode}`],
      timelineColor: prevLeg.transitLeg ? prevLeg.routeColor : undefined,
      ...movementDescription(prevLeg, trip.preferredDistanceUnits),
      callout: prevLeg.stepCallout,
      position: prevLeg.sourceLngLat,
      isMovement: true,
      badge: badges[trip.legs.indexOf(prevLeg)]!,
      alertGroups: prevLeg.alertGroups,
      isDestination: false,
      realTime: prevLeg.realTime,
      waitTimeSeconds,
    });

    if (currentLeg) {
      const atStop = trip.stopLegIndices.includes(
        trip.legs.indexOf(currentLeg),
      );
      const description = atStop
        ? currentLeg.stopName(vias)
        : currentLeg.sourceName;
      steps.push({
        leftColumn: formatTime(currentLeg.startTime),
        timeline: '',
        timelineClasses: atStop
          ? ['timeline-node', 'timeline-stop']
          : ['timeline-node', 'timeline-transit-stop'],
        lineAbove: legLine(prevLeg),
        lineBelow: legLine(currentLeg),
        description,
        // A stop names itself, rather than what sets off from it.
        callout: atStop ? [description] : currentLeg.stepCallout,
        stopIdx: atStop
          ? trip.stopLegIndices.indexOf(trip.legs.indexOf(currentLeg)) + 1
          : undefined,
        position: currentLeg.sourceLngLat,
        isMovement: false,
        alertGroups: [],
        isDestination: false,
        realTime: currentLeg.realTime,
        waitTimeSeconds: 0,
      });
    } else {
      steps.push({
        leftColumn: formatTime(prevLeg.endTime),
        timeline: '',
        timelineClasses: ['timeline-node', 'timeline-destination'],
        lineAbove: legLine(prevLeg),
        stopIdx: vias.length + 1,
        description: placeDisplayName(to),
        callout: [i18n.global.t('leg_step_arrive')],
        position: prevLeg.destinationLngLat,
        isMovement: false,
        alertGroups: [],
        isDestination: true,
        realTime: prevLeg.realTime,
        waitTimeSeconds: 0,
      });
    }
  });

  return steps;
}
</script>

<style lang="scss">
.timeline-time-mode {
  // Hugs the timeline, and keeps a pill's badges on its own corner.
  align-items: flex-end;
}

.timeline-edge {
  position: relative;
  width: 100%;
  // To its row's edges, where the nodes' rows take over, so dashes don't double up.
  height: calc(100% + 16px);
  left: calc(50% - 6px);
  margin-top: -8px;
  margin-bottom: -8px;
}

// A node's rows carry the legs on to its middle, however tall the row, and the node draws over
// them, as stops do over the route on the map.
.timeline-column {
  position: relative;
}

.timeline-line {
  position: absolute;
  left: calc(50% - 6px);
  width: 0;

  &--above {
    top: -8px;
    bottom: 50%;
  }
  &--below {
    top: 50%;
    bottom: -8px;
  }
}

.timeline-line:not(.timeline-edge-walk):not(.timeline-edge-bicycle) {
  border-left: solid 6px;
}

// Dashes of one size however short the piece, where a dashed border would stretch them to fit.
.timeline-edge-walk,
.timeline-edge-bicycle {
  width: 6px;
  background: repeating-linear-gradient(
    to bottom,
    $walkColor 0 10px,
    transparent 10px 16px
  );
}

.timeline-edge:not(.timeline-edge-walk):not(.timeline-edge-bicycle) {
  border-left: solid 6px;
}

.timeline-node {
  position: relative;
  z-index: 1;
  background: white;
  width: 16px;
  height: 16px;
  border-radius: 8px;
  left: calc(50% - 11px);
  border: solid #888 3px;
}

.timeline-node.timeline-origin {
  border-color: black;
}

// Drawn like the stops' markers on the map.
.timeline-node.timeline-stop {
  border-color: $hw-active-route;
}

// A little smaller than the stops the rider named, centered where they'd be.
.timeline-node.timeline-transit-stop {
  width: 12px;
  height: 12px;
  margin: 2px 0;
  left: calc(50% - 9px);
  border-width: 2px;
}

.timeline-node.timeline-destination {
  border: none;
  background: none;
  // Its point on the line.
  left: calc(50% - 16.5px);
}

.timeline-time-mode.timeline-destination,
.timeline-description.timeline-destination {
  margin-top: 26px;
}

.timeline-detail {
  opacity: 0.7;
}

.timeline-wait-time {
  opacity: 0.6;
}
</style>
