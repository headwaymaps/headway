import {
  CircleLayerSpecification,
  LineLayerSpecification,
  LngLat,
  LngLatBounds,
} from 'maplibre-gl';
import { DistanceUnits, TravelMode } from 'src/utils/models';
import { Ok, Result } from 'src/utils/Result';
import type { TransitQueryParams } from 'src/models/TransitQuery';
import {
  TravelmuxMode,
  TravelmuxClient,
  TravelmuxItinerary,
  TravelmuxLeg,
  TransitAlert,
  TransitVehicleMode,
  travelModeFromTravelmuxMode,
  TravelmuxError,
  TravelmuxErrorCode,
  TripEnd,
  TransitRoute,
} from 'src/services/TravelmuxClient';
import { formatDistance, formatDuration, formatTime } from 'src/utils/format';
import { GradeShade, gradeShade, gradeShadeColor } from 'src/utils/grade';
import { i18n } from 'src/i18n/lang';
import type Place from 'src/models/Place';
import { placeDisplayName } from 'src/i18n/utils';
import type { LegBadge } from 'src/models/TripGroup';
import { Palette } from 'src/utils/palette';
import polyline from '@mapbox/polyline';
import along from '@turf/along';
import { feature } from '@turf/helpers';
import length from '@turf/length';
import lineSliceAlong from '@turf/line-slice-along';
import nearestPointOnLine from '@turf/nearest-point-on-line';

export const BIKE_EMOJI = '🚲';

/// The emoji standing in for a kind of transit vehicle.
export function transitVehicleEmoji(mode: TransitVehicleMode): string {
  switch (mode) {
    case TransitVehicleMode.Rail:
      return '🚆';
    case TransitVehicleMode.Subway:
      return '🚇';
    case TransitVehicleMode.CableCar:
    case TransitVehicleMode.Tram:
      return '🚊';
    case TransitVehicleMode.Funicular:
      return '🚡';
    case TransitVehicleMode.Gondola:
      return '🚠';
    case TransitVehicleMode.Ferry:
      return '⛴️';
    default:
      // BUS, TRANSIT, and anything else OTP might name
      return '🚍';
  }
}

export default class Trip {
  raw: TravelmuxItinerary;
  preferredDistanceUnits: DistanceUnits;
  legs: TripLeg[];

  constructor(raw: TravelmuxItinerary, preferredDistanceUnits: DistanceUnits) {
    this.raw = raw;
    this.preferredDistanceUnits = preferredDistanceUnits;
    this.legs = raw.legs.map(
      (raw: TravelmuxLeg) => new TripLeg(raw, this.mode),
    );
  }

  get durationFormatted(): string {
    return formatDuration(this.raw.durationSeconds, 'shortform');
  }

  get viaRoadsFormatted(): string | null {
    const names = this.raw.legs.flatMap((leg) => {
      return leg.nonTransitLeg?.substantialStreetNames;
    });
    if (names.length == 0) {
      return null;
    }
    return names.join(i18n.global.t('punctuation_list_seperator'));
  }

  /// e.g. "Quieter" - or "Quieter · Faster" where one route is the best answer to several.
  get routePreferencesFormatted(): string | null {
    const preferences = this.raw.routePreferences ?? [];
    if (preferences.length == 0) {
      return null;
    }
    return preferences
      .map((preference) => i18n.global.t(`route_preference_${preference}`))
      .join(i18n.global.t('punctuation_route_preference_seperator'));
  }

  /// "5:13 PM ETA · 3.1 mi". A transit trip's distance says little about it, so it goes without.
  get summaryFormatted(): string {
    const eta = i18n.global.t('trip_eta_$time', {
      time: formatTime(this.endTime),
    });
    return this.mode == TravelMode.Transit
      ? eta
      : `${eta} · ${this.distanceFormatted}`;
  }

  get distanceFormatted(): string {
    return formatDistance(
      this.raw.distanceMeters,
      DistanceUnits.Meters,
      this.preferredDistanceUnits,
    );
  }

  get bounds(): LngLatBounds {
    return new LngLatBounds(this.raw.bounds.min, this.raw.bounds.max);
  }

  get mode(): TravelMode {
    return travelModeFromTravelmuxMode(this.raw.mode);
  }

  get startTime(): Date {
    return new Date(this.raw.startTime);
  }

  get endTime(): Date {
    return new Date(this.raw.endTime);
  }

  get alerts(): TransitAlert[] {
    return this.legs.flatMap((leg) => leg.alerts);
  }

