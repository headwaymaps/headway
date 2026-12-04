import { GradeShade } from 'src/utils/grade';

enum LegPart {
  START = 'start',
  MIDDLE = 'middle',
  /// A darker edge under the leg's line, beneath every leg of the trip.
  CASING = 'casing',
  /// The rest of the transit route, beyond the part this leg rides.
  CONTEXT = 'context',
  /// A dot at every ordinary stop on the portion of the route the rider travels.
  RIDDEN_STOPS = 'ridden_stops',
  /// The same, for the stops beyond the part the rider is aboard for.
  CONTEXT_STOPS = 'context_stops',
  /// The stops where the rider boards and alights, drawn heavier than the rest.
  ON_OFF_STOPS = 'on_off_stops',
  /// Steep stretches of a walking or cycling leg, drawn over the leg in their shade's color.
  STEEP = 'steep',
  /// What the compared routes share, drawn over the routes themselves.
  COMPARED_COMMON = 'compared_common',
  /// Where a compared route is alone.
  COMPARED_SOLO = 'compared_solo',
  /// Where a compared route overlaps only some of the others.
  COMPARED_PARTLY_SHARED = 'compared_partly_shared',
  /// Direction of travel, over the lines where nothing's offset.
  COMPARED_CHEVRONS = 'compared_chevrons',
  /// Direction of travel, over a route's offset line.
  COMPARED_PARTLY_SHARED_CHEVRONS = 'compared_partly_shared_chevrons',
}

export default class TripLayerId {
  tripIdx: number;
  legIdx: number;
  selected: boolean;
  legPart: LegPart;

  gradeShade?: GradeShade;

  constructor(
    tripIdx: number,
    legIdx: number,
    selected: boolean,
    legPart: LegPart,
    gradeShade?: GradeShade,
  ) {
    this.tripIdx = tripIdx;
    this.legIdx = legIdx;
    this.selected = selected;
    this.legPart = legPart;
    this.gradeShade = gradeShade;
  }

  static selectedLeg(tripIdx: number, legIdx: number): TripLayerId {
    return new TripLayerId(tripIdx, legIdx, true, LegPart.MIDDLE);
  }

  static unselectedLeg(tripIdx: number, legIdx: number): TripLayerId {
    return new TripLayerId(tripIdx, legIdx, false, LegPart.MIDDLE);
  }

  static legCasing(
    tripIdx: number,
    legIdx: number,
    selected: boolean,
  ): TripLayerId {
    return new TripLayerId(tripIdx, legIdx, selected, LegPart.CASING);
  }

  static legContext(tripIdx: number, legIdx: number): TripLayerId {
    return new TripLayerId(tripIdx, legIdx, true, LegPart.CONTEXT);
  }

  static legRiddenStops(tripIdx: number, legIdx: number): TripLayerId {
    return new TripLayerId(tripIdx, legIdx, true, LegPart.RIDDEN_STOPS);
  }

  static legContextStops(tripIdx: number, legIdx: number): TripLayerId {
    return new TripLayerId(tripIdx, legIdx, true, LegPart.CONTEXT_STOPS);
  }

  static legOnOffStops(tripIdx: number, legIdx: number): TripLayerId {
    return new TripLayerId(tripIdx, legIdx, true, LegPart.ON_OFF_STOPS);
  }

  static legSteep(
    tripIdx: number,
    legIdx: number,
    gradeShade: GradeShade,
  ): TripLayerId {
    return new TripLayerId(tripIdx, legIdx, true, LegPart.STEEP, gradeShade);
  }

  static comparedCommon(): TripLayerId {
    return new TripLayerId(0, 0, false, LegPart.COMPARED_COMMON);
  }

  static comparedSolo(tripIdx: number): TripLayerId {
    return new TripLayerId(tripIdx, 0, false, LegPart.COMPARED_SOLO);
  }

  static comparedPartlyShared(tripIdx: number): TripLayerId {
    return new TripLayerId(tripIdx, 0, false, LegPart.COMPARED_PARTLY_SHARED);
  }

  static comparedChevrons(): TripLayerId {
    return new TripLayerId(0, 0, false, LegPart.COMPARED_CHEVRONS);
  }

  static comparedPartlySharedChevrons(tripIdx: number): TripLayerId {
    return new TripLayerId(
      tripIdx,
      0,
      false,
      LegPart.COMPARED_PARTLY_SHARED_CHEVRONS,
    );
  }

  static legStart(tripIdx: number, legIdx: number): TripLayerId {
    // Note: no difference between selected and unselected
    return new TripLayerId(tripIdx, legIdx, true, LegPart.START);
  }

  public toString(): string {
    const selectionState = this.selected ? 'selected' : 'unselected';
    const shade = this.gradeShade ? `_${this.gradeShade}` : '';
    return `trip_${this.tripIdx}_leg_${this.legIdx}_${selectionState}_${this.legPart}${shade}`;
  }
}
