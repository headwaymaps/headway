//
//  TripPlanClient.swift
//  maps.earth
//
//  Created by Michael Kirk on 3/5/24.
//

import FerrostarCore
import FerrostarCoreFFI
import Foundation
import MapLibre
import MapboxDirections

/// A transit ride, as travelmux describes it.
struct TransitLeg: Decodable {
  /// What kind of vehicle this ride is on. The leg's own `mode` is always `.transit`.
  var vehicleMode: TransitVehicleMode?
  var route: TransitRoute?
  var agencyName: String?
  var headsign: String?

  /// Whether the leg's times reflect real-time data, rather than just the schedule.
  var realTime: Bool

  /// What `/vehicle_positions` keys vehicles by. Only good for the life of the plan it came in:
  /// OTP renumbers patterns whenever the transit data is rebuilt.
  var patternCode: String?

  /// The whole shape the pattern runs, as an encoded polyline. The leg's own geometry is the
  /// slice of this the rider is aboard for.
  var patternGeometry: String?

  /// Every ordinary stop on the portion of the pattern the rider travels, in order.
  var riddenStops: String?

  /// How many stops the ride goes before the rider gets off, counting that one.
  var stopCount: Int?

  /// The stops beyond the ridden portion, packed the same way.
  var contextStops: String?

  /// Where the rider boards and alights, packed the same way.
  var onOffStops: String?
}

struct TransitRoute: Decodable {
  var shortName: String?
  var longName: String?
  /// An RRGGBB hex color, without a leading "#"
  var color: String?
  /// An RRGGBB hex color, without a leading "#", legible on `color`. Present whenever `color` is.
  var textColor: String? = nil
  /// The short name where there's little room: "D" for "Metro D Line". Present whenever
  /// `shortName` is.
  var compactName: String? = nil
}

extension TransitLeg {
  var routeSummaryName: String {
    route?.shortName ?? route?.longName ?? ""
  }
}

struct NonTransitLeg {
  let maneuvers: [Maneuver]
  let substantialStreetNames: [String]
  /// Only for legs OTP planned.
  let elevation: LegElevation?
  /// The stops on the way, in order.
  let stops: [LegStop]
}

extension NonTransitLeg: Decodable {
  private enum CodingKeys: String, CodingKey {
    case maneuvers
    case substantialStreetNames
    case elevation
    case stops
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    maneuvers = try container.decode([Maneuver].self, forKey: .maneuvers)
    substantialStreetNames = try container.decode([String].self, forKey: .substantialStreetNames)
    elevation = try container.decodeIfPresent(LegElevation.self, forKey: .elevation)
    // Left out when there are none.
    stops = try container.decodeIfPresent([LegStop].self, forKey: .stops) ?? []
  }
}

/// A stop on the way, by how far along the leg it is.
struct LegStop: Decodable {
  let distanceMeters: Double
  let durationSeconds: Double
}

enum ModeLeg {
  case transit(TransitLeg)
  case nonTransit(NonTransitLeg)
}

struct ItineraryLeg {
  var geometry: String
  var fromPlace: TripPlace
  var toPlace: TripPlace
  var startTime: Date
  var endTime: Date
  var mode: TravelMode
  var modeLeg: ModeLeg

  var transitLeg: TransitLeg? {
    guard case .transit(let transitLeg) = self.modeLeg else {
      return nil
    }
    return transitLeg
  }
}

extension TripPlace: Decodable {
  private enum CodingKeys: String, CodingKey {
    case location
    case name
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let name = try container.decodeIfPresent(String.self, forKey: .name)
    let location = try container.decode(LonLatPair.self, forKey: .location)
    self.init(location: location.lngLat, name: name)
  }
}

extension ItineraryLeg: Decodable {
  private enum CodingKeys: String, CodingKey {
    case geometry
    case mode
    case nonTransitLeg
    case transitLeg
    case fromPlace
    case toPlace
    case startTime
    case endTime
  }

