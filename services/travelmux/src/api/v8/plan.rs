use actix_web::web::Query;
use actix_web::{get, web, HttpRequest, HttpResponseBuilder};
use chrono::{DateTime, FixedOffset, TimeDelta, Utc};
use geo::algorithm::{BoundingRect, Haversine, Length};
use geo::geometry::{LineString, Point, Rect};
use polyline::decode_polyline;
use polyline::errors::PolylineError;
use reqwest::header::{HeaderName, HeaderValue};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};

use super::comparison::Comparison;
use super::error::{PlanResponseErr, PlanResponseOk, TripEnd};
use super::TravelModes;
use crate::api::{AppState, Router};
use crate::elevation::{ElevationProfile, SteepSection};
use crate::error::ErrorType;
use crate::otp::gtfs_graphql::{self, BikeRoutePreference, PlanDateTime};
use crate::otp::OtpRouter;
use crate::util::format::format_meters;
use crate::util::haversine_segmenter::HaversineSegmenter;
use crate::util::rgb_color::RgbColor;
use crate::util::serde_util::{
    deserialize_comma_separated, deserialize_point_from_lon_lat, deserialize_points_from_lon_lats,
    serialize_line_string_as_polyline6, serialize_optional_line_string_as_polyline6,
    serialize_point_as_lon_lat_pair, serialize_rect_to_lng_lat,
};
use crate::util::{
    bearing_at_end, bearing_at_start, closest_point_on, convert_to_meters, extend_bounds,
    progress_along,
};
use crate::valhalla::valhalla_api;
use crate::valhalla::valhalla_api::{LonLat, ManeuverType};
use crate::valhalla::ValhallaRouter;
use crate::{DistanceUnit, Error, MeasurementSystem, TravelMode};
use futures::future::join_all;

#[derive(Debug, Deserialize, Clone, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct PlanQuery {
    #[serde(deserialize_with = "deserialize_point_from_lon_lat")]
    to_place: Point,

    #[serde(deserialize_with = "deserialize_point_from_lon_lat")]
    from_place: Point,

    /// Places the trip must pass through on its way, in order, as `lon,lat;lon,lat`.
    #[serde(default, deserialize_with = "deserialize_points_from_lon_lats")]
    via_places: Vec<Point>,

    num_itineraries: u32,

    mode: TravelModes,

    /// Which units the *prose* of an instruction is written in ("Continue for 2 miles.").
    ///
    /// Every numeric distance in the response is in meters regardless.
    preferred_distance_units: Option<DistanceUnit>,

    /// Desired departure (or arrival, if `arrive_by`) time. Either an RFC 3339 instant like
    /// "2024-06-13T14:30:00-07:00", or a wall clock time like "2024-06-13T14:30", which is
    /// interpreted in the timezone of the graph serving the trip.
    ///
    /// Only meaningful for transit trips. Defaults to now when omitted.
    date_time: Option<PlanDateTime>,

    /// When true, `date_time` describes the desired arrival time rather than departure time.
    #[serde(default)]
    arrive_by: bool,

    /// The ids of the routers to plan with, like `otp-headway,valhalla-master`, rather than the
    /// first that suits the trip.
    #[serde(default, deserialize_with = "deserialize_comma_separated")]
    router_ids: Vec<String>,
}

impl PlanQuery {
    /// The units to write instruction prose in.
    fn instruction_units(&self) -> DistanceUnit {
        self.preferred_distance_units
            .unwrap_or(DistanceUnit::Kilometers)
    }
}

impl<'a> From<(&'a PlanQuery, Option<chrono_tz::Tz>)> for gtfs_graphql::PlanParams<'a> {
    /// The timezone isn't part of the client's query - it comes from the OTP graph serving the
    /// trip - but a local `date_time` is interpreted in it, so it's paired with the query here
    /// rather than left for the caller to remember.
    fn from((query, timezone): (&'a PlanQuery, Option<chrono_tz::Tz>)) -> Self {
        Self {
            from: query.from_place,
            to: query.to_place,
            via: &query.via_places,
            modes: query.mode.as_slice(),
            num_itineraries: query.num_itineraries,
            date_time: query.date_time,
            arrive_by: query.arrive_by,
            timezone,
            bike_route_preference: None,
        }
    }
}

#[derive(Debug, Serialize, Clone, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Itinerary {
    pub(crate) mode: TravelMode,

    /// RFC 3339, in the timezone of the graph that planned the trip
    pub(crate) start_time: DateTime<FixedOffset>,
    /// RFC 3339, in the timezone of the graph that planned the trip
    pub(crate) end_time: DateTime<FixedOffset>,

    pub(crate) duration_seconds: f64,
    pub(crate) distance_meters: f64,

    #[serde(serialize_with = "serialize_rect_to_lng_lat")]
    bounds: Rect,

    pub(crate) legs: Vec<Leg>,

    /// Equal for itineraries that ride between the same stops in the same order, whatever the
    /// line or departure time - Seattle's 1 Line and 2 Line, say. Opaque. Absent from an itinerary
    /// with no transit leg, like an all-walking one a transit search returns.
    #[serde(skip_serializing_if = "Option::is_none")]
    trip_key: Option<String>,

    /// Which cycling objectives this route is the best answer to. Empty for every other mode.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub(crate) route_preferences: Vec<BikeRoutePreference>,

    pub(crate) router_id: String,
}

impl Itinerary {
    /// None without a transit leg. A transit leg is keyed by where it boards and alights; a walking
    /// or cycling leg by its mode alone, so biking to the station isn't merged with walking there.
    fn trip_key(legs: &[Leg]) -> Option<String> {
        if !legs
            .iter()
            .any(|leg| matches!(leg.mode_leg, ModeLeg::Transit(_)))
        {
            return None;
        }
        let key = legs
            .iter()
            .map(|leg| match &leg.mode_leg {
                ModeLeg::Transit(_) => {
                    let stop =
                        |place: &Place| format!("{},{}", place.location.x(), place.location.y());
                    format!("{}>{}", stop(&leg.from_place), stop(&leg.to_place))
                }
                ModeLeg::NonTransit(_) => format!("{:?}", leg.mode),
            })
            .collect::<Vec<_>>()
            .join("|");
        Some(key)
    }

    pub fn combined_geometry(&self) -> LineString {
        let mut combined_geometry = LineString::new(vec![]);
        for leg in &self.legs {
            combined_geometry.0.extend(&leg.geometry.0);
        }
        combined_geometry
    }

    /// Valhalla has no notion of a departure time - it plans a trip of a given *length*, so we
    /// treat it as leaving now.
    pub fn from_valhalla(router_id: &str, valhalla: &valhalla_api::Trip, mode: TravelMode) -> Self {
        let bounds = Rect::new(
            geo::coord!(x: valhalla.summary.min_lon, y: valhalla.summary.min_lat),
            geo::coord!(x: valhalla.summary.max_lon, y: valhalla.summary.max_lat),
        );

        debug_assert!(
            valhalla.locations.len() == valhalla.legs.len() + 1,
            "assuming each leg has a start and end location"
        );

        let itinerary_start_time = Utc::now().fixed_offset();
        // Valhalla breaks the trip at each stop on the way; it's one ride, like OTP's.
        let legs = vec![Leg::from_valhalla(
            &valhalla.legs,
            mode,
            itinerary_start_time,
            *valhalla.locations.first().expect("a start"),
            *valhalla.locations.last().expect("an end"),
            valhalla.units,
        )];

        Self {
            mode,
            trip_key: None,
            start_time: itinerary_start_time,
            end_time: itinerary_start_time + seconds(valhalla.summary.time),
            duration_seconds: valhalla.summary.time,
            distance_meters: convert_to_meters(valhalla.summary.length, valhalla.units),
            bounds,
            legs,
            route_preferences: vec![],
            router_id: router_id.to_string(),
        }
    }

    pub fn from_otp(
        router_id: &str,
        itinerary: gtfs_graphql::Itinerary,
        mode: TravelMode,
        instruction_units: DistanceUnit,
    ) -> crate::Result<Self> {
        let duration_seconds = itinerary.duration.unwrap_or(0).max(0) as f64;
        let otp_legs: Vec<gtfs_graphql::Leg> = itinerary.legs.into_iter().flatten().collect();
        let last_leg_idx = otp_legs.len().saturating_sub(1);
        let legs: Vec<Leg> = otp_legs
            .into_iter()
            .enumerate()
            .map(|(idx, leg)| Leg::from_otp(leg, idx == last_leg_idx, instruction_units))
            .collect::<std::result::Result<_, _>>()
            .map_err(|e: PolylineError| Error::server(format!("failed to parse legs: {e}")))?;

        let mut legs_iter = legs.iter();
        let Some(first_leg) = legs_iter.next() else {
            return Err(Error::server("itinerary had no legs"));
        };
        let Some(mut itinerary_bounds) = first_leg.bounding_rect() else {
            return Err(Error::server("first leg has no bounding_rect"));
        };
        for leg in legs_iter {
            let Some(leg_bounds) = leg.bounding_rect() else {
                return Err(Error::server("leg has no bounding_rect"));
            };
            extend_bounds(&mut itinerary_bounds, &leg_bounds);
        }

        Ok(Self {
            mode,
            trip_key: Self::trip_key(&legs),
            // OTP reports the itinerary's own start/end, but it's optional in the schema - the
            // legs, which aren't, say the same thing.
            start_time: itinerary.start.unwrap_or(first_leg.start_time),
            end_time: itinerary
                .end
                .unwrap_or_else(|| legs.last().expect("checked above").end_time),
            duration_seconds,
            distance_meters: legs.iter().map(|leg| leg.distance_meters).sum(),
            bounds: itinerary_bounds,
            legs,
            route_preferences: vec![],
            router_id: router_id.to_string(),
        })
    }
}

#[derive(Debug, Serialize, Clone, PartialEq)]
#[serde(rename_all = "camelCase")]
struct Place {
    /// `[lon, lat]`.
    #[serde(serialize_with = "serialize_point_as_lon_lat_pair")]
    location: Point,
    /// Transit stops have names. Places the user picked usually don't.
    name: Option<String>,
}

impl From<&gtfs_graphql::Place> for Place {
    fn from(value: &gtfs_graphql::Place) -> Self {
        Self {
            location: Point::new(value.lon, value.lat),
            name: value.name.clone(),
        }
    }
}

impl From<valhalla_api::LonLat> for Place {
    fn from(value: LonLat) -> Self {
        Self {
            location: value.into(),
            name: None,
        }
    }
}

#[derive(Debug, Serialize, Clone, PartialEq)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Leg {
    /// encoded polyline. 1e-6 scale, (lat, lon)
    #[serde(serialize_with = "serialize_line_string_as_polyline6")]
    geometry: LineString,

    /// Which mode is this leg of the journey?
    pub(crate) mode: TravelMode,

    #[serde(flatten)]
    pub(crate) mode_leg: ModeLeg,

    /// Beginning of the leg
    from_place: Place,

    /// End of the leg
    to_place: Place,

    /// RFC 3339. Includes any real-time delay we know about.
    pub(crate) start_time: DateTime<FixedOffset>,

    /// RFC 3339. Includes any real-time delay we know about.
    pub(crate) end_time: DateTime<FixedOffset>,

    pub(crate) distance_meters: f64,

    pub(crate) duration_seconds: f64,
}