  get hasAlerts(): boolean {
    return this.alerts.length > 0;
  }

  get alertGroups(): TransitAlertGroup[] {
    return groupTransitAlerts(this.alerts);
  }

  /// Whether the change into `legIdx` happens at a transit stop, which the map already marks
  /// with a stop of its own.
  transfersAtStop(legIdx: number): boolean {
    const leg = this.legs[legIdx];
    const previous = this.legs[legIdx - 1];
    return !!leg?.transitLeg || !!previous?.transitLeg;
  }

  /// The patterns this trip's transit legs ride, which is what live vehicles are keyed by.
  get patternCodes(): string[] {
    return this.legs.flatMap((leg) => leg.raw.transitLeg?.patternCode ?? []);
  }

  /// The legs setting off from a stop on the way. OTP only splits a stretch of the same
  /// self-powered mode at a stop.
  get stopLegIndices(): number[] {
    return this.legs.flatMap((leg, idx) => {
      const before = this.legs[idx - 1];
      const atStop =
        before !== undefined &&
        !before.transitLeg &&
        !leg.transitLeg &&
        before.mode === leg.mode;
      return atStop ? [idx] : [];
    });
  }

  get firstTransitLeg(): TripLeg | undefined {
    return this.legs.slice(0, 2).find((leg) => leg.transitLeg);
  }

  /// When the first vehicle leaves - which is what tells apart repeats of one trip.
  get departureTime(): Date {
    return this.legs.find((leg) => leg.transitLeg)?.startTime ?? this.startTime;
  }

  get departureTimeFormatted(): string {
    return formatTime(this.departureTime);
  }
}

/// A route as it's badged on a trip or a vehicle.
export interface RouteBadge {
  label: string;
  /// `#RRGGBB`
  color: string;
  /// `#RRGGBB`, legible on `color`.
  textColor: string;
}

/// Badges a route in the agency's colors, else those of an active trip line.
/// What a step's map callout says, with any route boarded drawn as a pill.
export type StepCallout = (string | LegBadge)[];

export function routeBadge(
  label: string,
  route: TransitRoute | undefined,
): RouteBadge {
  if (route?.color && route.textColor) {
    return {
      label,
      color: `#${route.color}`,
      textColor: `#${route.textColor}`,
    };
  }
  return { label, color: Palette.activeRoute, textColor: '#000000' };
}

/// Agencies often publish several unrelated alerts under one boilerplate header (BART sends
/// everything as "BART.gov Alert"), and a trip can ride the same route twice, so we group by
/// header and drop exact repeats. The details live in each alert's descriptionText.
export function groupTransitAlerts(
  alerts: TransitAlert[],
): TransitAlertGroup[] {
  const groups: TransitAlertGroup[] = [];
  const groupsByHeader: Map<string, TransitAlertGroup> = new Map();

  for (const alert of alerts) {
    let group;
    if (alert.headerText === undefined) {
      // An alert with no header has nothing to group on, so it stands alone.
      group = { headerText: undefined, alerts: [] as TransitAlert[] };
      groups.push(group);
    } else {
      group = groupsByHeader.get(alert.headerText);
      if (!group) {
        group = {
          headerText: alert.headerText,
          alerts: [] as TransitAlert[],
        };
        groupsByHeader.set(alert.headerText, group);
        groups.push(group);
      }
    }

    const isRepeat = group.alerts.some(
      (existing) => existing.descriptionText === alert.descriptionText,
    );
    if (!isRepeat) {
      group.alerts.push(alert);
    }
  }

  return groups;
}

/// Alerts sharing a header, presented as one collapsible row.
export interface TransitAlertGroup {
  headerText?: string;
  alerts: TransitAlert[];
}

/// The whole route behind a transit leg, and how to draw it.
export interface TripLegContextLayer {
  geometry: GeoJSON.LineString;
  paint: LineLayerSpecification['paint'];
}

export interface TripLegSteepLayer {
  shade: GradeShade;
  geometry: GeoJSON.MultiLineString;
  paint: LineLayerSpecification['paint'];
}

export interface TripLegStopsLayer {
  geometry: GeoJSON.MultiPoint;
  paint: CircleLayerSpecification['paint'];
}

