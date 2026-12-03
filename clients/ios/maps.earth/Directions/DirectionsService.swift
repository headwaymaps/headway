//
//  DirectionsService.swift
//  maps.earth
//
//  Created by Michael Kirk on 5/20/24.
//

import MapboxDirections
import MapboxDirectionsObjc

struct DirectionsService {
  @MainActor
  var mlnDirections: Directions {
    Env.current.mlnDirections
  }
  enum DirectionsError: Error {
    case noneFound
  }

  @MainActor
  func routes(from: Place, vias: [LngLat], to: Place, mode: TravelMode, transitWithBike: Bool)
    async throws -> [Route]
  {
    let options = routeOptions(
      from: from, vias: vias, to: to, mode: mode, transitWithBike: transitWithBike)

    print(
      "[\(type(of:self))] Calculating directions with URL: \(mlnDirections.url(forCalculating: options))"
    )

    return try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<[Route], any Error>) in
      self.mlnDirections.calculate(options) {
        (waypoints: [Waypoint]?, routes: [Route]?, error: NSError?) -> Void in
        if let error = error {
          return continuation.resume(throwing: error)
        }

        guard let routes = routes else {
          assertionFailure("routes was unexpectedly nil")
          return continuation.resume(throwing: DirectionsError.noneFound)
        }

        continuation.resume(returning: routes)
      }
    }
  }

  /// - Parameters:
  ///   - tripIdx: Try to match this trip. This is a hack. We have a trips API and a Directions API.
  ///                    In theory they should correspond to the same Route, but the API formats are different.
  func route(
    from: Place, vias: [LngLat], to: Place, mode: TravelMode, transitWithBike: Bool, tripIdx: Int
  )
    async throws -> Route
  {
    let routes = try await self.routes(
      from: from, vias: vias, to: to, mode: mode, transitWithBike: transitWithBike)

    guard let route = routes[getOrNil: tripIdx] else {
      assertionFailure("route at idx was unexpectedly nil")
      guard let firstRoute = routes.first else {
        throw DirectionsError.noneFound
      }
      return firstRoute
    }

    return route
  }

  @MainActor
  private func routeOptions(
    from: Place, vias: [LngLat], to: Place, mode: TravelMode, transitWithBike: Bool
  )
    -> RouteOptions
  {
    let waypoints = [from, to].map { Waypoint(location: $0.location.asCLLocation, name: $0.name) }

    let options: RouteOptions
    let profileIdentifier = mode.asMBDirectionsProfileIdentifier
    if mlnDirections == Env.current.travelmuxDirectionsService {
      var modes = [mode]
      if transitWithBike {
        assert(mode == .transit)
        modes.append(.bike)
      }
      let travelmuxOptions = TravelmuxRouteOptions(
        waypoints: waypoints, profileIdentifier: profileIdentifier)
      travelmuxOptions.modes = modes
      travelmuxOptions.vias = vias
      options = travelmuxOptions
    } else if mlnDirections == Env.current.valhallaDirectionsService {
      assert(vias.isEmpty, "only travelmux routes through vias")
      options = ValhallaRouteOptions(
        waypoints: waypoints, profileIdentifier: profileIdentifier)
    } else if mlnDirections == Env.current.mapboxDirectionsService {
      assert(vias.isEmpty, "only travelmux routes through vias")
      options = RouteOptions(waypoints: waypoints, profileIdentifier: profileIdentifier)
    } else {
      fatalError("unknown directions service: \(String(describing: mlnDirections))")
    }
    options.shapeFormat = .polyline6
    options.attributeOptions = []

    return options
  }
}

extension TravelMode {
  var asMBDirectionsProfileIdentifier: MBDirectionsProfileIdentifier {
    switch self {
    case .bike:
      return MBDirectionsProfileIdentifier.cycling
    case .car:
      return MBDirectionsProfileIdentifier.automobile
    case .walk:
      return MBDirectionsProfileIdentifier.walking
    case .transit:
      assertionFailure("MBDirections not supported for transit")
      return MBDirectionsProfileIdentifier.walking
    }
  }
}

class ValhallaRouteOptions: RouteOptions {
  // A whole URL, not just a path: `Directions` only takes a host, so it would otherwise send
  // requests over https to the default port, wherever the server actually is.
  override var path: String {
    AppConfig().valhallaEndpoint.absoluteString
  }

  open override var params: [URLQueryItem] {
    let from = LngLat(coord: self.waypoints[0].coordinate)
    let to = LngLat(coord: self.waypoints[1].coordinate)

    let mode: String
    switch self.profileIdentifier {
    case .automobile, .automobileAvoidingTraffic:
      mode = "auto"
    case .cycling:
      mode = "bicycle"
    case .walking:
      mode = "pedestrian"
    default:
      assertionFailure("unexpected mode")
      mode = "auto"
    }

    let units =
      switch self.distanceMeasurementSystem {
      case .imperial:
        DistanceUnit.miles
      case .metric:
        DistanceUnit.kilometers
      }

    struct ValhallaParams: Codable {
      struct LatLon: Codable {
        let lat: Double
        let lon: Double
        init(lngLat: LngLat) {
          lat = lngLat.lat
          lon = lngLat.lng
        }
      }

      let locations: [LatLon]
      let costing: String
      let units: DistanceUnit
      let format: String
      let banner_instructions: Bool
      let voice_instructions: Bool
    }

    // `voice_instructions` false for now - it's crashing due to a missing non-optional (in Swift, anway) `ssml` field
    // let ssmlText = json["ssmlAnnouncement"] as! String
    let valhallaParams = ValhallaParams(
      locations: [.init(lngLat: from), .init(lngLat: to)],
      costing: mode,
      units: units,
      format: "osrm",
      banner_instructions: true,
      voice_instructions: false
    )
    let jsonParams = String(bytes: try! JSONEncoder().encode(valhallaParams), encoding: .utf8)!
    // print("jsonParams: \(jsonParams)")

    var params: [URLQueryItem] = []
    params.append(URLQueryItem(name: "json", value: jsonParams))

    return params
  }
}

class TravelmuxRouteOptions: RouteOptions {
  // A whole URL, not just a path: `Directions` only takes a host, so it would otherwise send
  // requests over https to the default port, wherever the server actually is.
  override var path: String {
    AppConfig().travelmuxEndpoint.appending(path: "directions").absoluteString
  }

  var modes: [TravelMode] = []
  /// Passed through rather than as waypoints: each waypoint would start a leg of its own, but
  /// travelmux plans the trip as one leg.
  var vias: [LngLat] = []

  open override var params: [URLQueryItem] {
    assert(!modes.isEmpty)

    let from = LngLat(coord: self.waypoints[0].coordinate)
    let to = LngLat(coord: self.waypoints[1].coordinate)

    let params = TripPlanClient.RealClient.QueryParams(
      from: from, vias: vias, to: to, modes: self.modes,
      measurementSystem: self.distanceMeasurementSystem, tripDate: .departNow)
    return params.asQueryItems
  }

  override func copy(with zone: NSZone? = nil) -> Any {
    let options = super.copy(with: zone) as! TravelmuxRouteOptions
    options.modes = self.modes
    options.vias = self.vias
    return options
  }
}

extension URL {
  func replacingLastPathComponent(with newComponent: String) -> URL {
    var url = self.deletingLastPathComponent()
    url.append(path: newComponent, directoryHint: .notDirectory)
    return url
  }
}