  // Decode from an array format
  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let geometry = try container.decode(String.self, forKey: .geometry)
    let mode = try container.decode(TravelMode.self, forKey: .mode)

    let fromPlace = try container.decode(TripPlace.self, forKey: .fromPlace)
    let toPlace = try container.decode(TripPlace.self, forKey: .toPlace)

    let startTime = try container.decode(Date.self, forKey: .startTime)
    let endTime = try container.decode(Date.self, forKey: .endTime)

    let modeLeg: ModeLeg
    if let nonTransitLeg = try container.decodeIfPresent(NonTransitLeg.self, forKey: .nonTransitLeg)
    {
      modeLeg = .nonTransit(nonTransitLeg)
    } else {
      let transitLeg = try container.decode(TransitLeg.self, forKey: .transitLeg)
      modeLeg = .transit(transitLeg)
    }

    self.init(
      geometry: geometry, fromPlace: fromPlace, toPlace: toPlace, startTime: startTime,
      endTime: endTime, mode: mode, modeLeg: modeLeg)
  }
}

extension Date {
  init(millisSince1970 millis: UInt64) {
    self.init(timeIntervalSince1970: Double(millis) / 1000)
  }
}

enum DistanceUnit: String, Decodable, Encodable {
  case miles
  case meters
  case kilometers

  func toLengthFormatterUnit() -> LengthFormatter.Unit {
    switch self {
    case .miles:
      .mile
    case .meters:
      .meter
    case .kilometers:
      .kilometer
    }
  }

  func toUnit() -> UnitLength {
    switch self {
    case .miles:
      .miles
    case .meters:
      .meters
    case .kilometers:
      .kilometers
    }
  }
}

struct Itinerary: Decodable {
  var mode: TravelMode
  var durationSeconds: Float64
  var startTime: Date
  var endTime: Date
  var distanceMeters: Float64
  var bounds: Bounds
  var legs: [ItineraryLeg]
  /// Which cycling objectives this route is the best answer to. Absent for every other mode.
  var routePreferences: [BikeRoutePreference]?
  /// Equal for itineraries riding transit between the same stops in the same order. Opaque.
  /// Absent from an itinerary with no transit leg, like an all-walking one.
  var tripKey: String?
}

/// A cycling objective travelmux asked OTP to optimize for.
enum BikeRoutePreference: String, Decodable, Hashable {
  case quieter
  case faster
}

//  "bounds": {
//    "min": [
//      -122.349926,
//      47.575601
//    ],
//    "max": [
//      -122.336014,
//      47.652747
//    ]
//  },
struct Bounds {
  var min: LngLat
  var max: LngLat
}

extension Bounds: Decodable {
  private enum CodingKeys: String, CodingKey {
    case min
    case max
  }

  // Decode from an array format
  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let minCoords = try container.decode([Float64].self, forKey: .min)
    let maxCoords = try container.decode([Float64].self, forKey: .max)

    self.min = LngLat(lng: minCoords[0], lat: minCoords[1])
    self.max = LngLat(lng: maxCoords[0], lat: maxCoords[1])
  }
}

extension Bounds {
  init?(lngLats: [LngLat]) {
    var iter = lngLats.makeIterator()
    guard let first = iter.next() else {
      return nil
    }
    self.min = first
    self.max = first

    for coord in iter {
      self.extend(lngLat: coord)
    }
  }

  init(bbox: BBox) {
    self.init(min: bbox.min, max: bbox.max)
  }

  init(mlnCoordinateBounds: MLNCoordinateBounds) {
    self.init(
      min: LngLat(coord: mlnCoordinateBounds.sw), max: LngLat(coord: mlnCoordinateBounds.ne))
  }