export class TripLeg {
  readonly raw: TravelmuxLeg;
  /// The mode of the whole trip this leg is part of.
  readonly tripMode: TravelMode;
  geometry: GeoJSON.LineString;
  /// The whole route this leg rides part of, for transit legs the server has a shape for.
  patternGeometry?: GeoJSON.LineString;
  /// Every ordinary stop on the portion of the route the rider travels, in order.
  riddenStops?: GeoJSON.MultiPoint;
  /// The stops beyond the part the rider is aboard for.
  contextStops?: GeoJSON.MultiPoint;
  /// The stops where the rider boards and alights, drawn onto the route.
  onOffStops?: GeoJSON.MultiPoint;

  constructor(raw: TravelmuxLeg, tripMode: TravelMode) {
    this.raw = raw;
    this.tripMode = tripMode;
    this.geometry = polyline.toGeoJSON(this.raw.geometry, 6);
    const patternGeometry = this.raw.transitLeg?.patternGeometry;
    if (patternGeometry) {
      this.patternGeometry = polyline.toGeoJSON(patternGeometry, 6);
    }
    // Travelmux packs the stops as a polyline too - it encodes a list of coordinates as well as
    // it encodes a shape.
    const riddenStops = this.raw.transitLeg?.riddenStops;
    if (riddenStops) {
      this.riddenStops = {
        type: 'MultiPoint',
        coordinates: polyline.toGeoJSON(riddenStops, 6).coordinates,
      };
    }
    const contextStops = this.raw.transitLeg?.contextStops;
    if (contextStops) {
      this.contextStops = {
        type: 'MultiPoint',
        coordinates: polyline.toGeoJSON(contextStops, 6).coordinates,
      };
    }
    const onOffStops = this.raw.transitLeg?.onOffStops;
    if (onOffStops) {
      this.onOffStops = {
        type: 'MultiPoint',
        coordinates: polyline.toGeoJSON(onOffStops, 6).coordinates,
      };
    }
  }

  get start(): LngLat {
    const lngLat = this.geometry.coordinates[0]!;
    return new LngLat(lngLat[0]!, lngLat[1]!);
  }

  private get lengthMeters(): number {
    return length(feature(this.geometry), { units: 'meters' });
  }

  /// The point `fraction` of the way along the leg, by distance.
  pointAlong(fraction: number): LngLat {
    const meters = fraction * this.lengthMeters;
    const [lng, lat] = along(this.geometry, meters, { units: 'meters' })
      .geometry.coordinates;
    return new LngLat(lng!, lat!);
  }

  /// How far along the leg, as a fraction, its nearest point to `target` is.
  fractionNearest(target: LngLat): number {
    const nearest = nearestPointOnLine(this.geometry, target.toArray(), {
      units: 'meters',
    });
    return nearest.properties.totalDistance / this.lengthMeters;
  }

  get mode(): TravelMode {
    return travelModeFromTravelmuxMode(this.raw.mode);
  }

  get startTime(): Date {
    return new Date(this.raw.startTime);
  }

  get endTime(): Date {
    return new Date(this.raw.endTime);
  }

  get durationSeconds(): number {
    return this.raw.durationSeconds;
  }

  /// How far this leg travels, in meters
  /// Where the traveler stops on the way, in meters along this leg.
  get stopMeters(): number[] {
    return (this.raw.nonTransitLeg?.stops ?? []).map(
      (stop) => stop.distanceMeters,
    );
  }

  get distanceMeters(): number {
    return this.raw.distanceMeters;
  }

  /// Whether this leg is a ride on a transit vehicle, as opposed to walking or cycling to one
  get transitLeg(): boolean {
    return this.raw.transitLeg !== undefined;
  }

  /// Whether this leg's times reflect real-time data, rather than just the schedule
  get realTime(): boolean {
    return this.raw.transitLeg?.realTime ?? false;
  }

  get alerts(): TransitAlert[] {
    return this.raw.transitLeg?.alerts ?? [];
  }

  get alertGroups(): TransitAlertGroup[] {
    return groupTransitAlerts(this.alerts);
  }

  /// How many stops a ride goes before the rider gets off, counting that one.
  get stopsRidden(): number | undefined {
    return this.raw.transitLeg?.stopCount;
  }

  get emoji(): string {
    const vehicleMode = this.raw.transitLeg?.vehicleMode;
    if (vehicleMode) {
      return transitVehicleEmoji(vehicleMode);
    }
    // not a transit leg - the traveler gets there themselves
    switch (this.raw.mode) {
      case TravelmuxMode.Bike:
        return BIKE_EMOJI;
      case TravelmuxMode.Drive:
        return '🚙';
      default:
        return '🚶‍♀️';
    }
  }

  get routeName(): string {
    const route = this.raw.transitLeg?.route;
    return route?.shortName ?? route?.longName ?? '';
  }

