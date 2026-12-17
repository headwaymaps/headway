//
//  SearchResultItem.swift
//  maps.earth
//
//  Created by Michael Kirk on 2/5/24.
//

import CoreLocation
import Foundation
import PhoneNumberKit

let phoneNumberKit = PhoneNumberKit()

struct Place: Equatable, Hashable {
  var location: LngLat
  var bbox: BBox?
  var lng: Float64 {
    location.lng
  }
  var lat: Float64 {
    location.lat
  }
  var properties: PlaceProperties
  /// Whether only its name and location are known so far.
  var isPreview = false
}

extension Place {
  init(currentLocation: CLLocation) {
    let location = LngLat(coord: currentLocation.coordinate)
    let properties = PlaceProperties(
      gid: gidString(lngLat: location),
      name: "Current Location",
      label: "Current Location"
    )
    self.init(location: location, properties: properties)
  }

  init(location: CLLocation) {
    let lngLat = LngLat(coord: location.coordinate)
    let name = location.coordinate.formattedString(includeCardinalDirections: true)
    let properties = PlaceProperties(
      gid: gidString(lngLat: lngLat),
      name: name,
      label: name
    )
    self.init(location: lngLat, properties: properties)
  }

  init(previewOf kind: PlaceKind, at location: LngLat) {
    self.init(
      location: location,
      properties: PlaceProperties(
        gid: PlaceID.kind(kind, at: location).serialized, name: kind.name, label: kind.name),
      isPreview: true)
  }

  init(previewOfPinAt location: LngLat) {
    self.init(
      location: location,
      properties: PlaceProperties(
        gid: gidString(lngLat: location), name: "Dropped pin", label: "Dropped pin"),
      isPreview: true)
  }

  /// One of the places our tiles label. Nil for what isn't from OpenStreetMap.
  init?(previewOf name: String, tileFeatureID: Int, at location: LngLat) {
    guard let gid = Self.gid(tileFeatureID: tileFeatureID) else { return nil }
    self.init(
      location: location, properties: PlaceProperties(gid: gid, name: name, label: name),
      isPreview: true)
  }

  var isPin: Bool { gid == gidString(lngLat: location) }

  /// This place, with the address of what's around it.
  func addressed(like nearby: Place?) -> Place {
    var place = self
    place.isPreview = false
    if let nearby = nearby?.properties {
      place.properties.address = nearby.address
      place.properties.housenumber = nearby.housenumber
      place.properties.street = nearby.street
      place.properties.locality = nearby.locality
      place.properties.region = nearby.region
      place.properties.regionA = nearby.regionA
      place.properties.postalcode = nearby.postalcode
      place.properties.countryCode = nearby.countryCode
      place.properties.country = nearby.country
    }
    return place
  }
}

func gidString(lngLat: LngLat) -> String {
  "location-lnglat:\(lngLat.lng),\(lngLat.lat)"
}

enum PlaceID: Equatable, Hashable {
  case venue(gid: String)
  case lngLat(LngLat)
  /// One of a kind that was searched for, which the geocoder doesn't know.
  case kind(PlaceKind, at: LngLat)

  init?(pathComponents: inout IndexingIterator<[String]>) {
    guard let firstComponent = pathComponents.next() else {
      assertionFailure("expected at least one path component for PathID")
      return nil
    }

    if firstComponent == "_" {
      return nil
    }

    self = PlaceID(string: firstComponent)
  }

  /// Coordinate pairs are latitude first. A kind follows what was found by searching for it.
  init(string: String) {
    if let comma = string.lastIndex(of: ","),
      let kind = PlaceKind(rawValue: String(string[string.index(after: comma)...]))
    {
      let placeID = PlaceID(string: String(string[..<comma]))
      if case .lngLat(let location) = placeID {
        self = .kind(kind, at: location)
      } else {
        self = placeID
      }
      return
    }

    let fields = string.split(separator: ",")
    guard fields.count == 2, let first = Double(fields[0]), let second = Double(fields[1]) else {
      self = .venue(gid: string)
      return
    }

    self = .lngLat(LngLat(lng: second, lat: first))
  }

  var serialized: String {
    switch self {
    case .venue(let gid):
      return gid
    case .lngLat(let lngLat):
      return "\(lngLat.lat),\(lngLat.lng)"
    case .kind(let kind, let location):
      return "\(location.lat),\(location.lng),\(kind.rawValue)"
    }
  }
}