  mutating func extend(lngLat: LngLat) {
    if lngLat.lng < self.min.lng {
      self.min.lng = lngLat.lng
    }
    if lngLat.lng > self.max.lng {
      self.max.lng = lngLat.lng
    }
    if lngLat.lat < self.min.lat {
      self.min.lat = lngLat.lat
    }
    if lngLat.lat > self.max.lat {
      self.max.lat = lngLat.lat
    }
  }
}

// At some point we might want to abstract this, but Valhalla's ManeuverType seems strictly more precise than OTP's
typealias ManeuverType = ValhallaManeuverType

struct Maneuver: Decodable {
  //  var begin_shape_index: Int
  //  var end_shape_index: Int
  //  var cost: Float64

  // TODO?
  // // For Valhalla this would always be the same as the trip Mode
  // // For OTP transit routing this will be a combination of the transit modes and
  // // the connecting mode (either walking or biking)
  // var mode: TravelMode

  // Always present for valhalla directions, but currently nil for OTP
  var instruction: String?

  //  var length: Float64
  //  var time: Float64
  //  var travel_mode: String
  //  var travel_type: String

  // 2
  var type: ManeuverType

  // "Walk south on the walkway."
  // var verbalPreTransitionInstruction: String?

  // "Continue for 200 feet."
  /// Empty for final maneuver
  /// verbal_post_transition_instruction
  var verbalPostTransitionInstruction: String?

  // "Walk south.
  //  var verbal_succinct_transition_instruction: String

  /// Where the maneuver happens.
  var startPoint: LonLatPair
}

struct TripPlanErrorResponse: Decodable, Error {
  var error: TripPlanError
}

struct TripPlanError: Decodable, Error {
  var message: String
  var errorCode: TripPlanErrorCode
  var statusCode: UInt16
  /// For `.transitUnsupportedArea`: the areas that do have transit.
  var transitAreas: [TransitArea]
  /// For `.transitUnsupportedArea`: the ends of the trip outside every transit area.
  var uncoveredPlaces: [TripEnd]

  enum CodingKeys: CodingKey {
    case message, errorCode, statusCode, transitAreas, uncoveredPlaces
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    message = try container.decode(String.self, forKey: .message)
    errorCode = try container.decode(TripPlanErrorCode.self, forKey: .errorCode)
    statusCode = try container.decode(UInt16.self, forKey: .statusCode)
    transitAreas = try container.decodeIfPresent([TransitArea].self, forKey: .transitAreas) ?? []
    uncoveredPlaces =
      try container.decodeIfPresent([TripEnd].self, forKey: .uncoveredPlaces) ?? []
  }
}

struct TransitArea: Decodable, Equatable {
  var name: String
}

enum TripEnd: String, Decodable, Equatable {
  case from
  case to
}

enum TripPlanErrorCode: Equatable {
  case transitUnsupportedArea
  case tooFarForDirections
  case other(UInt32)
  init(rawValue: UInt32) {
    switch rawValue {
    case 1701:
      self = .transitUnsupportedArea
    case 2154:
      self = .tooFarForDirections
    default:
      self = .other(rawValue)
    }
  }
}

extension TripPlanErrorCode: Decodable {
  init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    let decodedValue = try container.decode(UInt32.self)
    self.init(rawValue: decodedValue)
  }
}

extension TripPlanError: LocalizedError {
  var errorDescription: String? {
    switch errorCode {
    case .tooFarForDirections:
      fallthrough
    default:
      return "Error getting directions — \(message)"
    }
  }
}

struct TripPlanResponse: Decodable {
  var itineraries: [Itinerary]
}

enum TravelMode: String, Codable, Equatable {
  case walk = "WALK"
  case bike = "BICYCLE"
  case car = "CAR"
  case transit = "TRANSIT"

  var emoji: String {
    switch self {
    case .walk: "🚶‍♀️"
    case .bike: "🚲"
    case .car: "🚙"
    case .transit: TransitVehicleMode.transit.emoji
    }
  }

