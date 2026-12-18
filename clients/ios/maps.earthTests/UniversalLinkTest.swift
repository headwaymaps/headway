//
//  UniversalLinkTest.swift
//  maps.earthTests
//
//  Created by Michael Kirk on 6/4/24.
//

import XCTest

@testable import maps_earth

final class UniversalLinkTest: XCTestCase {
  func testRoot() throws {
    do {
      let url = URL(string: "https://maps.earth")!
      XCTAssertEqual(UniversalLink(url: url)!, .home(viewport: nil))
    }

    do {
      let url = URL(string: "https://maps.earth/")!
      XCTAssertEqual(UniversalLink(url: url)!, .home(viewport: nil))
    }
  }

  func testRootWithViewport() throws {
    let url = URL(string: "https://maps.earth/#map=12.5/47.6/-122.3")!
    let expected = UniversalLink.home(
      viewport: MapViewport(center: LngLat(lng: -122.3, lat: 47.6), zoom: 12.5))
    XCTAssertEqual(UniversalLink(url: url)!, expected)
    XCTAssertEqual(url, expected.url)
  }

  func testRootWithRotatedViewport() throws {
    let url = URL(string: "https://maps.earth/#map=12.5/47.6/-122.3/45/30")!
    let expected = UniversalLink.home(
      viewport: MapViewport(
        center: LngLat(lng: -122.3, lat: 47.6), zoom: 12.5, bearing: 45, pitch: 30))
    XCTAssertEqual(UniversalLink(url: url)!, expected)
    XCTAssertEqual(url, expected.url)
  }

  func testRootWithMalformedViewport() throws {
    let url = URL(string: "https://maps.earth/#map=12.5/47.6")!
    XCTAssertEqual(UniversalLink(url: url)!, .home(viewport: nil))
  }

  func testPlaceWithVenueID() throws {
    // Place Details (Fremont Troll)
    let url = URL(string: "https://maps.earth/place/openstreetmap%3Avenue%3Anode%2F2485251324")!
    let expected = UniversalLink.place(
      placeID: .venue(gid: "openstreetmap:venue:node/2485251324"))
    XCTAssertEqual(UniversalLink(url: url)!, expected)
  }

  func testPlaceWithLatLon() throws {
    // Place Details (Somewhere in Redmond)
    let url = URL(string: "https://maps.earth/place/47.6,-122.1")!
    let expected = UniversalLink.place(placeID: .lngLat(LngLat(lng: -122.1, lat: 47.6)))
    XCTAssertEqual(UniversalLink(url: url)!, expected)
  }

  func testDirectionsWithVenueIDs() throws {
    let url = URL(
      string:
        "https://maps.earth/directions/bicycle/openstreetmap%3Avenue%3Anode%2F2485251324/47.6,-122.1"
    )!
    let expected = UniversalLink.directions(
      travelMode: .bike,
      from: .lngLat(LngLat(lng: -122.1, lat: 47.6)),
      to: .venue(gid: "openstreetmap:venue:node/2485251324")
    )
    XCTAssertEqual(UniversalLink(url: url)!, expected)
  }

  func testDirectionsWithLonLat() throws {
    let url = URL(
      string:
        "https://maps.earth/directions/bicycle/openstreetmap%3Avenue%3Anode%2F2485251324/47.6,-122.1"
    )!
    let expected = UniversalLink.directions(
      travelMode: .bike,
      from: .lngLat(LngLat(lng: -122.1, lat: 47.6)),
      to: .venue(gid: "openstreetmap:venue:node/2485251324")
    )
    XCTAssertEqual(UniversalLink(url: url)!, expected)
  }

  func testDirectionsThroughStops() throws {
    let url = URL(
      string:
        "https://maps.earth/directions/bicycle/openstreetmap%3Avenue%3Anode%2F2485251324/47.6,-122.1?via=47.61,-122.34;openstreetmap:venue:way/12903132"
    )!
    let expected = UniversalLink.directions(
      travelMode: .bike,
      from: .lngLat(LngLat(lng: -122.1, lat: 47.6)),
      vias: [
        .lngLat(LngLat(lng: -122.34, lat: 47.61)),
        .venue(gid: "openstreetmap:venue:way/12903132"),
      ],
      to: .venue(gid: "openstreetmap:venue:node/2485251324")
    )
    XCTAssertEqual(UniversalLink(url: url)!, expected)
    XCTAssertEqual(UniversalLink(url: expected.url)!, expected)
  }

  func testDirectionsNoOrigin() throws {
    // Directions (unspecified place to Fremont Troll):
    let url = URL(
      string: "https://maps.earth/directions/bicycle/openstreetmap%3Avenue%3Anode%2F2485251324/_")!
    let expected = UniversalLink.directions(
      travelMode: .bike,
      from: nil,
      to: .venue(gid: "openstreetmap:venue:node/2485251324")
    )
    XCTAssertEqual(UniversalLink(url: url)!, expected)
  }

  func testDirectionsNoDestination() throws {
    // Directions (Space Needle to unspecified place):
    let url = URL(
      string: "https://maps.earth/directions/bicycle/_/openstreetmap%3Avenue%3Away%2F12903132")!
    let expected = UniversalLink.directions(
      travelMode: .bike,
      from: .venue(gid: "openstreetmap:venue:way/12903132"),
      to: nil
    )
    XCTAssertEqual(UniversalLink(url: url)!, expected)
  }

  func testUrlForPlace_osm_venue_node() throws {
    // Note that the maps.earth web app unnecessarily escapes the ":" from the path portion. This distinction is insignificant.
    // It is significant, however, that they both escape the "/" between node and the node id
    let url = URL(string: "https://maps.earth/place/openstreetmap:venue:node%2F2485251324")!
    let link = UniversalLink(url: url)!
    XCTAssertEqual(url, link.url)
  }

  func testUrlForPlace_oa_address_us_wa_king() throws {
    // Note that the maps.earth web app unnecessarily escapes the ":" from the path portion. This distinction is insignificant.
    // It is significant, however, that they both escape the "/" between node and the node id
    let url = URL(
      string: "https://maps.earth/place/openaddresses:address:us%2Fwa%2Fking:fb5f1693e02e7b67")!
    let link = UniversalLink(url: url)!
    XCTAssertEqual(url, link.url)
  }

  func testUrlForDirections() throws {
    let url = URL(
      string:
        "https://maps.earth/directions/bicycle/openstreetmap:venue:node%2F2485251324/47.6,-122.1")!
    let link = UniversalLink(url: url)!
    XCTAssertEqual(url, link.url)
  }

  func testUrlForDirectionsWithMissingFrom() throws {
    let url = URL(
      string: "https://maps.earth/directions/bicycle/openstreetmap:venue:node%2F2485251324/_")!
    let link = UniversalLink(url: url)!
    XCTAssertEqual(url, link.url)
  }
}