#[derive(Debug, Serialize, Clone, PartialEq)]
#[serde(rename_all = "camelCase")]
pub(crate) enum ModeLeg {
    #[serde(rename = "transitLeg")]
    Transit(Box<TransitLeg>),

    #[serde(rename = "nonTransitLeg")]
    NonTransit(Box<NonTransitLeg>),
}

/// A line through `coords`, or nothing to draw when there are none.
fn line_of(coords: Vec<geo::Coord>) -> Option<LineString> {
    (!coords.is_empty()).then(|| LineString::new(coords))
}

/// A pattern's stops, split at the ends of the portion the rider is aboard for.
#[derive(Default)]
struct SplitStops {
    ridden: Option<LineString>,
    context: Option<LineString>,
}

/// A ride on a transit vehicle.
#[derive(Debug, Serialize, Clone, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TransitLeg {
    /// What kind of vehicle this is a ride on, e.g. `BUS` or `TRAM`, as OTP names it.
    ///
    /// The leg's `mode` is always `TRANSIT`; this is the detail behind it.
    vehicle_mode: Option<gtfs_graphql::Mode>,

    route: Option<Route>,

    /// The operator of the service, e.g. "Metro Transit"
    agency_name: Option<String>,

    /// What the vehicle displays at the boarding stop, e.g. "Downtown Seattle Via 35th Ave SW"
    headsign: Option<String>,

    /// Whether the leg's times reflect real-time data, rather than just the schedule.
    real_time: bool,

    /// The pattern this ride follows, which is what `/v8/vehicle_positions` is keyed by.
    ///
    /// Only good for the life of this plan - OTP renumbers patterns whenever the transit data is
    /// rebuilt.
    pattern_code: Option<String>,

    /// The whole shape the pattern runs, as an encoded polyline. The leg's own geometry is the
    /// slice of this the rider is aboard for.
    #[serde(
        serialize_with = "serialize_optional_line_string_as_polyline6",
        skip_serializing_if = "Option::is_none"
    )]
    pattern_geometry: Option<LineString>,

    /// Every ordinary stop on the portion of the pattern the rider travels, in order.
    #[serde(
        serialize_with = "serialize_optional_line_string_as_polyline6",
        skip_serializing_if = "Option::is_none"
    )]
    ridden_stops: Option<LineString>,
    /// How many stops the ride goes before the rider gets off, counting that one.
    #[serde(skip_serializing_if = "Option::is_none")]
    stop_count: Option<usize>,

    /// The pattern's stops beyond the ridden portion, which the map draws faded like the line
    /// under them.
    #[serde(
        serialize_with = "serialize_optional_line_string_as_polyline6",
        skip_serializing_if = "Option::is_none"
    )]
    context_stops: Option<LineString>,

    /// Where the rider boards and alights, on the pattern's shape.
    #[serde(
        serialize_with = "serialize_optional_line_string_as_polyline6",
        skip_serializing_if = "Option::is_none"
    )]
    on_off_stops: Option<LineString>,

    alerts: Vec<Alert>,
}

impl TransitLeg {
    /// Decodes a pattern's shape when OTP provides a decodable one.
    fn shape_of(pattern: &gtfs_graphql::Pattern) -> Option<LineString> {
        let encoded = pattern.pattern_geometry.as_ref()?.points.as_deref()?;
        decode_polyline(encoded, Leg::OTP_GEOMETRY_PRECISION)
            .inspect_err(|e| log::warn!("undecodable shape for pattern {}: {e}", pattern.code))
            .ok()
    }

    /// A pattern's stops, split at the ends of the ridden portion and drawn onto the shape rather
    /// than where the feed puts them: a stop sits at the kerb, and a dot a few metres off the line
    /// it belongs to reads as a mistake.
    fn stops_of(
        pattern: &gtfs_graphql::Pattern,
        shape: &LineString,
        ridden: &LineString,
    ) -> SplitStops {
        let Some(stops) = pattern.stops.as_ref() else {
            return SplitStops::default();
        };
        let [Some(boarded), Some(alighted)] = ridden
            .points()
            .map(|point| progress_along(shape, point))
            .collect::<Vec<_>>()[..]
        else {
            return SplitStops::default();
        };

        let (mut ridden, mut context) = (vec![], vec![]);
        for stop in stops {
            let Some(stop) = stop.lon.zip(stop.lat).map(|(x, y)| Point::new(x, y)) else {
                continue;
            };
            let on_shape = closest_point_on(shape, stop).unwrap_or(stop);
            let Some(progress) = progress_along(shape, on_shape) else {
                continue;
            };
            if (boarded..=alighted).contains(&progress) {
                ridden.push(on_shape.into());
            } else {
                context.push(on_shape.into());
            }
        }
        SplitStops {
            ridden: line_of(ridden),
            context: line_of(context),
        }
    }

    /// Where the rider boards and alights, on the shape for the same reason.
    fn on_off_stops_of(leg: &gtfs_graphql::Leg, shape: &LineString) -> LineString {
        LineString::new(
            [&leg.from, &leg.to]
                .into_iter()
                .map(|place| {
                    let stop = Point::new(place.lon, place.lat);
                    closest_point_on(shape, stop).unwrap_or(stop).into()
                })
                .collect(),
        )
    }
}

impl From<&gtfs_graphql::Leg> for TransitLeg {
    fn from(leg: &gtfs_graphql::Leg) -> Self {
        let pattern = leg.trip.as_ref().and_then(|trip| trip.pattern.as_ref());
        let shape = pattern.and_then(TransitLeg::shape_of);
        let on_off_stops = shape
            .as_ref()
            .map(|shape| TransitLeg::on_off_stops_of(leg, shape));
        let stops = match (pattern, shape.as_ref(), on_off_stops.as_ref()) {
            (Some(pattern), Some(shape), Some(ridden)) => {
                TransitLeg::stops_of(pattern, shape, ridden)
            }
            _ => SplitStops::default(),
        };
        Self {
            vehicle_mode: leg.mode.clone(),
            route: leg.route.as_ref().map(Route::from),
            agency_name: leg.agency.as_ref().map(|agency| agency.name.clone()),
            headsign: leg.headsign.clone(),
            real_time: leg
                .trip_on_service_date
                .as_ref()
                .and_then(|trip| trip.real_time_trip_state.as_ref())
                .is_some_and(|state| state.updated),
            pattern_code: pattern.map(|pattern| pattern.code.clone()),
            pattern_geometry: shape.clone(),
            stop_count: stops
                .ridden
                .as_ref()
                .map(|stops| stops.0.len().saturating_sub(1)),
            ridden_stops: stops.ridden,
            context_stops: stops.context,
            on_off_stops,
            alerts: leg
                .alerts
                .iter()
                .flatten()
                .flatten()
                .map(Alert::from)
                .collect(),
        }
    }
}

#[derive(Debug, Serialize, Clone, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Route {
    /// e.g. "40"
    pub(crate) short_name: Option<String>,
    /// e.g. "Downtown - Ballard"
    pub(crate) long_name: Option<String>,
    /// The short name where there's little room, as riders say it: "D" for "Metro D Line".
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) compact_name: Option<String>,
    pub(crate) color: Option<RgbColor>,
    /// Legible on `color`: the agency's, else black or white, whichever reads better. Present
    /// whenever `color` is.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) text_color: Option<RgbColor>,
}

impl Route {
    /// From OTP's hex strings, dropping a color that doesn't parse.
    pub(crate) fn new(
        short_name: Option<String>,
        long_name: Option<String>,
        color: Option<&str>,
        text_color: Option<&str>,
    ) -> Self {
        let color = color.and_then(RgbColor::parse);
        // Only the agency's pairing: its text color was picked against its own route color.
        let text_color = color.map(|color| {
            text_color
                .and_then(RgbColor::parse)
                .unwrap_or_else(|| color.readable_text_color())
        });
        Self {
            compact_name: short_name.as_deref().map(Self::compact_name),
            short_name,
            long_name,
            color,
            text_color,
        }
    }

    /// "1" for Seattle's "1 Line", "D" for LA's "Metro D Line".
    fn compact_name(short_name: &str) -> String {
        let name = short_name.strip_suffix(" Line").unwrap_or(short_name);
        name.strip_prefix("Metro ").unwrap_or(name).to_owned()
    }
}

impl From<&gtfs_graphql::Route> for Route {
    fn from(route: &gtfs_graphql::Route) -> Self {
        Self::new(
            route.short_name.clone(),
            route.long_name.clone(),
            route.color.as_deref(),
            route.text_color.as_deref(),
        )
    }
}

/// A service alert affecting a transit leg - a detour, an elevator outage, a cancelation.
#[derive(Debug, Serialize, Clone, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Alert {
    header_text: Option<String>,
    description_text: String,
    url: Option<String>,
    /// RFC 3339, UTC
    #[serde(skip_serializing_if = "Option::is_none")]
    effective_start: Option<DateTime<Utc>>,
    /// RFC 3339, UTC
    #[serde(skip_serializing_if = "Option::is_none")]
    effective_end: Option<DateTime<Utc>>,
}

impl From<&gtfs_graphql::Alert> for Alert {
    fn from(alert: &gtfs_graphql::Alert) -> Self {
        Self {
            header_text: alert.alert_header_text.clone(),
            description_text: alert.alert_description_text.clone(),
            url: alert.alert_url.clone(),
            effective_start: alert
                .effective_start()
                .map(|start| start.with_timezone(&Utc)),
            effective_end: alert.effective_end().map(|end| end.with_timezone(&Utc)),
        }
    }
}

#[derive(Debug, Serialize, Clone, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct NonTransitLeg {
    pub(crate) maneuvers: Vec<Maneuver>,

    /// The substantial road names along the route
    pub(crate) substantial_street_names: Vec<String>,

    /// Only for walking and cycling.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(crate) elevation: Option<LegElevation>,

    /// Where the traveler stops on the way, in order.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub(crate) stops: Vec<LegStop>,
}

/// A stop on the way, measured from the start of its leg.
#[derive(Debug, Serialize, Clone, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct LegStop {
    distance_meters: f64,
    duration_seconds: f64,
}

impl NonTransitLeg {
    fn new(maneuvers: Vec<Maneuver>, elevation: Option<LegElevation>) -> Self {
        let mut stops = vec![];
        let (mut distance_meters, mut duration_seconds) = (0.0, 0.0);
        for (i, maneuver) in maneuvers.iter().enumerate() {
            if maneuver.r#type.is_arrival() && i + 1 < maneuvers.len() {
                stops.push(LegStop {
                    distance_meters,
                    duration_seconds,
                });
            }
            distance_meters += maneuver.distance_meters;
            duration_seconds += maneuver.duration_seconds;
        }

        let mut street_distances = HashMap::new();
        for maneuver in &maneuvers {
            if let Some(street_names) = &maneuver.street_names {
                for street_name in street_names {
                    *street_distances.entry(street_name).or_insert(0.0) += maneuver.distance_meters;
                }
            }
        }
        let mut scores: Vec<_> = street_distances.into_iter().collect();
        scores.sort_by(|(_, a), (_, b)| b.partial_cmp(a).unwrap_or(std::cmp::Ordering::Equal));

        let limit = 3;
        // Don't include tiny segments in the description of the route
        let mut inclusion_threshold = None;

        let substantial_street_names = scores
            .into_iter()
            .take(limit)
            .flat_map(|(street_name, distance)| {
                let Some(inclusion_threshold) = inclusion_threshold else {
                    // don't consider streets that are much smaller than this one
                    inclusion_threshold = Some(distance * 0.5);
                    return Some(street_name.clone());
                };
                if distance > inclusion_threshold {
                    Some(street_name.clone())
                } else {
                    None
                }
            })
            .collect();