  /// The SF Symbol standing for this way of getting around.
  var systemImage: String {
    switch self {
    case .transit: "tram.fill"
    case .car: "car.fill"
    case .bike: "bicycle"
    case .walk: "figure.walk"
    }
  }
}

protocol TripPlanClient {
  typealias RealClient = TripPlanNetworkClient
  typealias MockClient = TripPlanMockClient

  func query(
    from: Place, vias: [Place], to: Place, modes: [TravelMode],
    measurementSystem: MeasurementSystem, tripDate: TripDateMode
  )
    async throws -> Result<
      [Trip], TripPlanError
    >

  func elevation(polyline: String) async throws -> Result<ElevationProfile, TripPlanError>
}

struct TripPlanMockClient: TripPlanClient {
  func query(
    from: Place, vias: [Place], to: Place, modes: [TravelMode],
    measurementSystem: MeasurementSystem, tripDate: TripDateMode
  )
    async throws -> Result<
      [Trip], TripPlanError
    >
  {
    .success(FixtureData.bikeTrips)
  }

  func elevation(polyline: String) async throws -> Result<ElevationProfile, TripPlanError> {
    .success(FixtureData.elevationProfile)
  }
}

struct TripPlanNetworkClient: TripPlanClient {
  let config = AppConfig()

  struct QueryParams {
    /// A wall clock time, which travelmux resolves in the timezone of the trip.
    static var dateTimeFormatter: DateFormatter = {
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
      return formatter
    }()

    var from: LngLat
    var vias: [LngLat]
    var to: LngLat
    var modes: [TravelMode]
    var measurementSystem: MeasurementSystem
    var tripDate: TripDateMode

    var asQueryItems: [URLQueryItem] {
      assert(!modes.isEmpty)

      let preferredDistanceUnits =
        switch measurementSystem {
        case .metric: "kilometers"
        case .imperial: "miles"
        }

      var queryItems = [
        URLQueryItem(name: "fromPlace", value: "\(from.lng),\(from.lat)"),
        URLQueryItem(name: "toPlace", value: "\(to.lng),\(to.lat)"),
        // Repeat departures of the same trip are collapsed into one row, so ask for enough that
        // several genuinely different trips survive.
        URLQueryItem(name: "numItineraries", value: modes[0] == .transit ? "10" : "5"),
        URLQueryItem(name: "mode", value: modes.map { $0.rawValue }.joined(separator: ",")),
        URLQueryItem(name: "preferredDistanceUnits", value: preferredDistanceUnits),
      ]
      if !vias.isEmpty {
        queryItems.append(
          URLQueryItem(
            name: "viaPlaces", value: vias.map { "\($0.lng),\($0.lat)" }.joined(separator: ";")))
      }

      if modes[0] == .transit {
        switch tripDate {
        case .departNow:
          break
        case .departAt(let date):
          // dateTime=2024-04-24T16%3A50
          queryItems.append(
            URLQueryItem(name: "dateTime", value: Self.dateTimeFormatter.string(from: date)))
        case .arriveBy(let date):
          // dateTime=2024-04-24T16%3A50&arriveBy=true
          queryItems.append(
            URLQueryItem(name: "dateTime", value: Self.dateTimeFormatter.string(from: date)))
          queryItems.append(URLQueryItem(name: "arriveBy", value: "true"))
        }
      }

      return queryItems
    }
  }

  func query(
    from: Place, vias: [Place], to: Place, modes: [TravelMode],
    measurementSystem: MeasurementSystem, tripDate: TripDateMode
  )
    async throws -> Result<
      [Trip], TripPlanError
    >
  {
    let params = Self.QueryParams(
      from: from.location, vias: vias.map(\.location), to: to.location, modes: modes,
      measurementSystem: measurementSystem, tripDate: tripDate)

    // URL: https://maps.earth/travelmux/v8/plan?fromPlace=-122.339414%2C47.575837&toPlace=-122.312892%2C47.622687&numItineraries=5&mode=TRANSIT&preferredDistanceUnits=miles
    let url = AppConfig().travelmuxEndpoint.appending(path: "plan").appending(
      queryItems: params.asQueryItems)

    print("travelmux assembled url: \(url)")

    let result: Result<[Trip], TripPlanErrorResponse> = try await fetchData(from: url).map {
      (response: TripPlanResponse) in
      response.itineraries.map { itinerary in
        Trip(itinerary: itinerary, from: from, vias: vias, to: to)
      }
    }
    return result.mapError { $0.error }
  }