  get shortName(): string {
    return `${this.emoji} ${this.routeName}`.trim();
  }

  /// Whole minutes, and never none: a moment's walk still reads as a step.
  get durationMinutes(): number {
    return Math.max(1, Math.round(this.durationSeconds / 60));
  }

  /// The step this leg is, e.g. "Board the [E Line] at Aurora Ave N & N 46th St", with the route
  /// drawn as its pill.
  get stepCallout(): StepCallout {
    const t = i18n.global.t;
    if (!this.transitLeg) {
      const minutes = this.durationMinutes;
      return [
        this.mode == TravelMode.Bike
          ? t('leg_step_$minutes_bike', { minutes }, minutes)
          : t('leg_step_$minutes_walk', { minutes }, minutes),
      ];
    }
    const route = '\uE000';
    const stop = this.sourceName;
    const text = stop
      ? t('leg_step_board_$route_at_$stop', { route, stop })
      : t('leg_step_board_$route', { route });
    const [before, after] = text.split(route);
    const badge: LegBadge = {
      kind: 'ride',
      emoji: this.emoji,
      routes: [this.routeBadge],
    };
    return [before!, badge, after!];
  }

  get routeBadge(): RouteBadge {
    return routeBadge(this.routeName, this.raw.transitLeg?.route);
  }

  /// The name of the stop on the way this leg sets off from: whichever of `vias` is nearest.
  stopName(vias: Place[]): string {
    const nearest = vias.reduce<Place | undefined>(
      (a, b) =>
        a &&
        a.point.distanceTo(this.sourceLngLat) <=
          b.point.distanceTo(this.sourceLngLat)
          ? a
          : b,
      undefined,
    );
    return nearest ? placeDisplayName(nearest) : this.sourceName;
  }

  get sourceName(): string {
    return this.raw.fromPlace.name ?? '';
  }

  get destinationName(): string {
    return this.raw.toPlace.name ?? '';
  }

  get sourceLngLat(): LngLat {
    return new LngLat(...this.raw.fromPlace.location);
  }

  get destinationLngLat(): LngLat {
    return new LngLat(...this.raw.toPlace.location);
  }

  get departureLocationName(): string | undefined {
    return this.raw.fromPlace.name;
  }

  /// The dimmed line for the rest of the route, drawn under an active transit leg. Absent for a
  /// leg the server gave no pattern shape for.
  contextLayer(): TripLegContextLayer | undefined {
    const geometry = this.patternGeometry;
    if (!geometry) {
      return undefined;
    }
    return { geometry, paint: LineStyles.context(this.routeColor) };
  }

  /// Steep stretches of a walking or cycling leg, one layer per shade.
  steepSectionLayers(): TripLegSteepLayer[] {
    const sections = this.raw.nonTransitLeg?.elevation?.steepSections ?? [];
    const byShade = new Map<GradeShade, GeoJSON.Position[][]>();
    for (const section of sections) {
      const shade = gradeShade(section.averageGrade);
      const lines = byShade.get(shade) ?? [];
      lines.push(polyline.toGeoJSON(section.geometry, 6).coordinates);
      byShade.set(shade, lines);
    }
    return [...byShade].map(([shade, coordinates]) => ({
      shade,
      geometry: { type: 'MultiLineString', coordinates },
      paint: this.gradedPaint(LineStyles.gradedActive(gradeShadeColor(shade))),
    }));
  }

  /// Walking or cycling to and from transit is dotted, so it doesn't read as the ride itself.
  get isDotted(): boolean {
    return (
      this.tripMode === TravelMode.Transit &&
      (this.mode === TravelMode.Walk || this.mode === TravelMode.Bike)
    );
  }

  /// The selected line, leaving room for the steep stretches when dotted, since dots drawn over
  /// dots don't line up.
  selectedGeometry(): GeoJSON.LineString | GeoJSON.MultiLineString {
    if (!this.isDotted) {
      return this.geometry;
    }
    const sections = [
      ...(this.raw.nonTransitLeg?.elevation?.steepSections ?? []),
    ].sort((a, b) => a.startMeters - b.startMeters);
    const legMeters = this.lengthMeters;
    const slice = (startMeters: number, endMeters: number) =>
      lineSliceAlong(
        this.geometry,
        Math.min(startMeters, legMeters),
        Math.min(endMeters, legMeters),
        { units: 'meters' },
      ).geometry.coordinates;
    const pieces: GeoJSON.Position[][] = [];
    let from = 0;
    for (const section of sections) {
      pieces.push(slice(from, section.startMeters));
      from = section.endMeters;
    }
    pieces.push(slice(from, legMeters));
    return {
      type: 'MultiLineString',
      coordinates: pieces.filter((piece) => piece.length >= 2),
    };
  }