        Self {
            maneuvers,
            substantial_street_names,
            elevation,
            stops,
        }
    }
}

/// How hilly a walking or cycling leg is, in meters along the leg's geometry.
#[derive(Debug, Serialize, Clone, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct LegElevation {
    /// `[meters along the leg, meters above sea level]`, smoothed the same way the grades are.
    profile: Vec<[f64; 2]>,
    total_climb_meters: f64,
    total_fall_meters: f64,
    steep_sections: Vec<SteepSectionResponse>,
}

#[derive(Debug, Serialize, Clone, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SteepSectionResponse {
    start_meters: f64,
    end_meters: f64,
    /// Rise over run: positive climbs, negative descends.
    average_grade: f64,
    max_grade: f64,
    /// The street the section is mostly on.
    street_name: Option<String>,
    /// encoded polyline. 1e-6 scale, (lat, lon), at least two points
    #[serde(serialize_with = "serialize_line_string_as_polyline6")]
    geometry: LineString,
    /// One of the leg's steepest few climbs, worth labeling.
    annotated: bool,
}

impl LegElevation {
    const MAX_ANNOTATED_CLIMBS: usize = 3;
    /// Keeps labels from crowding each other.
    const MIN_ANNOTATED_CLIMB_SPACING_METERS: f64 = 100.0;

    fn new(profile: ElevationProfile, leg_geometry: &LineString, maneuvers: &[Maneuver]) -> Self {
        let (total_climb_meters, total_fall_meters) = profile.climb_and_fall();
        // The profile is measured along the maneuvers, which can disagree with the geometry's length.
        let otp_meters: f64 = maneuvers
            .iter()
            .map(|maneuver| maneuver.distance_meters)
            .sum();
        let to_geometry_meters = Haversine.length(leg_geometry) / otp_meters;
        let mut segmenter = HaversineSegmenter::new(leg_geometry.clone());
        let mut segmented_to = 0.0;
        let mut steep_sections: Vec<SteepSectionResponse> = profile
            .steep_sections()
            .into_iter()
            .filter(SteepSection::is_worth_marking)
            .filter_map(|section| {
                let start_meters = section.start_meters * to_geometry_meters;
                let end_meters = section.end_meters * to_geometry_meters;
                segmenter.next_segment(start_meters - segmented_to);
                segmented_to = end_meters;
                let geometry = segmenter
                    .next_segment(end_meters - start_meters)
                    .filter(|geometry| geometry.0.len() >= 2)?;
                Some(SteepSectionResponse {
                    street_name: Self::street_name(&section, maneuvers),
                    start_meters,
                    end_meters,
                    average_grade: section.average_grade,
                    max_grade: section.max_grade,
                    geometry,
                    annotated: false,
                })
            })
            .collect();
        Self::annotate_steepest_climbs(&mut steep_sections);
        Self {
            profile: profile
                .smoothed_points()
                .map(|(distance, elevation)| {
                    [
                        distance * to_geometry_meters,
                        (elevation * 10.0).round() / 10.0,
                    ]
                })
                .collect(),
            total_climb_meters,
            total_fall_meters,
            steep_sections,
        }
    }

    /// Marks the steepest few climbs that are spread out enough for their labels not to crowd.
    fn annotate_steepest_climbs(sections: &mut [SteepSectionResponse]) {
        let mut steepest_first: Vec<usize> = (0..sections.len())
            .filter(|&idx| sections[idx].average_grade > 0.0)
            .collect();
        steepest_first.sort_by(|&a, &b| {
            sections[b]
                .average_grade
                .total_cmp(&sections[a].average_grade)
        });
        let mut annotated: Vec<usize> = vec![];
        for idx in steepest_first {
            if annotated.len() == Self::MAX_ANNOTATED_CLIMBS {
                break;
            }
            let section = &sections[idx];
            let is_spaced_out = annotated.iter().all(|&other| {
                let other = &sections[other];
                (section.start_meters - other.end_meters)
                    .max(other.start_meters - section.end_meters)
                    >= Self::MIN_ANNOTATED_CLIMB_SPACING_METERS
            });
            if is_spaced_out {
                annotated.push(idx);
            }
        }
        for idx in annotated {
            sections[idx].annotated = true;
        }
    }

    /// The named street that overlaps `section` the most.
    fn street_name(section: &SteepSection, maneuvers: &[Maneuver]) -> Option<String> {
        let mut maneuver_start = 0.0;
        let mut best: Option<(f64, &String)> = None;
        for maneuver in maneuvers {
            let maneuver_end = maneuver_start + maneuver.distance_meters;
            let overlap =
                maneuver_end.min(section.end_meters) - maneuver_start.max(section.start_meters);
            if let Some(name) = maneuver
                .street_names
                .as_ref()
                .and_then(|names| names.first())
            {
                if overlap > 0.0 && best.is_none_or(|(best_overlap, _)| overlap > best_overlap) {
                    best = Some((overlap, name));
                }
            }
            maneuver_start = maneuver_end;
        }
        best.map(|(_, name)| name.clone())
    }
}

/// One action a traveler takes, from OTP or Valhalla.
#[derive(Debug, Serialize, Clone, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Maneuver {
    pub instruction: Option<String>,
    #[serde(skip_serializing)]
    pub geometry: LineString,
    pub distance_meters: f64,
    pub street_names: Option<Vec<String>>,
    #[serde(skip_serializing)]
    pub duration_seconds: f64,
    pub r#type: ManeuverType,
    pub verbal_post_transition_instruction: Option<String>,
    /// Spoken just before the maneuver, e.g. "Turn left onto Main Street."
    #[serde(skip_serializing)]
    pub verbal_pre_transition_instruction: Option<String>,
    /// Spoken well ahead of the maneuver, after the distance to it.
    #[serde(skip_serializing)]
    pub verbal_transition_alert_instruction: Option<String>,
    #[serde(skip_serializing)]
    pub measurement_system: MeasurementSystem,
    /// `[lon, lat]`.
    #[serde(serialize_with = "serialize_point_as_lon_lat_pair")]
    pub start_point: Point,
    pub bearing_before: u16,
    pub bearing_after: u16,
}

impl Maneuver {
    /// Arriving at `at`, after `before`.
    fn arrival(
        instruction: &str,
        at: Point,
        before: &[Maneuver],
        measurement_system: MeasurementSystem,
    ) -> Self {
        let bearing = before
            .last()
            .and_then(|maneuver| bearing_at_end(&maneuver.geometry))
            .unwrap_or(0);
        Self {
            instruction: Some(instruction.to_string()),
            distance_meters: 0.0,
            street_names: None,
            duration_seconds: 0.0,
            r#type: ManeuverType::Destination,
            verbal_post_transition_instruction: None,
            verbal_pre_transition_instruction: Some(instruction.to_string()),
            verbal_transition_alert_instruction: Some(instruction.to_string()),
            measurement_system,
            start_point: at,
            geometry: LineString::new(vec![at.into()]),
            bearing_before: bearing,
            bearing_after: bearing,
        }
    }

    fn from_valhalla(
        valhalla: valhalla_api::Maneuver,
        leg_geometry: &LineString,
        prev_maneuver_geometry: Option<&LineString>,
        units: DistanceUnit,
    ) -> Self {
        let coords = leg_geometry.0
            [valhalla.begin_shape_index as usize..=valhalla.end_shape_index as usize]
            .to_owned();
        let geometry = LineString::from(coords);

        let bearing_after = bearing_at_start(&geometry).unwrap_or(0);
        let bearing_before = prev_maneuver_geometry
            .and_then(bearing_at_end)
            .unwrap_or(bearing_after);

        Self {
            instruction: Some(valhalla.instruction),
            street_names: valhalla.street_names,
            duration_seconds: valhalla.time,
            r#type: valhalla.r#type,
            start_point: Point(leg_geometry[valhalla.begin_shape_index as usize]),
            verbal_post_transition_instruction: valhalla.verbal_post_transition_instruction,
            verbal_pre_transition_instruction: valhalla.verbal_pre_transition_instruction,
            verbal_transition_alert_instruction: valhalla.verbal_transition_alert_instruction,
            measurement_system: units.measurement_system(),
            distance_meters: convert_to_meters(valhalla.length, units),
            bearing_before,
            bearing_after,
            geometry,
        }
    }

    fn from_otp(
        otp: &gtfs_graphql::Step,
        geometry: LineString,
        prev_geometry: Option<&LineString>,
        leg: &gtfs_graphql::Leg,
        instruction_units: DistanceUnit,
    ) -> Self {
        let relative_direction = otp
            .relative_direction
            .unwrap_or(gtfs_graphql::RelativeDirection::Continue);
        let street_name = otp.street_name.clone().unwrap_or_default();
        let has_generated_name = otp.bogus_name.unwrap_or(false);
        let distance_meters = otp.distance.unwrap_or(0.0);

        // OTP names unnamed ways by their kind, e.g. "sidewalk".
        let spoken_street_name = if has_generated_name {
            format!("the {street_name}")
        } else {
            street_name.clone()
        };
        let instruction = maneuver_instruction(
            leg.mode.as_ref(),
            relative_direction,
            otp.absolute_direction,
            &spoken_street_name,
        );

        let verbal_post_transition_instruction =
            build_verbal_post_transition_instruction(distance_meters, instruction_units);

        let street_names = if has_generated_name {
            None
        } else {
            Some(vec![street_name])
        };
        let bearing_after = bearing_at_start(&geometry).unwrap_or(0);
        let bearing_before = prev_geometry
            .and_then(bearing_at_end)
            .unwrap_or(bearing_after);

        // OTP times its legs but not the individual steps within them, so apportion the leg's
        // duration by how far each step goes.
        let leg_distance = leg.distance.unwrap_or(0.0);
        let duration_seconds = if leg_distance > 0.0 {
            distance_meters / leg_distance * leg_duration_seconds(leg)
        } else {
            0.0
        };

        Self {
            verbal_pre_transition_instruction: instruction.clone(),
            verbal_transition_alert_instruction: instruction.clone(),
            measurement_system: instruction_units.measurement_system(),
            instruction,
            r#type: relative_direction.into(),
            street_names,
            verbal_post_transition_instruction,
            distance_meters,
            duration_seconds,
            start_point: Point::new(otp.lon.unwrap_or(0.0), otp.lat.unwrap_or(0.0)),
            bearing_before,
            bearing_after,
            geometry,
        }
    }
}

/// The duration of a leg, in seconds. OTP reports it directly, but it's nullable, in which case
/// the leg's own start and end times say the same thing.
fn leg_duration_seconds(leg: &gtfs_graphql::Leg) -> f64 {
    leg.duration.unwrap_or_else(|| {
        let elapsed = leg.end.best_estimate() - leg.start.best_estimate();
        elapsed.num_milliseconds() as f64 / 1000.0
    })
}

fn seconds(seconds: f64) -> TimeDelta {
    TimeDelta::milliseconds((seconds * 1000.0) as i64)
}