extension PlaceID: Codable {
  func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(self.serialized)
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    let string = try container.decode(String.self)
    self = PlaceID(string: string)
  }
}

extension Place: Identifiable {
  var id: PlaceID {
    PlaceID(string: self.properties.gid)
  }
}

extension Place {
  /// The gid of the place our tiles know as `tileFeatureID`.
  static func gid(tileFeatureID: Int) -> String? {
    guard let type = [1: "node", 2: "way", 3: "relation"][tileFeatureID % 10] else { return nil }
    return "openstreetmap:venue:\(type)/\(tileFeatureID / 10)"
  }

  /// Its id in our tiles, which end an OpenStreetMap id in a digit for the type.
  var tileFeatureID: Int? {
    let prefix = "openstreetmap:venue:"
    guard gid.hasPrefix(prefix) else { return nil }
    let fields = gid.dropFirst(prefix.count).split(separator: "/")
    guard fields.count == 2, let type = ["node": 1, "way": 2, "relation": 3][fields[0]],
      let number = Int(fields[1])
    else { return nil }
    return number * 10 + type
  }

  var gid: String { self.properties.gid }
  var name: String { self.properties.name }
  var label: String { self.properties.label }
  // matches weird spelling in api response
  var housenumber: String? { self.properties.housenumber }
  var street: String? { self.properties.street }
  var locality: String? { self.properties.locality }
  var region: String? { self.properties.region }
  var regionA: String? { self.properties.regionA }
  /// The city or region containing this place, e.g. "Boise, Idaho".
  var area: String? {
    let parts = [locality, region].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: ", ")
  }
  // matches weird spelling in api response
  var postalcode: String? { self.properties.postalcode }
  // This might be broken due to camelCase vs snake_case
  var countryCode: String? { self.properties.countryCode }
  var country: String? { self.properties.country }

  var websiteURL: URL? {
    guard let urlString = self.properties.addendum?.osm?.website else {
      return nil
    }
    return URL(string: urlString)
  }

  /// For calling the place, when it lists a number.
  var phoneURL: URL? {
    phoneNumber.flatMap { URL(string: "tel://\(phoneNumberKit.format($0, toType: .e164))") }
  }

  var phoneNumber: PhoneNumber? {
    guard let rawPhone = self.properties.addendum?.osm?.phone else {
      return nil
    }
    do {
      return try? phoneNumberKit.parse(rawPhone)
    }

  }
  var openingHours: String? { self.properties.addendum?.osm?.openingHours }
}

struct PlaceProperties: Codable, Equatable, Hashable {
  //  var id: String
  var gid: String
  var name: String
  var label: String
  var address: String?
  // matches weird spelling in api response
  var housenumber: String?
  var street: String?
  var locality: String?
  var region: String?
  /// The region's abbreviation, like "MO".
  var regionA: String?
  // matches weird spelling in api response
  var postalcode: String?
  var countryCode: String?
  var addendum: Addendum?
  var country: String?
  var layer: String?
}

struct Addendum: Codable, Equatable, Hashable {
  var osm: OSMAddendum?
}

struct OSMAddendum: Codable, Equatable, Hashable {
  var website: String?
  var phone: String?
  var openingHours: String?
}

extension Place: Decodable {
  private enum FeatureCodingKeys: String, CodingKey {
    case geometry
    case properties
    case bbox
  }

  init(from decoder: Decoder) throws {
    let featureContainer = try decoder.container(keyedBy: FeatureCodingKeys.self)
    self.bbox = try featureContainer.decodeIfPresent(BBox.self, forKey: .bbox)
    self.location = try featureContainer.decode(LngLat.self, forKey: .geometry)
    self.properties = try featureContainer.decode(PlaceProperties.self, forKey: .properties)
  }
}

extension CLLocationCoordinate2D {
  func formattedString(includeCardinalDirections: Bool = false) -> String {
    let latitudeDegrees = fabs(latitude)
    let latitudeDirection = latitude >= 0 ? "N" : "S"

    let longitudeDegrees = fabs(longitude)
    let longitudeDirection = longitude >= 0 ? "E" : "W"

    if includeCardinalDirections {
      return String(
        format: "%.6f° %@, %.6f° %@", latitudeDegrees, latitudeDirection, longitudeDegrees,
        longitudeDirection)
    } else {
      return String(format: "%.6f°, %.6f°", latitudeDegrees, longitudeDegrees)
    }
  }
}