  private gradedPaint(
    paint: LineLayerSpecification['paint'],
  ): LineLayerSpecification['paint'] {
    return this.isDotted ? LineStyles.dotted(paint) : paint;
  }

  /// A dot at each of the route's stops, so the rider can count what's between a vehicle and
  /// their own stop. Absent for a leg the server gave no stops for.
  riddenStopsLayer(): TripLegStopsLayer | undefined {
    const geometry = this.riddenStops;
    if (!geometry) {
      return undefined;
    }
    return { geometry, paint: CircleStyles.stop(this.routeColor) };
  }

  /// The stops beyond the ridden portion, faded like the line they sit on.
  contextStopsLayer(): TripLegStopsLayer | undefined {
    const geometry = this.contextStops;
    if (!geometry) {
      return undefined;
    }
    return { geometry, paint: CircleStyles.contextStop(this.routeColor) };
  }

  /// The stops where the rider boards and alights, drawn heavier than the ordinary route stops.
  onOffStopsLayer(): TripLegStopsLayer | undefined {
    const geometry = this.onOffStops;
    if (!geometry) {
      return undefined;
    }
    return { geometry, paint: CircleStyles.usedStop(this.routeColor) };
  }

  /// The route's own color, or the active line's where the feed doesn't name one.
  get routeColor(): string {
    const routeColor = this.raw.transitLeg?.route?.color;
    return routeColor ? `#${routeColor}` : LineStyles.active['line-color'];
  }

  paintStyle(active: boolean): LineLayerSpecification['paint'] {
    if (this.mode == TravelMode.Walk || this.mode == TravelMode.Bike) {
      return this.gradedPaint(
        active
          ? LineStyles.gradedActive(Palette.activeRoute)
          : LineStyles.inactive,
      );
    }
    if (active) {
      return LineStyles.activeColored(this.routeColor);
    } else {
      return LineStyles.inactive;
    }
  }

  /// A darker edge under the line, so it stands off the map. Dotted legs have none.
  casingPaintStyle(
    active: boolean,
  ): LineLayerSpecification['paint'] | undefined {
    if (this.isDotted) return undefined;
    return LineStyles.casing(this.paintStyle(active));
  }
}

export enum TripFetchErrorCode {
  Other,
  UnsupportedNonTransitArea,
  UnsupportedTransitArea,
}

export class TripFetchError {
  errorCode: TripFetchErrorCode;
  message: string;
  /// Names of the areas that do have transit, for UnsupportedTransitArea.
  transitAreaNames: string[];
  /// The ends of the trip outside every transit area, for UnsupportedTransitArea.
  uncoveredPlaces: TripEnd[];

  constructor(
    errorCode: TripFetchErrorCode,
    message: string,
    transitAreaNames: string[] = [],
    uncoveredPlaces: TripEnd[] = [],
  ) {
    this.errorCode = errorCode;
    this.message = message;
    this.transitAreaNames = transitAreaNames;
    this.uncoveredPlaces = uncoveredPlaces;
  }

  static fromTravelmux(tError: TravelmuxError): TripFetchError {
    switch (tError.errorCode) {
      case TravelmuxErrorCode.ValhallaUnsupportedArea:
        return new TripFetchError(
          TripFetchErrorCode.UnsupportedNonTransitArea,
          tError.message,
        );
      case TravelmuxErrorCode.TransitUnsupportedArea:
        return new TripFetchError(
          TripFetchErrorCode.UnsupportedTransitArea,
          tError.message,
          (tError.transitAreas ?? []).map((area) => area.name),
          tError.uncoveredPlaces,
        );
      default:
        return new TripFetchError(TripFetchErrorCode.Other, tError.message);
    }
  }
}

/// How long a search is answered with the trips it last found, so the steps of a trip picked from
/// a list are of that same trip, and going back finds the same list. Short enough that the times
/// are still current.
const RECENT_TRIPS_MAX_AGE_MS = 3 * 60 * 1000;

let lastTrips: { search: string; fetchedAt: number; trips: Trip[] } | undefined;