/// Returns the natural language description of the maneuver.
// We could do so much better. Look at Valhalla's Odin.
//
// e.g. take context of previous maneuver. "Bear right to stay on Main Street"
// TODO: localize
fn maneuver_instruction(
    mode: Option<&gtfs_graphql::Mode>,
    maneuver_type: gtfs_graphql::RelativeDirection,
    absolute_direction: Option<gtfs_graphql::AbsoluteDirection>,
    street_name: &str,
) -> Option<String> {
    use gtfs_graphql::{AbsoluteDirection, Mode, RelativeDirection};
    match maneuver_type {
        RelativeDirection::Depart => {
            if let Some(absolute_direction) = absolute_direction {
                let direction = match absolute_direction {
                    AbsoluteDirection::North => "north",
                    AbsoluteDirection::Northeast => "northeast",
                    AbsoluteDirection::East => "east",
                    AbsoluteDirection::Southeast => "southeast",
                    AbsoluteDirection::South => "south",
                    AbsoluteDirection::Southwest => "southwest",
                    AbsoluteDirection::West => "west",
                    AbsoluteDirection::Northwest => "northwest",
                };
                let mode = match mode {
                    Some(Mode::Walk) => "Walk",
                    Some(Mode::Bicycle) => "Bike",
                    Some(Mode::Car) => "Drive",
                    _ => "Transit",
                };
                Some(format!("{mode} {direction} on {street_name}."))
            } else {
                Some("Depart.".to_string())
            }
        }
        RelativeDirection::HardLeft => Some(format!("Turn sharp left onto {street_name}.")),
        RelativeDirection::Left => Some(format!("Turn left onto {street_name}.")),
        RelativeDirection::SlightlyLeft => Some(format!("Turn slightly left onto {street_name}.")),
        RelativeDirection::Continue => Some(format!("Continue onto {street_name}.")),
        RelativeDirection::SlightlyRight => {
            Some(format!("Turn slightly right onto {street_name}."))
        }
        RelativeDirection::Right => Some(format!("Turn right onto {street_name}.")),
        RelativeDirection::HardRight => Some(format!("Turn sharp right onto {street_name}.")),
        RelativeDirection::CircleClockwise | RelativeDirection::CircleCounterclockwise => {
            Some("Enter the roundabout.".to_string())
        }
        RelativeDirection::Elevator => Some("Enter the elevator.".to_string()),
        RelativeDirection::UturnLeft | RelativeDirection::UturnRight => {
            Some("Make a U-turn.".to_string())
        }
        // These only occur on transit legs (station entrances/exits, signage), for which we don't
        // render turn-by-turn maneuvers, so a generic instruction is fine.
        RelativeDirection::EnterStation
        | RelativeDirection::ExitStation
        | RelativeDirection::FollowSigns => Some("Continue.".to_string()),
    }
}

fn build_verbal_post_transition_instruction(
    distance_meters: f64,
    instruction_units: DistanceUnit,
) -> Option<String> {
    if distance_meters == 0.0 {
        None
    } else {
        Some(format!(
            "Continue for {}.",
            format_meters(distance_meters, instruction_units.measurement_system())
        ))
    }
}

impl Leg {
    pub(crate) const GEOMETRY_PRECISION: u32 = 6;
    const VALHALLA_GEOMETRY_PRECISION: u32 = 6;
    const OTP_GEOMETRY_PRECISION: u32 = 5;

    fn bounding_rect(&self) -> Option<Rect> {
        self.geometry.bounding_rect()
    }

    fn from_otp(
        otp: gtfs_graphql::Leg,
        is_destination_leg: bool,
        instruction_units: DistanceUnit,
    ) -> std::result::Result<Self, PolylineError> {
        debug_assert_ne!(Self::OTP_GEOMETRY_PRECISION, Self::GEOMETRY_PRECISION);
        let encoded_geometry = otp
            .leg_geometry
            .as_ref()
            .and_then(|geometry| geometry.points.as_deref())
            .unwrap_or_default();
        let geometry = decode_polyline(encoded_geometry, Self::OTP_GEOMETRY_PRECISION)?;
        let from_place: Place = (&otp.from).into();
        let to_place: Place = (&otp.to).into();
        let distance_meters = otp.distance.unwrap_or(0.0);

        let mode_leg = if otp.is_transit() {
            ModeLeg::Transit(Box::new(TransitLeg::from(&otp)))
        } else {
            let mut segmenter = HaversineSegmenter::new(geometry.clone());
            let steps = otp.steps.as_deref().unwrap_or_default();
            // +1 for the arrival maneuver we may synthesize below
            let mut maneuvers: Vec<Maneuver> = Vec::with_capacity(steps.len() + 1);
            for otp_step in steps.iter().flatten() {
                // A trip planned stop to stop departs again from each stop on the way.
                let departs =
                    otp_step.relative_direction == Some(gtfs_graphql::RelativeDirection::Depart);
                if departs && !maneuvers.is_empty() {
                    let at = Point::new(otp_step.lon.unwrap_or(0.0), otp_step.lat.unwrap_or(0.0));
                    maneuvers.push(Maneuver::arrival(
                        "Arrive at your stop.",
                        at,
                        &maneuvers,
                        instruction_units.measurement_system(),
                    ));
                }
                let step_geometry = segmenter
                    .next_segment(otp_step.distance.unwrap_or(0.0))
                    .unwrap_or_else(|| {
                        log::warn!("no geometry for step");
                        debug_assert!(false, "no geometry for step");
                        LineString::new(vec![])
                    });
                let prev_step_geometry = maneuvers
                    .last()
                    .map(|prev_maneuver: &Maneuver| &prev_maneuver.geometry);
                maneuvers.push(Maneuver::from_otp(
                    otp_step,
                    step_geometry,
                    prev_step_geometry,
                    &otp,
                    instruction_units,
                ));
            }

            // OTP doesn't include an arrival step like valhalla, so we synthesize one
            if is_destination_leg {
                maneuvers.push(Maneuver::arrival(
                    "Arrive at your destination.",
                    to_place.location,
                    &maneuvers,
                    instruction_units.measurement_system(),
                ));
            }

            let elevation = ElevationProfile::from_otp_steps(steps.iter().flatten())
                .map(|profile| LegElevation::new(profile, &geometry, &maneuvers));
            ModeLeg::NonTransit(Box::new(NonTransitLeg::new(maneuvers, elevation)))
        };

        Ok(Self {
            from_place,
            to_place,
            start_time: otp.start.best_estimate(),
            end_time: otp.end.best_estimate(),
            duration_seconds: leg_duration_seconds(&otp),
            mode: otp
                .mode
                .as_ref()
                .map(Into::into)
                .unwrap_or(TravelMode::Transit),
            distance_meters,
            geometry,
            mode_leg,
        })
    }

    /// The elevation along each of `valhalla` in turn, or none if any leg lacks it.
    fn valhalla_elevation(
        valhalla: &[valhalla_api::Leg],
        units: DistanceUnit,
    ) -> Option<ElevationProfile> {
        let to_meters = match units {
            DistanceUnit::Miles => METERS_PER_FOOT,
            DistanceUnit::Meters | DistanceUnit::Kilometers => 1.0,
        };
        let mut points = vec![];
        let mut leg_start_meters = 0.0;
        for leg in valhalla {
            points.extend(
                leg.elevation
                    .as_ref()?
                    .iter()
                    .enumerate()
                    .map(|(i, elevation)| {
                        (
                            leg_start_meters + i as f64 * valhalla_api::ELEVATION_INTERVAL_METERS,
                            elevation * to_meters,
                        )
                    }),
            );
            leg_start_meters += convert_to_meters(leg.summary.length, units);
        }
        ElevationProfile::from_points(points)
    }

    /// One leg along each of `valhalla` in turn, which Valhalla breaks at each stop on the way.
    fn from_valhalla(
        valhalla: &[valhalla_api::Leg],
        travel_mode: TravelMode,
        start_time: DateTime<FixedOffset>,
        from_place: LonLat,
        to_place: LonLat,
        units: DistanceUnit,
    ) -> Self {
        let mut coords: Vec<geo::Coord> = vec![];
        let mut maneuvers: Vec<Maneuver> = vec![];
        for (leg_idx, leg) in valhalla.iter().enumerate() {
            let geometry = decode_polyline(&leg.shape, Self::VALHALLA_GEOMETRY_PRECISION)
                .expect("valid polyline from valhalla");
            let is_stop_on_the_way = leg_idx + 1 < valhalla.len();
            for mut valhalla_maneuver in leg.maneuvers.iter().cloned() {
                if is_stop_on_the_way && valhalla_maneuver.r#type.is_arrival() {
                    valhalla_maneuver.instruction =
                        valhalla_maneuver.instruction.replace("destination", "stop");
                }
                let prev_maneuver_geometry = maneuvers
                    .last()
                    .map(|prev_maneuver| &prev_maneuver.geometry);
                let maneuver = Maneuver::from_valhalla(
                    valhalla_maneuver,
                    &geometry,
                    prev_maneuver_geometry,
                    units,
                );
                maneuvers.push(maneuver);
            }
            // Each leg starts where the one before it ends.
            let skip = usize::from(!coords.is_empty());
            coords.extend(geometry.0.into_iter().skip(skip));
        }
        let geometry = LineString::from(coords);

        let elevation = Self::valhalla_elevation(valhalla, units)
            .map(|profile| LegElevation::new(profile, &geometry, &maneuvers));
        let leg = NonTransitLeg::new(maneuvers, elevation);
        let duration_seconds = valhalla.iter().map(|leg| leg.summary.time).sum();
        let length: f64 = valhalla.iter().map(|leg| leg.summary.length).sum();
        Self {
            start_time,
            end_time: start_time + seconds(duration_seconds),
            from_place: from_place.into(),
            to_place: to_place.into(),
            geometry,
            mode: travel_mode,
            mode_leg: ModeLeg::NonTransit(Box::new(leg)),
            distance_meters: convert_to_meters(length, units),
            duration_seconds,
        }
    }
}

impl actix_web::Responder for PlanResponseOk {
    type Body = actix_web::body::BoxBody;

    fn respond_to(self, _req: &HttpRequest) -> actix_web::HttpResponse {
        let mut response = HttpResponseBuilder::new(actix_web::http::StatusCode::OK);
        response.content_type("application/json");
        response.json(self)
    }
}

#[get("/v8/plan")]
pub async fn get_plan(
    query: web::Query<PlanQuery>,
    req: HttpRequest,
    app_state: web::Data<AppState>,
) -> std::result::Result<PlanResponseOk, PlanResponseErr> {
    _get_plan(query, req, app_state).await
}

/// Plans with `router` alone.
async fn plan_with(
    query: &Query<PlanQuery>,
    router: &Router,
    primary_mode: &TravelMode,
) -> Result<PlanResponseOk, PlanResponseErr> {
    if !router.covers(query.from_place, query.to_place) {
        return Err(match router {
            Router::Otp(otp) if primary_mode == &TravelMode::Transit => {
                no_transit_coverage(query, &[otp])
            }
            _ => no_coverage(format!("{} doesn't cover this trip", router.id())),
        });
    }
    match router {
        Router::Otp(otp) => otp_plan(query, otp, primary_mode).await,
        Router::Valhalla(_) if primary_mode == &TravelMode::Transit => Err(PlanResponseErr::from(
            Error::user("valhalla doesn't plan transit"),
        )),
        Router::Valhalla(valhalla) => valhalla_plan(query, valhalla, primary_mode).await,
    }
}

