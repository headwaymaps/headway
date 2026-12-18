//
//  GeocodeClient.swift
//  maps.earth
//
//  Created by Michael Kirk on 2/5/24.
//

import CoreLocation
import Foundation
import MapLibre

private let logger = FileLogger()

struct GeocodeClient {
  enum Endpoint {
    var config: AppConfig {
      AppConfig()
    }

    case autocomplete(text: String, focus: LngLat?)
    case place(PlaceID)

    var url: URL {
      let baseURL = config.peliasEndpoint.appendingPathComponent(self.path)
      var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
      components.queryItems = queryItems
      return components.url!
    }

    var path: String {
      switch self {
      case .autocomplete:
        return "autocomplete"
      case .place(.venue):
        return "place"
      case .place(.lngLat), .place(.kind):
        return "reverse"
      }
    }

    var queryItems: [URLQueryItem]? {
      switch self {
      case .autocomplete(let text, let focus):
        var queryParams = [URLQueryItem(name: "text", value: text)]
        if let focus = focus {
          queryParams.append(URLQueryItem(name: "focus.point.lon", value: String(focus.lng)))
          queryParams.append(URLQueryItem(name: "focus.point.lat", value: String(focus.lat)))
        }
        return queryParams
      case .place(let placeId):
        switch placeId {
        case .venue:
          return [URLQueryItem(name: "ids", value: placeId.serialized)]
        case .lngLat(let lngLat), .kind(_, at: let lngLat):
          return [
            URLQueryItem(name: "point.lat", value: String(lngLat.lat)),
            URLQueryItem(name: "point.lon", value: String(lngLat.lng)),
            URLQueryItem(name: "boundary.circle.radius", value: "0.1"),
            URLQueryItem(name: "sources", value: "osm"),
          ]
        }
      }
    }
  }

  func autocomplete(text: String, focus: LngLat? = nil) async throws -> [Place] {
    assert(focus != nil, "missing focus. env set up?")
    let endpoint = Endpoint.autocomplete(text: text, focus: focus)
    let response = try await fetchData(from: endpoint.url)
    return response.places
  }

  func details(placeID: PlaceID) async throws -> Place? {
    let endpoint = Endpoint.place(placeID)
    let response = try await fetchData(from: endpoint.url)
    if case .venue = placeID {
      if response.places.count == 0 {
        logger.warning("placeID was not known to geocoder: \(String(describing: placeID))")
      } else {
        assert(response.places.count == 1)
      }
    }
    let place =
      response.places.first(where: { $0.properties.layer == "venue" }) ?? response.places.first
    if case .kind(let kind, let location) = placeID {
      return Place(previewOf: kind, at: location).addressed(like: place)
    }
    return place
  }

  /// All there is to know about `preview`, or as much as could be found.
  func details(of preview: Place) async -> Place {
    if preview.isPin {
      return await found(.lngLat(preview.location))
        ?? Place(location: preview.location.asCLLocation)
    }
    if let place = await found(preview.id) { return place }
    return preview.addressed(like: await found(.lngLat(preview.location)))
  }

  private func found(_ placeID: PlaceID) async -> Place? {
    do {
      return try await details(placeID: placeID)
    } catch {
      logger.error("error looking up \(placeID.serialized): \(error)")
      return nil
    }
  }

  private func fetchData(from url: URL) async throws -> AutocompleteResponse {
    print("GET \(url)")

    let (data, response) = try await URLSession.shared.data(from: url)

    guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
      throw URLError(.badServerResponse)
    }

    let decoder = JSONDecoder()
    // Pelias's conventions, like `country_code`.
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    let decodedResponse = try decoder.decode(AutocompleteResponse.self, from: data)
    return decodedResponse
  }
}

struct BBox: Equatable, Hashable {
  var top: Float64
  var right: Float64
  var bottom: Float64
  var left: Float64

  var min: LngLat {
    LngLat(lng: left, lat: bottom)
  }

  var max: LngLat {
    LngLat(lng: right, lat: top)
  }

  func covers(_ other: BBox) -> Bool {
    self.min.lng <= other.min.lng && self.max.lng >= other.max.lng && self.min.lat <= other.min.lat
      && self.max.lat >= other.max.lat
  }
}

extension BBox {
  init(mlnCoordinateBounds: MLNCoordinateBounds) {
    self.top = mlnCoordinateBounds.ne.latitude
    self.right = mlnCoordinateBounds.ne.longitude
    self.bottom = mlnCoordinateBounds.sw.latitude
    self.left = mlnCoordinateBounds.sw.longitude
  }

  func mlnCoordinateBounds() -> MLNCoordinateBounds {
    let ne = CLLocationCoordinate2D(latitude: self.top, longitude: self.right)
    let sw = CLLocationCoordinate2D(latitude: self.bottom, longitude: self.left)
    return MLNCoordinateBounds(sw: sw, ne: ne)
  }
}

extension BBox: Codable {
  // Decode from an array format [minLng, minLat, maxLng, maxLat]
  init(from decoder: Decoder) throws {
    var container = try decoder.unkeyedContainer()
    self.left = try container.decode(Float64.self)  // minLng
    self.bottom = try container.decode(Float64.self)  // minLat
    self.right = try container.decode(Float64.self)  // maxLng
    self.top = try container.decode(Float64.self)  // maxLat
  }

  // Encode to an array format [minLng, minLat, maxLng, maxLat]
  func encode(to encoder: Encoder) throws {
    var container = encoder.unkeyedContainer()
    try container.encode(left)  // minLng
    try container.encode(bottom)  // minLat
    try container.encode(right)  // maxLng
    try container.encode(top)  // maxLat
  }
}

extension BBox {
  init(bounds: Bounds) {
    self.init(
      top: bounds.max.lat, right: bounds.max.lng, bottom: bounds.min.lat, left: bounds.min.lng)
  }
}

struct PlaceResponse: Decodable {
  var bbox: BBox?
  private(set) var places: [Place] = []

  private enum CodingKeys: String, CodingKey {
    case bbox
    case features
  }

  init(from decoder: Decoder) throws {
    let featureCollectionContainer = try decoder.container(
      keyedBy: CodingKeys.self)
    self.bbox = try featureCollectionContainer.decodeIfPresent(BBox.self, forKey: .bbox)

    var featuresContainer = try featureCollectionContainer.nestedUnkeyedContainer(forKey: .features)
    while !featuresContainer.isAtEnd {
      let place = try featuresContainer.decode(Place.self)
      places.append(place)
    }
  }
}

typealias AutocompleteResponse = PlaceResponse