  func elevation(polyline: String) async throws -> Result<ElevationProfile, TripPlanError> {
    let queryItems = [URLQueryItem(name: "path", value: polyline)]
    let url = AppConfig().travelmuxEndpoint.appending(path: "elevation").appending(
      queryItems: queryItems)
    return try await fetchData(from: url).mapError { (err: TripPlanErrorResponse) in err.error }
  }

  internal func fetchData<T: Decodable, E: Decodable>(from url: URL) async throws -> Result<T, E> {
    let (data, response) = try await URLSession.shared.data(from: url)
    let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
    return try Self.decode(data: data, statusCode: statusCode)
  }

  /// Read a travelmux response, given the body and the status it arrived with.
  ///
  /// Separated from the fetching so it can be tested without a server, and because what to do
  /// with a body depends only on these two things.
  internal static func decode<T: Decodable, E: Decodable>(data: Data, statusCode: Int) throws
    -> Result<T, E>
  {
    guard statusCode == 200 else {
      // travelmux describes its own failures in JSON. Anything else came from something in
      // front of it - nginx serves an HTML page when it can't reach the service at all - and
      // decoding that as an error type reports a corrupt payload instead of the outage it is.
      guard let decoded = try? JSONDecoder.travelmux.decode(E.self, from: data) else {
        throw TripPlanServerError(statusCode: statusCode, body: data)
      }
      return .failure(decoded)
    }

    return .success(try JSONDecoder.travelmux.decode(T.self, from: data))
  }
}

/// A response that didn't come from travelmux, or didn't come out as travelmux describes its
/// errors - a gateway timing out, a proxy's error page, an empty body.
struct TripPlanServerError: Error, CustomStringConvertible {
  let statusCode: Int
  let body: Data

  var description: String {
    let snippet = String(decoding: body.prefix(200), as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !snippet.isEmpty else {
      return "travelmux returned \(statusCode) with an empty body"
    }
    return "travelmux returned \(statusCode), and the body wasn't the JSON error it should be: "
      + snippet
  }
}

struct TripPlanClientFerrostarAdapter {
  let tripPlanNetworkClient: TripPlanNetworkClient
  let travelMode: TravelMode
  let measurementSystem: MeasurementSystem
}

struct TripPlanNoWaypointsError: Error {}

extension TripPlanClientFerrostarAdapter: CustomRouteProvider {
  func getRoutes(
    userLocation: FerrostarCoreFFI.UserLocation, waypoints: [FerrostarCoreFFI.Waypoint]
  ) async throws -> [FerrostarCoreFFI.Route] {
    // The waypoints not yet reached: any vias still ahead, then the destination.
    guard let toWaypoint = waypoints.last else {
      throw TripPlanNoWaypointsError()
    }
    // TODO: handle destinationName
    let to = Place(location: toWaypoint.coordinate.lngLat.asCLLocation)
    let from = Place(currentLocation: userLocation.clLocation)
    let vias = waypoints.dropLast().map(\.coordinate.lngLat)

    let routes = try await DirectionsService().routes(
      from: from, vias: vias, to: to, mode: self.travelMode, transitWithBike: false)
    return routes.map { FerrostarCoreFFI.Route(mapboxRoute: $0) }
  }
}

extension GeographicCoordinate {
  var lngLat: LngLat {
    LngLat(lng: self.lng, lat: self.lat)
  }
}