pub async fn _get_plan(
    query: web::Query<PlanQuery>,
    _req: HttpRequest,
    app_state: web::Data<AppState>,
) -> std::result::Result<PlanResponseOk, PlanResponseErr> {
    let Some(primary_mode) = query.mode.first() else {
        return Err(PlanResponseErr::from(Error::user("mode is required")));
    };

    if !query.router_ids.is_empty() {
        return plan_with_each(&query, &app_state, primary_mode).await;
    }

    // TODO: Handle bus+bike if bike is first, for now all our clients are responsible for enforcing that
    // the "primary" mode appears first.
    let mut last_error = None;
    for router in app_state.routers_suiting(*primary_mode, query.from_place, query.to_place) {
        match plan_with(&query, router, primary_mode).await {
            Ok(plan) => return Ok(plan.limit_rows(MAX_ROWS)),
            Err(e) => {
                log::error!("{} failed to plan {primary_mode:?} route: {e}", router.id());
                last_error = Some(e);
            }
        }
    }
    Err(last_error.unwrap_or_else(|| match primary_mode {
        TravelMode::Transit => {
            no_transit_coverage(&query, &app_state.otp_routers().collect::<Vec<_>>())
        }
        _ => no_coverage("no router covers this trip".to_string()),
    }))
}

/// Plans with every router the query names at once, offering all of their itineraries.
async fn plan_with_each(
    query: &Query<PlanQuery>,
    app_state: &AppState,
    primary_mode: &TravelMode,
) -> Result<PlanResponseOk, PlanResponseErr> {
    let routers: Vec<&Router> = query
        .router_ids
        .iter()
        .map(|router_id| app_state.router(router_id))
        .collect::<crate::Result<_>>()?;
    let plans = join_all(
        routers
            .iter()
            .map(|router| plan_with(query, router, primary_mode)),
    )
    .await;

    let mut itineraries = vec![];
    let mut first_error = None;
    for (router, plan) in routers.iter().zip(plans) {
        match plan {
            Ok(plan) => itineraries.extend(plan.itineraries),
            Err(e) => {
                log::error!("{} failed to plan {primary_mode:?} route: {e}", router.id());
                first_error.get_or_insert(e);
            }
        }
    }
    match first_error {
        Some(e) if itineraries.is_empty() => Err(e),
        _ => Ok(PlanResponseOk {
            comparison: Some(Comparison::new(&itineraries)),
            itineraries,
        }),
    }
}

fn no_coverage(message: String) -> PlanResponseErr {
    PlanResponseErr::from(Error::user(message).error_type(ErrorType::NoCoverageForArea))
}

fn no_transit_coverage(query: &PlanQuery, otp_zones: &[&OtpRouter]) -> PlanResponseErr {
    let uncovered_places = [
        (TripEnd::From, query.from_place),
        (TripEnd::To, query.to_place),
    ]
    .into_iter()
    .filter(|(_, place)| !otp_zones.iter().any(|otp| otp.contains(place)))
    .map(|(end, _)| end)
    .collect();
    let mut area_names: Vec<&str> = otp_zones.iter().map(|otp| otp.id()).collect();
    area_names.sort();
    area_names.dedup();
    PlanResponseErr::no_transit_coverage(area_names, uncovered_places)
}

async fn valhalla_plan(
    query: &Query<PlanQuery>,
    valhalla: &ValhallaRouter,
    primary_mode: &TravelMode,
) -> Result<PlanResponseOk, PlanResponseErr> {
    debug_assert!(query.mode.len() == 1, "valhalla only supports one mode");

    let costing = match primary_mode {
        TravelMode::Transit => unreachable!("handled above"),
        TravelMode::Bicycle => return valhalla_bike_plans(query, valhalla).await,
        TravelMode::Car => valhalla_api::Costing::Auto,
        TravelMode::Walk => valhalla_api::Costing::Pedestrian,
    };
    valhalla_route(
        query,
        valhalla,
        primary_mode,
        costing,
        query.num_itineraries,
    )
    .await
}

/// Plan a bike trip once per [`BikeRoutePreference`], and offer the results that differ, like
/// [`bike_plans`] does with OTP.
async fn valhalla_bike_plans(
    query: &Query<PlanQuery>,
    valhalla: &ValhallaRouter,
) -> Result<PlanResponseOk, PlanResponseErr> {
    let plans = join_all(BikeRoutePreference::ALL.map(|preference| async move {
        let options = match preference {
            BikeRoutePreference::Quieter => valhalla_api::BicycleCostingOptions::COMFIER,
            BikeRoutePreference::Faster => valhalla_api::BicycleCostingOptions::FASTER,
        };
        // Each preference gives its own best route, as OTP's do, rather than alternates.
        let plan = valhalla_route(
            query,
            valhalla,
            &TravelMode::Bicycle,
            valhalla_api::Costing::Bicycle(options),
            0,
        )
        .await;
        (preference, plan)
    }))
    .await;

    let mut planned = vec![];
    let mut last_error = None;
    for (preference, plan) in plans {
        match plan {
            Ok(response) => planned.extend(
                response
                    .itineraries
                    .into_iter()
                    .map(|itinerary| (preference, itinerary)),
            ),
            Err(e) => {
                log::warn!("Valhalla failed to plan a {preference:?} bike route: {e}");
                last_error = Some(e);
            }
        }
    }

    match last_error {
        Some(e) if planned.is_empty() => Err(e),
        _ => Ok(PlanResponseOk::from_bike_routes(planned)),
    }
}

async fn valhalla_route(
    query: &Query<PlanQuery>,
    valhalla: &ValhallaRouter,
    primary_mode: &TravelMode,
    costing: valhalla_api::Costing,
    alternates: u32,
) -> Result<PlanResponseOk, PlanResponseErr> {
    // Valhalla writes its own instruction prose, so it's the one place the client's preferred
    // units matter to the request. We convert its distances to meters on the way out.
    let router_url = valhalla.plan_url(
        query.from_place,
        &query.via_places,
        query.to_place,
        costing,
        alternates,
        query.instruction_units(),
    )?;
    let valhalla_response: reqwest::Response = reqwest::get(router_url).await.map_err(|e| {
        log::error!("error while fetching from valhalla service: {e}");
        PlanResponseErr::from(Error::server(e))
    })?;
    if !valhalla_response.status().is_success() {
        log::warn!(
            "upstream HTTP Error from valhalla service: {}",
            valhalla_response.status()
        )
    }

    debug_assert_eq!(
        valhalla_response
            .headers()
            .get(HeaderName::from_static("content-type")),
        Some(&HeaderValue::from_str("application/json;charset=utf-8").unwrap())
    );

    let valhalla_route_response: valhalla_api::ValhallaRouteResponseResult =
        valhalla_response.json().await.map_err(|e| {
            log::error!("error while parsing valhalla response: {e}");
            PlanResponseErr::from(Error::server(e))
        })?;

    PlanResponseOk::from_valhalla(valhalla.id(), *primary_mode, valhalla_route_response)
}

async fn otp_plan(
    query: &web::Query<PlanQuery>,
    otp: &OtpRouter,
    primary_mode: &TravelMode,
) -> Result<PlanResponseOk, PlanResponseErr> {
    let (endpoint, timezone) = (otp.endpoint(), otp.timezone());
    log::debug!("found matching router. Querying OTP GraphQL at: {endpoint}");

    let params = gtfs_graphql::PlanParams::from((&**query, timezone));
    let client = reqwest::Client::new();

    if primary_mode == &TravelMode::Bicycle && query.num_itineraries > 1 {
        return bike_plans(&client, otp, &params, query.instruction_units()).await;
    }

    let plan = gtfs_graphql::plan_connection(&client, endpoint, &params)
        .await
        .map_err(|e| {
            log::error!("error while fetching plan from otp service: {e}");
            PlanResponseErr::from(e)
        })?;

    PlanResponseOk::from_otp(otp.id(), *primary_mode, plan, query.instruction_units())
}

/// Plan a bike trip once per [`BikeRoutePreference`], and offer the results that differ.
async fn bike_plans(
    client: &reqwest::Client,
    otp: &OtpRouter,
    params: &gtfs_graphql::PlanParams<'_>,
    instruction_units: DistanceUnit,
) -> Result<PlanResponseOk, PlanResponseErr> {
    let plans = join_all(BikeRoutePreference::ALL.map(|preference| {
        let params = gtfs_graphql::PlanParams {
            bike_route_preference: Some(preference),
            ..params.clone()
        };
        let client = client.clone();
        async move {
            let plan = gtfs_graphql::plan_connection(&client, otp.endpoint(), &params).await;
            (preference, plan)
        }
    }))
    .await;

    let mut planned = vec![];
    let mut last_error = None;
    for (preference, plan) in plans {
        let response = plan.map_err(PlanResponseErr::from).and_then(|plan| {
            PlanResponseOk::from_otp(otp.id(), TravelMode::Bicycle, plan, instruction_units)
        });
        match response {
            Ok(response) => planned.extend(
                response
                    .itineraries
                    .into_iter()
                    .map(|itinerary| (preference, itinerary)),
            ),
            Err(e) => {
                log::warn!("OTP failed to plan a {preference:?} bike route: {e}");
                last_error = Some(e);
            }
        }
    }

    match last_error {
        Some(e) if planned.is_empty() => Err(e),
        _ => Ok(PlanResponseOk::from_bike_routes(planned)),
    }
}

/// How much time the faster route has to save before it's worth offering as a second option.
const WORTHWHILE_TIME_SAVING_SECONDS: f64 = 60.0;
const METERS_PER_FOOT: f64 = 0.3048;
/// The number of result rows listed by the client. Transit itineraries are grouped into the same
/// row when they represent a different departure time for the same route.
const MAX_ROWS: usize = 3;

impl PlanResponseOk {
    /// The planned routes worth showing, in [`BikeRoutePreference::ALL`] order.
    ///
    /// A route that no preference improves on is offered once, tagged with each of them.
    fn from_bike_routes(planned: Vec<(BikeRoutePreference, Itinerary)>) -> Self {
        let mut kept: Vec<Itinerary> = vec![];
        for (preference, mut itinerary) in planned {
            let saves_time = |other: &Itinerary| {
                other.duration_seconds - itinerary.duration_seconds
                    >= WORTHWHILE_TIME_SAVING_SECONDS
            };
            match kept.iter_mut().find(|other| !saves_time(other)) {
                Some(other) => other.route_preferences.push(preference),
                None => {
                    itinerary.route_preferences.push(preference);
                    kept.push(itinerary);
                }
            }
        }
        PlanResponseOk {
            itineraries: kept,
            comparison: None,
        }
    }