export async function fetchBestTrips(
  from: LngLat,
  vias: LngLat[],
  to: LngLat,
  mode: TravelMode,
  distanceUnits: DistanceUnits,
  params: TransitQueryParams,
): Promise<Result<Trip[], TripFetchError>> {
  const search = JSON.stringify([
    from.toArray(),
    vias.map((via) => via.toArray()),
    to.toArray(),
    mode,
    distanceUnits,
    params.searchTime,
    params.searchDate,
    params.arriveBy,
    params.transitWithBicycle,
  ]);
  if (
    lastTrips?.search == search &&
    Date.now() - lastTrips.fetchedAt < RECENT_TRIPS_MAX_AGE_MS
  ) {
    return Ok(lastTrips.trips);
  }

  const result = await fetchTrips(from, vias, to, mode, distanceUnits, params);
  if (result.ok) {
    lastTrips = { search, fetchedAt: Date.now(), trips: result.value };
  }
  return result;
}

async function fetchTrips(
  from: LngLat,
  vias: LngLat[],
  to: LngLat,
  mode: TravelMode,
  distanceUnits: DistanceUnits,
  { searchTime, searchDate, arriveBy, transitWithBicycle }: TransitQueryParams,
): Promise<Result<Trip[], TripFetchError>> {
  const modes = [mode];
  if (mode == TravelMode.Transit && transitWithBicycle) {
    modes.push(TravelMode.Bike);
  }
  const travelmuxModes = modes.map((m) => {
    switch (m) {
      case TravelMode.Walk:
        return TravelmuxMode.Walk;
      case TravelMode.Bike:
        return TravelmuxMode.Bike;
      case TravelMode.Drive:
        return TravelmuxMode.Drive;
      case TravelMode.Transit:
        return TravelmuxMode.Transit;
    }
  });

  return await TravelmuxClient.fetchPlans(
    from,
    to,
    vias,
    travelmuxModes,
    // Repeat departures of the same trip are collapsed into one row, so ask for enough that
    // several genuinely different trips survive.
    mode == TravelMode.Transit ? 10 : 5,
    distanceUnits,
    searchTime,
    searchDate,
    arriveBy,
  );
}

export const CircleStyles = {
  /// A small hollow dot, reading as a bead on the route's line.
  stop(color: string): CircleLayerSpecification['paint'] {
    return {
      'circle-radius': 3.5,
      'circle-color': '#ffffff',
      'circle-stroke-color': color,
      'circle-stroke-width': 2.5,
    };
  },
  /// The same bead, faded to match the line beyond the ridden portion.
  contextStop(color: string): CircleLayerSpecification['paint'] {
    return {
      ...CircleStyles.stop(color),
      'circle-opacity': 0.45,
      'circle-stroke-opacity': 0.45,
    };
  },
  /// The same bead, enlarged and heavily ringed, for a stop the rider gets on or off at.
  usedStop(color: string): CircleLayerSpecification['paint'] {
    return {
      'circle-radius': 5,
      'circle-color': '#ffffff',
      'circle-stroke-color': color,
      'circle-stroke-width': 5,
    };
  },
};

export const LineStyles = {
  /// Narrower and mostly transparent, so the ridden portion drawn over it reads as the emphasized
  /// part of the same line.
  context(color: string): LineLayerSpecification['paint'] {
    return {
      'line-color': color,
      'line-width': 5,
      'line-opacity': 0.45,
    };
  },
  activeColored(color: string): LineLayerSpecification['paint'] {
    return {
      'line-color': color,
      'line-width': 8,
    };
  },
  active: {
    'line-color': Palette.activeRoute,
    'line-width': 8,
  },
  inactive: {
    'line-color': Palette.inactiveRoute,
    'line-width': 6,
  },
  /// Wider than `line` by 1.5px on each side, in its color 30% of the way to black.
  casing(
    line: LineLayerSpecification['paint'],
  ): LineLayerSpecification['paint'] {
    const color = line!['line-color'] as string;
    const darkened = [1, 3, 5]
      .map((i) =>
        Math.round(parseInt(color.slice(i, i + 2), 16) * 0.7)
          .toString(16)
          .padStart(2, '0'),
      )
      .join('');
    return {
      'line-color': `#${darkened}`,
      'line-width': (line!['line-width'] as number) + 3,
    };
  },
  /// A walking or cycling leg's line, or one of its steep stretches, in `color`.
  gradedActive(color: string): LineLayerSpecification['paint'] {
    return {
      'line-color': color,
      'line-width': 6,
    };
  },
  dotted(
    paint: LineLayerSpecification['paint'],
  ): LineLayerSpecification['paint'] {
    return { ...paint, 'line-dasharray': [0, 1.5] };
  },
};