    fn limit_rows(mut self, max_rows: usize) -> Self {
        let mut row_keys = HashSet::new();
        let mut rows = 0;
        self.itineraries
            .retain(|itinerary| match &itinerary.trip_key {
                Some(key) if row_keys.contains(key) => true,
                _ if rows == max_rows => false,
                key => {
                    rows += 1;
                    row_keys.extend(key.clone());
                    true
                }
            });
        self
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::otp::gtfs_graphql::plan_result_from_fixture;
    use crate::valhalla::ValhallaRouter;
    use approx::assert_relative_eq;
    use geo::wkt;
    use serde_json::{json, Value};
    use std::fs::File;
    use std::io::BufReader;

    fn valhalla_response(name: &str) -> valhalla_api::ValhallaRouteResponseResult {
        let file = File::open(format!(
            "tests/fixtures/requests/valhalla_{name}_route.json"
        ))
        .unwrap();
        let valhalla: valhalla_api::RouteResponse =
            serde_json::from_reader(BufReader::new(file)).unwrap();
        valhalla_api::ValhallaRouteResponseResult::Ok(valhalla)
    }

    fn otp_plan(name: &str) -> gtfs_graphql::PlanResult {
        plan_result_from_fixture(&format!(
            "tests/fixtures/requests/opentripplanner_{name}_planconnection.json"
        ))
    }

    fn bike_itinerary() -> Itinerary {
        let response = PlanResponseOk::from_otp(
            "otp",
            TravelMode::Bicycle,
            otp_plan("bicycle"),
            DistanceUnit::Miles,
        )
        .unwrap();
        response.itineraries.into_iter().next().unwrap()
    }

    /// The same route, planned to take `seconds` less.
    fn quicker_by(itinerary: &Itinerary, seconds: f64) -> Itinerary {
        let mut quicker = itinerary.clone();
        quicker.duration_seconds -= seconds;
        quicker
    }

    #[test]
    fn a_faster_route_worth_taking_is_offered_on_its_own() {
        let quieter = bike_itinerary();
        let faster = quicker_by(&quieter, 159.0);
        let routes = PlanResponseOk::from_bike_routes(vec![
            (BikeRoutePreference::Quieter, quieter),
            (BikeRoutePreference::Faster, faster),
        ]);

        assert_eq!(2, routes.itineraries.len());
        assert_eq!(
            vec![BikeRoutePreference::Quieter],
            routes.itineraries[0].route_preferences
        );
        assert_eq!(
            vec![BikeRoutePreference::Faster],
            routes.itineraries[1].route_preferences
        );
    }

    #[test]
    fn a_faster_route_that_saves_only_seconds_is_folded_in() {
        let quieter = bike_itinerary();
        let barely_faster = quicker_by(&quieter, 3.0);
        let routes = PlanResponseOk::from_bike_routes(vec![
            (BikeRoutePreference::Quieter, quieter),
            (BikeRoutePreference::Faster, barely_faster),
        ]);

        assert_eq!(1, routes.itineraries.len());
        assert_eq!(
            vec![BikeRoutePreference::Quieter, BikeRoutePreference::Faster],
            routes.itineraries[0].route_preferences
        );
    }

    #[test]
    fn the_same_route_planned_twice_is_offered_once() {
        let itinerary = bike_itinerary();
        let routes = PlanResponseOk::from_bike_routes(vec![
            (BikeRoutePreference::Quieter, itinerary.clone()),
            (BikeRoutePreference::Faster, itinerary),
        ]);

        assert_eq!(1, routes.itineraries.len());
        assert_eq!(
            vec![BikeRoutePreference::Quieter, BikeRoutePreference::Faster],
            routes.itineraries[0].route_preferences
        );
    }

    #[test]
    fn elevation_is_measured_along_the_leg_geometry() {
        // ~500m due north, where OTP's step says 550m: flat, a 10% climb from 200m to 400m, flat.
        let geometry = wkt!(LINESTRING(0.0 0.0, 0.0 0.0045));
        let geometry_meters = Haversine.length(&geometry);
        let otp_meters = 550.0;
        let step = gtfs_graphql::Step {
            distance: Some(otp_meters),
            relative_direction: None,
            absolute_direction: None,
            street_name: None,
            lat: None,
            lon: None,
            area: None,
            bogus_name: None,
            stay_on: None,
            exit: None,
            elevation_profile: Some(
                [(0.0, 0.0), (200.0, 0.0), (400.0, 20.0), (otp_meters, 20.0)]
                    .into_iter()
                    .map(|(distance, elevation)| {
                        Some(gtfs_graphql::ElevationProfileComponent {
                            distance: Some(distance),
                            elevation: Some(elevation),
                        })
                    })
                    .collect(),
            ),
        };
        let maneuver = Maneuver {
            instruction: None,
            geometry: geometry.clone(),
            distance_meters: otp_meters,
            street_names: None,
            duration_seconds: 0.0,
            r#type: ManeuverType::Start,
            verbal_post_transition_instruction: None,
            verbal_pre_transition_instruction: None,
            verbal_transition_alert_instruction: None,
            measurement_system: MeasurementSystem::Imperial,
            start_point: geometry.points().next().unwrap(),
            bearing_before: 0,
            bearing_after: 0,
        };
        let profile = ElevationProfile::from_otp_steps([&step]).unwrap();
        let elevation = LegElevation::new(profile, &geometry, &[maneuver]);

        let [profile_end, _] = elevation.profile.last().unwrap();
        assert_relative_eq!(*profile_end, geometry_meters, epsilon = 1e-9);

        let to_geometry_meters = geometry_meters / otp_meters;
        assert_eq!(elevation.steep_sections.len(), 1);
        let climb = &elevation.steep_sections[0];
        assert_relative_eq!(
            climb.start_meters,
            200.0 * to_geometry_meters,
            epsilon = 10.0
        );
        assert_relative_eq!(climb.end_meters, 400.0 * to_geometry_meters, epsilon = 10.0);
        assert_relative_eq!(
            Haversine.length(&climb.geometry),
            climb.end_meters - climb.start_meters,
            epsilon = 1e-6
        );
        // The grade is still rise over OTP's run.
        assert_relative_eq!(climb.average_grade, 0.1, epsilon = 0.005);
    }

    fn steep_section(start_meters: f64, end_meters: f64, grade: f64) -> SteepSectionResponse {
        SteepSectionResponse {
            start_meters,
            end_meters,
            average_grade: grade,
            max_grade: grade,
            street_name: None,
            geometry: wkt!(LINESTRING(0.0 0.0, 0.0 0.001)),
            annotated: false,
        }
    }

    fn annotated_grades(mut sections: Vec<SteepSectionResponse>) -> Vec<f64> {
        LegElevation::annotate_steepest_climbs(&mut sections);
        sections
            .iter()
            .filter(|section| section.annotated)
            .map(|section| section.average_grade)
            .collect()
    }

    #[test]
    fn only_the_steepest_three_climbs_are_annotated() {
        let sections = vec![
            steep_section(0.0, 50.0, 0.06),
            steep_section(200.0, 250.0, 0.12),
            steep_section(400.0, 450.0, 0.08),
            steep_section(600.0, 650.0, 0.1),
        ];
        assert_eq!(annotated_grades(sections), vec![0.12, 0.08, 0.1]);
    }

    #[test]
    fn a_climb_crowding_a_steeper_one_is_not_annotated() {
        let sections = vec![
            steep_section(0.0, 50.0, 0.12),
            steep_section(120.0, 170.0, 0.1),
            steep_section(400.0, 450.0, 0.06),
        ];
        assert_eq!(annotated_grades(sections), vec![0.12, 0.06]);
    }

    #[test]
    fn descents_are_not_annotated() {
        let sections = vec![
            steep_section(0.0, 50.0, -0.15),
            steep_section(400.0, 450.0, 0.06),
        ];
        assert_eq!(annotated_grades(sections), vec![0.06]);
    }

    #[test]
    fn valhalla_elevation_is_converted_from_the_trip_units() {
        let valhalla_api::ValhallaRouteResponseResult::Ok(response) =
            valhalla_response("pedestrian")
        else {
            panic!("expected a route");
        };
        let mut leg = response.trip.legs[0].clone();
        leg.elevation = Some(vec![328.084; 11]);

        let profile = Leg::valhalla_elevation(&[leg], DistanceUnit::Miles).unwrap();
        let points: Vec<_> = profile.smoothed_points().collect();
        assert_eq!(points.len(), 11);
        assert_relative_eq!(points[10].0, 100.0);
        assert_relative_eq!(points[10].1, 100.0, epsilon = 0.001);
    }

    #[test]
    fn a_valhalla_trip_through_a_stop_is_one_leg() {
        let valhalla_api::ValhallaRouteResponseResult::Ok(mut response) =
            valhalla_response("pedestrian")
        else {
            panic!("expected a route");
        };
        let mut leg = response.trip.legs[0].clone();
        leg.elevation = Some(vec![10.0; 3]);
        let stop = response.trip.locations[0];
        response.trip.locations.insert(1, stop);
        response.trip.legs = vec![leg.clone(), leg.clone()];
        response.alternates = None;

        let plan = PlanResponseOk::from_valhalla(
            "valhalla",
            TravelMode::Walk,
            valhalla_api::ValhallaRouteResponseResult::Ok(response),
        )
        .unwrap();
        let legs = &plan.itineraries[0].legs;
        assert_eq!(legs.len(), 1);
        let one_leg = Leg::from_valhalla(
            std::slice::from_ref(&leg),
            TravelMode::Walk,
            legs[0].start_time,
            stop,
            stop,
            DistanceUnit::Miles,
        );
        assert_relative_eq!(legs[0].distance_meters, 2.0 * one_leg.distance_meters);
        assert_relative_eq!(legs[0].duration_seconds, 2.0 * one_leg.duration_seconds);
        // The stop is where one ends and the next begins, so it's drawn once.
        assert_eq!(legs[0].geometry.0.len(), 2 * one_leg.geometry.0.len() - 1);
        let (ModeLeg::NonTransit(joined), ModeLeg::NonTransit(one)) =
            (&legs[0].mode_leg, &one_leg.mode_leg)
        else {
            panic!("expected non-transit legs");
        };
        assert_eq!(joined.maneuvers.len(), 2 * one.maneuvers.len());
        // Summed from the maneuvers, whose lengths Valhalla rounds.
        assert_eq!(joined.stops.len(), 1);
        assert_relative_eq!(
            joined.stops[0].distance_meters,
            one_leg.distance_meters,
            max_relative = 0.01
        );
        assert_relative_eq!(
            joined.stops[0].duration_seconds,
            one_leg.duration_seconds,
            max_relative = 0.01
        );
        let arrivals: Vec<_> = joined
            .maneuvers
            .iter()
            .filter(|maneuver| maneuver.r#type.is_arrival())
            .filter_map(|maneuver| maneuver.instruction.as_deref())
            .collect();
        assert!(arrivals[0].contains("stop"), "{arrivals:?}");
        assert!(arrivals[1].contains("destination"), "{arrivals:?}");
        // The second leg's elevation carries on from where the first leg ends.
        let profile = Leg::valhalla_elevation(&[leg.clone(), leg], DistanceUnit::Miles).unwrap();
        let last = profile.smoothed_points().last().unwrap();
        assert!(last.0 > one_leg.distance_meters, "{last:?}");
    }

    #[test]
    fn valhalla_leg_without_elevation_has_no_profile() {
        let plan = PlanResponseOk::from_valhalla(
            "valhalla",
            TravelMode::Car,
            valhalla_response("pedestrian"),
        )
        .unwrap();
        let ModeLeg::NonTransit(leg) = &plan.itineraries[0].legs[0].mode_leg else {
            panic!("expected a non-transit leg");
        };
        assert!(leg.elevation.is_none());
    }

    #[test]
    fn parse_from_valhalla() {
        let plan_response = PlanResponseOk::from_valhalla(
            "valhalla",
            TravelMode::Walk,
            valhalla_response("pedestrian"),
        )
        .unwrap();
        assert_eq!(plan_response.itineraries.len(), 3);

        // itineraries
        let first_itinerary = &plan_response.itineraries[0];
        assert_eq!(first_itinerary.mode, TravelMode::Walk);
        // the fixture was requested in miles - 5.684 of them
        assert_relative_eq!(first_itinerary.distance_meters, 9147.48856);
        assert_relative_eq!(first_itinerary.duration_seconds, 6488.443);
        assert_eq!(
            first_itinerary.end_time - first_itinerary.start_time,
            seconds(6488.443)
        );
        assert_relative_eq!(
            first_itinerary.bounds,
            Rect::new(
                geo::coord!(x: -122.347201, y: 47.575663),
                geo::coord!(x: -122.335618, y: 47.651047)
            )
        );

        // legs
        assert_eq!(first_itinerary.legs.len(), 1);
        let first_leg = &first_itinerary.legs[0];
        assert_relative_eq!(
            first_leg.geometry.0[0],
            geo::coord!(x: -122.33922, y: 47.57583),
            epsilon = 1e-4
        );

        assert_relative_eq!(
            first_leg.from_place.location,
            geo::point!(x: -122.339414, y: 47.575837)
        );
        assert_relative_eq!(
            first_leg.to_place.location,
            geo::point!(x:-122.347234, y: 47.651048)
        );
        assert!(first_leg.to_place.name.is_none());

        let ModeLeg::NonTransit(non_transit_leg) = &first_leg.mode_leg else {
            panic!("unexpected non-transit leg")
        };

        assert_eq!(first_leg.mode, TravelMode::Walk);
        assert_eq!(non_transit_leg.maneuvers.len(), 21);
    }

    /// The client's `preferredDistanceUnits` no longer affects any numeric field - everything is
    /// meters now - but it's still what the narrative instructions are written in, so trace it
    /// from the query string all the way to the prose.
    #[test]
    fn narrative_instructions_use_preferred_distance_units() {
        fn first_maneuver(query_string: &str) -> Maneuver {
            let query = Query::<PlanQuery>::from_query(query_string).unwrap();
            let plan_response = PlanResponseOk::from_otp(
                "otp",
                TravelMode::Walk,
                otp_plan("walk"),
                query.instruction_units(),
            )
            .unwrap();

            let first_leg = &plan_response.itineraries[0].legs[0];
            let ModeLeg::NonTransit(non_transit_leg) = &first_leg.mode_leg else {
                panic!("expected non-transit leg")
            };
            non_transit_leg.maneuvers[0].clone()
        }

        let base = "fromPlace=-122.339414,47.575837&toPlace=-122.347234,47.651048&numItineraries=1&mode=WALK";

        let imperial = first_maneuver(&format!("{base}&preferredDistanceUnits=miles"));
        assert_eq!(
            imperial.instruction.as_deref(),
            Some("Walk south on East Marginal Way South.")
        );
        assert_eq!(
            imperial.verbal_post_transition_instruction.as_deref(),
            Some("Continue for 60 feet.")
        );

        // Only the units of the prose change...
        let metric = first_maneuver(&format!("{base}&preferredDistanceUnits=kilometers"));
        assert_eq!(metric.instruction, imperial.instruction);
        assert_eq!(
            metric.verbal_post_transition_instruction.as_deref(),
            Some("Continue for 20 meters.")
        );

        // ...never the numbers, which are always meters.
        assert_relative_eq!(metric.distance_meters, imperial.distance_meters);
        assert_relative_eq!(metric.distance_meters, 19.15);

        // Omitting the param is allowed, and falls back to metric prose.
        let defaulted = first_maneuver(base);
        assert_eq!(
            defaulted.verbal_post_transition_instruction,
            metric.verbal_post_transition_instruction
        );
    }

    #[test]
    fn verbal_post_transition_instructions() {
        fn instruction(distance_meters: f64, units: DistanceUnit) -> Option<String> {
            build_verbal_post_transition_instruction(distance_meters, units)
        }

        assert_eq!(
            instruction(19.15, DistanceUnit::Meters).as_deref(),
            Some("Continue for 20 meters.")
        );
        assert_eq!(
            instruction(612.0, DistanceUnit::Kilometers).as_deref(),
            Some("Continue for 600 meters.")
        );
        // Metric prose graduates to kilometers on its own - the requested unit only picks the
        // measurement system.
        assert_eq!(
            instruction(1234.0, DistanceUnit::Meters).as_deref(),
            Some("Continue for 1.2 kilometers.")
        );

        assert_eq!(
            instruction(19.15, DistanceUnit::Miles).as_deref(),
            Some("Continue for 60 feet.")
        );
        assert_eq!(
            instruction(1234.0, DistanceUnit::Miles).as_deref(),
            Some("Continue for 0.8 miles.")
        );

        // A zero-length step has nothing to say.
        assert_eq!(instruction(0.0, DistanceUnit::Meters), None);
    }

    /// Valhalla is where the units actually leave travelmux - it writes the prose itself, so the
    /// client's preference has to make it into the upstream request, and whatever units come back
    /// have to be converted to meters on the way out.
    #[test]
    fn valhalla_instructions_use_preferred_distance_units() {
        fn requested_units(query_string: &str) -> String {
            let query = Query::<PlanQuery>::from_query(query_string).unwrap();
            let router = ValhallaRouter::new(
                "valhalla".to_string(),
                "http://valhalla:8002".parse().unwrap(),
                geo::MultiPolygon::empty(),
            );
            let url = router
                .plan_url(
                    query.from_place,
                    &query.via_places,
                    query.to_place,
                    valhalla_api::Costing::Pedestrian,
                    query.num_itineraries,
                    query.instruction_units(),
                )
                .unwrap();

            let (_, json) = url
                .query_pairs()
                .find(|(key, _)| key == "json")
                .expect("valhalla query is passed as json");
            let json: Value = serde_json::from_str(&json).unwrap();
            json["units"].as_str().unwrap().to_string()
        }

        let base = "fromPlace=-122.339414,47.575837&toPlace=-122.347234,47.651048&numItineraries=1&mode=WALK";
        assert_eq!(
            requested_units(&format!("{base}&preferredDistanceUnits=miles")),
            "miles"
        );
        assert_eq!(
            requested_units(&format!("{base}&preferredDistanceUnits=kilometers")),
            "kilometers"
        );
        // Omitting the param is allowed, and falls back to metric prose.
        assert_eq!(requested_units(base), "kilometers");

        // The prose valhalla wrote in those units comes back verbatim - this fixture was requested
        // in miles - while its numbers are converted to meters.
        let plan_response = PlanResponseOk::from_valhalla(
            "valhalla",
            TravelMode::Walk,
            valhalla_response("pedestrian"),
        )
        .unwrap();
        let first_leg = &plan_response.itineraries[0].legs[0];
        let ModeLeg::NonTransit(non_transit_leg) = &first_leg.mode_leg else {
            panic!("expected non-transit leg")
        };
        let first_maneuver = &non_transit_leg.maneuvers[0];
        assert_eq!(
            first_maneuver.instruction.as_deref(),
            Some("Walk south on East Marginal Way South.")
        );
        assert_eq!(
            first_maneuver.verbal_post_transition_instruction.as_deref(),
            Some("Continue for 60 feet.")
        );
        // 0.011 miles in the fixture
        assert_relative_eq!(first_maneuver.distance_meters, 17.70274);
    }

    #[test]
    fn parse_from_otp() {
        let plan_response = PlanResponseOk::from_otp(
            "otp",
            TravelMode::Transit,
            otp_plan("transit"),
            DistanceUnit::Miles,
        )
        .unwrap();

        let itineraries = plan_response.itineraries;
        assert_eq!(itineraries.len(), 6);

        // itineraries
        let first_itinerary = &itineraries[0];
        assert_eq!(first_itinerary.mode, TravelMode::Transit);
        assert_relative_eq!(first_itinerary.distance_meters, 10157.660000000002);
        assert_relative_eq!(first_itinerary.duration_seconds, 2347.0);
        // OTP reports its times in the graph's timezone, and we pass them through as-is.
        assert_eq!(
            first_itinerary.start_time.to_rfc3339(),
            "2024-05-17T12:35:01-07:00"
        );

        // legs
        assert_eq!(first_itinerary.legs.len(), 4);
        let first_leg = &first_itinerary.legs[0];
        assert_relative_eq!(
            first_leg.geometry.0[0],
            geo::coord!(x: -122.33922, y: 47.57583),
            epsilon = 1e-4
        );

        assert_relative_eq!(
            first_leg.from_place.location,
            geo::point!(x: -122.339414, y: 47.575837)
        );
        assert_relative_eq!(
            first_leg.to_place.location,
            geo::point!(x: -122.334106, y: 47.575924)
        );
        assert_eq!(
            first_leg.to_place.name.as_ref().unwrap(),
            "1st Ave S & S Hanford St"
        );

        assert_eq!(first_leg.mode, TravelMode::Walk);
        let ModeLeg::NonTransit(non_transit_leg) = &first_leg.mode_leg else {
            panic!("expected non-transit leg")
        };
        let maneuvers = &non_transit_leg.maneuvers;
        assert_eq!(maneuvers.len(), 2);
        assert_eq!(maneuvers[0].r#type, ManeuverType::Start);
        assert_eq!(maneuvers[1].r#type, ManeuverType::Left);

        let transit_leg = &first_itinerary.legs[1];
        assert_eq!(transit_leg.mode, TravelMode::Transit);
        let ridden = transit_leg.geometry.clone();
        let ModeLeg::Transit(transit_leg) = &transit_leg.mode_leg else {
            panic!("expected transit leg")
        };
        assert_eq!(transit_leg.vehicle_mode, Some(gtfs_graphql::Mode::Bus));
        let route = transit_leg.route.as_ref().unwrap();
        assert_eq!(route.short_name.as_deref(), Some("21"));
        assert!(route.color.is_none());
        assert_eq!(transit_leg.agency_name.as_deref(), Some("Metro Transit"));
        assert!(!transit_leg.real_time);

        // The whole route the bus runs, which the ridden portion is a slice of.
        let pattern = transit_leg.pattern_geometry.as_ref().unwrap();
        assert!(pattern.0.len() > ridden.0.len());
        assert!(pattern.0.contains(&ridden.0[0]));
        assert!(pattern.0.contains(ridden.0.last().unwrap()));

        let ridden_stops = transit_leg.ridden_stops.as_ref().unwrap();
        assert_eq!(transit_leg.stop_count, Some(ridden_stops.0.len() - 1));
        assert_eq!(route.compact_name.as_deref(), Some("21"));
    }

    #[test]
    fn trip_key_is_the_stops_ridden_between() {
        let itineraries = PlanResponseOk::from_otp(
            "otp",
            TravelMode::Transit,
            otp_plan("transit"),
            DistanceUnit::Miles,
        )
        .unwrap()
        .itineraries;
        assert_eq!(
            itineraries[0].trip_key.as_deref().unwrap(),
            "Walk|-122.334106,47.575924>-122.328957,47.593342|-122.328957,47.593342>-122.346619,47.652473|Walk"
        );
    }

    #[test]
    fn limit_rows_keeps_every_departure_of_the_first_rows() {
        let itinerary = PlanResponseOk::from_otp(
            "otp",
            TravelMode::Transit,
            otp_plan("transit"),
            DistanceUnit::Miles,
        )
        .unwrap()
        .itineraries
        .remove(0);
        let keyed = |key: Option<&str>| Itinerary {
            trip_key: key.map(str::to_string),
            ..itinerary.clone()
        };
        let plan = PlanResponseOk {
            itineraries: vec![
                keyed(Some("A")),
                keyed(Some("A")),
                keyed(None),
                keyed(Some("B")),
                keyed(Some("A")),
                keyed(Some("C")),
                keyed(None),
                keyed(Some("B")),
            ],
            comparison: None,
        };
        let keys: Vec<Option<String>> = plan
            .limit_rows(3)
            .itineraries
            .into_iter()
            .map(|itinerary| itinerary.trip_key)
            .collect();
        let expected = [Some("A"), Some("A"), None, Some("B"), Some("A"), Some("B")];
        assert_eq!(keys, expected.map(|key| key.map(str::to_string)));
    }

    #[test]
    fn no_trip_key_without_a_ride() {
        let itinerary = PlanResponseOk::from_otp(
            "otp",
            TravelMode::Transit,
            otp_plan("transit"),
            DistanceUnit::Miles,
        )
        .unwrap()
        .itineraries
        .remove(0);
        let walks: Vec<Leg> = itinerary
            .legs
            .into_iter()
            .filter(|leg| matches!(leg.mode_leg, ModeLeg::NonTransit(_)))
            .collect();
        assert_eq!(Itinerary::trip_key(&walks), None);
    }

    #[test]
    fn route_text_color_is_the_agencys_else_legible() {
        let route = |color, text_color| {
            Route::new(Some("40".to_owned()), None, color, text_color).text_color
        };
        assert_eq!(
            route(Some("FDB71A"), Some("FFFFFF")),
            RgbColor::parse("FFFFFF")
        );
        assert_eq!(route(Some("FDB71A"), None), Some(RgbColor::BLACK));
        // Without the agency's route color, its text color was picked for a background we won't
        // draw.
        assert_eq!(route(None, Some("FFFFFF")), None);
    }

    #[test]
    fn compact_route_name() {
        assert_eq!(Route::compact_name("1 Line"), "1");
        assert_eq!(Route::compact_name("Metro D Line"), "D");
        assert_eq!(Route::compact_name("FineLine Express"), "FineLine Express");
        assert_eq!(
            Route::compact_name("Metropolitan Express"),
            "Metropolitan Express"
        );
    }

    #[test]
    fn serialize_response_from_otp() {
        let plan_response = PlanResponseOk::from_otp(
            "otp",
            TravelMode::Transit,
            otp_plan("transit"),
            DistanceUnit::Miles,
        )
        .unwrap();
        let response = serde_json::to_string(&plan_response).unwrap();
        let parsed_response: Value = serde_json::from_str(&response).unwrap();
        let first_itinerary = parsed_response
            .get("itineraries")
            .expect("field missing")
            .as_array()
            .unwrap()
            .first()
            .unwrap();
        let legs = first_itinerary.get("legs").unwrap().as_array().unwrap();

        // Verify walking leg
        let first_leg = legs.first().unwrap().as_object().unwrap();
        assert_eq!(first_leg.get("mode").unwrap().as_str().unwrap(), "WALK");
        assert_eq!(
            first_leg.get("startTime").expect("field missing"),
            "2024-05-17T12:35:01-07:00"
        );
        assert_eq!(
            first_leg.get("endTime").expect("field missing"),
            "2024-05-17T12:41:10-07:00"
        );

        assert!(first_leg.get("transitLeg").is_none());
        let non_transit_leg = first_leg.get("nonTransitLeg").unwrap().as_object().unwrap();

        let substantial_street_names = non_transit_leg
            .get("substantialStreetNames")
            .unwrap()
            .as_array()
            .unwrap();
        let expected_names = vec!["East Marginal Way South"];
        assert_eq!(substantial_street_names, &expected_names);

        let maneuvers = non_transit_leg
            .get("maneuvers")
            .unwrap()
            .as_array()
            .unwrap();
        let first_maneuver = maneuvers.first().unwrap();
        let expected_maneuver = json!({
            "bearingAfter": 182,
            "bearingBefore": 182,
            "distanceMeters": 19.15,
            "instruction": "Walk south on East Marginal Way South.",
            "startPoint": [-122.3392181, 47.5758346],
            "streetNames": ["East Marginal Way South"],
            "type": 1,
            "verbalPostTransitionInstruction": "Continue for 60 feet."
        });
        assert_eq!(first_maneuver, &expected_maneuver);

        // Verify transit leg
        let transit_leg = legs.get(1).unwrap().as_object().unwrap();
        assert_eq!(
            transit_leg.get("mode").unwrap().as_str().unwrap(),
            "TRANSIT"
        );
        assert!(transit_leg.get("nonTransitLeg").is_none());
        let transit_leg = transit_leg
            .get("transitLeg")
            .unwrap()
            .as_object()
            .expect("json object");

        // Brittle: If the fixtures are updated, these values might change due to time of day or whatever.
        assert_eq!(
            transit_leg.get("agencyName").unwrap().as_str().unwrap(),
            "Metro Transit"
        );
        assert_eq!(
            transit_leg.get("vehicleMode").unwrap().as_str().unwrap(),
            "BUS"
        );
        assert_eq!(
            transit_leg.get("route").unwrap().get("shortName").unwrap(),
            "21"
        );
        // What a client polls /v8/vehicle_positions with.
        assert_eq!(
            transit_leg.get("patternCode").unwrap().as_str().unwrap(),
            "1:21:0:01"
        );
        assert!(!transit_leg
            .get("patternGeometry")
            .unwrap()
            .as_str()
            .unwrap()
            .is_empty());

        let alerts = transit_leg.get("alerts").unwrap().as_array().unwrap();
        let first_alert = alerts.first().unwrap().as_object().unwrap();
        // OTP dates its alerts in unix seconds; we hand clients a timestamp like everything else.
        assert_eq!(
            first_alert.get("effectiveStart").unwrap(),
            "2024-03-31T22:30:00Z"
        );
        assert!(first_alert
            .get("headerText")
            .unwrap()
            .as_str()
            .unwrap()
            .starts_with("Route 21"));
    }

    #[test]
    fn serialize_response_from_valhalla() {
        let plan_response = PlanResponseOk::from_valhalla(
            "valhalla",
            TravelMode::Walk,
            valhalla_response("pedestrian"),
        )
        .unwrap();

        let response = serde_json::to_string(&plan_response).unwrap();
        let parsed_response: Value = serde_json::from_str(&response).unwrap();
        let first_itinerary = parsed_response
            .get("itineraries")
            .unwrap()
            .as_array()
            .unwrap()
            .first()
            .unwrap();
        let legs = first_itinerary.get("legs").unwrap().as_array().unwrap();

        // Verify walking leg
        let first_leg = legs.first().unwrap().as_object().unwrap();
        assert_eq!(first_leg.get("mode").unwrap().as_str().unwrap(), "WALK");
        assert!(first_leg.get("transitLeg").is_none());
        let non_transit_leg = first_leg.get("nonTransitLeg").unwrap().as_object().unwrap();

        let substantial_street_names = non_transit_leg
            .get("substantialStreetNames")
            .unwrap()
            .as_array()
            .unwrap();
        assert_eq!(
            substantial_street_names,
            &[
                "Dexter Avenue",
                "East Marginal Way South",
                "Alaskan Way South"
            ]
        );

        let maneuvers = non_transit_leg
            .get("maneuvers")
            .unwrap()
            .as_array()
            .unwrap();
        let first_maneuver = maneuvers.first().unwrap();
        let expected_maneuver = json!({
            "bearingAfter": 180,
            "bearingBefore": 180,
            "type": 2,
            "instruction": "Walk south on East Marginal Way South.",
            "verbalPostTransitionInstruction": "Continue for 60 feet.",
            // 0.011 miles, as valhalla reported it
            "distanceMeters": 17.70274,
            "startPoint": [-122.339216, 47.575836],
            "streetNames": ["East Marginal Way South"],
        });
        assert_eq!(first_maneuver, &expected_maneuver);
    }

    #[test]
    fn parse_maneuver_from_valhalla_json() {
        // deserialize a maneuver from a JSON string
        let json = r#"
        {
            "begin_shape_index": 0,
            "cost": 246.056,
            "end_shape_index": 1,
            "highway": true,
            "instruction": "Drive northeast on Fauntleroy Way Southwest.",
            "length": 2.218,
            "street_names": [
            "Fauntleroy Way Southwest"
            ],
            "time": 198.858,
            "travel_mode": "drive",
            "travel_type": "car",
            "type": 2,
            "verbal_post_transition_instruction": "Continue for 2 miles.",
            "verbal_pre_transition_instruction": "Drive northeast on Fauntleroy Way Southwest.",
            "verbal_succinct_transition_instruction": "Drive northeast."
        }"#;

        let valhalla_maneuver: valhalla_api::Maneuver = serde_json::from_str(json).unwrap();
        assert_eq!(valhalla_maneuver.r#type, ManeuverType::StartRight);
        assert_eq!(
            valhalla_maneuver.instruction,
            "Drive northeast on Fauntleroy Way Southwest."
        );

        // fake geometry
        let leg_geometry = wkt!(LINESTRING(-122.398 47.564,-122.396 47.566));
        let maneuver = Maneuver::from_valhalla(
            valhalla_maneuver,
            &leg_geometry,
            None,
            DistanceUnit::Kilometers,
        );
        let actual: Value =
            serde_json::from_str(&serde_json::to_string(&maneuver).unwrap()).unwrap();

        let expected = json!({
            "bearingAfter": 34,
            "bearingBefore": 34,
            "distanceMeters": 2218.0,
            "instruction": "Drive northeast on Fauntleroy Way Southwest.",
            "type": 2,
            "startPoint": [-122.398, 47.564],
            "streetNames": ["Fauntleroy Way Southwest"],
            "verbalPostTransitionInstruction": "Continue for 2 miles.",
        });

        assert_eq!(actual, expected);
    }

    #[test]
    fn valhalla_error_becomes_plan_error() {
        let json = serde_json::json!({
            "error_code": 154,
            "error": "Path distance exceeds the max distance limit: 200000 meters",
            "status_code": 400,
            "status": "Bad Request"
        })
        .to_string();

        let valhalla_error: valhalla_api::RouteResponseError = serde_json::from_str(&json).unwrap();
        let plan_error = PlanResponseErr::from(valhalla_error);
        assert_eq!(plan_error.error.status_code, 400);
        assert_eq!(plan_error.error.error_code, 2154);
    }

    #[test]
    fn otp_routing_error_becomes_plan_error() {
        let body = json!({
            "data": { "planConnection": {
                "edges": [],
                "routingErrors": [ { "code": "OUTSIDE_BOUNDS", "description": "Origin is outside of the coverage area." } ]
            } }
        });
        let plan = crate::otp::gtfs_graphql::plan_result_from_json(body);

        let error = PlanResponseOk::from_otp("otp", TravelMode::Transit, plan, DistanceUnit::Miles)
            .expect_err("expected an error");
        assert_eq!(error.error.status_code, 400);
        // Out-of-bounds is how a caller knows to try another router
        assert_eq!(error.error.error_code, ErrorType::NoCoverageForArea as u32);
        assert!(error.error.message.contains("OUTSIDE_BOUNDS"));
    }

    #[test]
    fn maneuver_bearing() {
        let a = wkt!(LINESTRING(0. 0.,1. 0.,1. 1.));
        let b = wkt!(LINESTRING(1. 1., 0. 1., 0. 0.));

        assert_eq!(90, bearing_at_start(&a).unwrap());
        assert_eq!(0, bearing_at_end(&a).unwrap());

        assert_eq!(270, bearing_at_start(&b).unwrap());
        assert_eq!(180, bearing_at_end(&b).unwrap());
    }
}
