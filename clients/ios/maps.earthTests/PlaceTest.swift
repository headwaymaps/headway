//
//  PlaceTest.swift
//  maps.earthTests
//
//  Created by Michael Kirk on 2/6/24.
//

import XCTest

@testable import maps_earth

final class PlaceTest: XCTestCase {
  func testParsing() throws {
    let place = FixtureData.places[.zeitgeist]
    XCTAssertEqual(place.name, "Zeitgeist Coffee")
    XCTAssertEqual(place.location, LngLat(lng: -122.331856, lat: 47.599091))
  }

  func testArea() {
    var place = FixtureData.places[.zeitgeist]
    place.properties.locality = "Boise"
    place.properties.region = "Idaho"
    XCTAssertEqual(place.area, "Boise, Idaho")

    place.properties.locality = nil
    XCTAssertEqual(place.area, "Idaho")

    place.properties.region = nil
    XCTAssertNil(place.area)
  }

  func testTileFeatureID() {
    var place = FixtureData.places[.zeitgeist]
    place.properties.gid = "openstreetmap:venue:node/7374000250"
    XCTAssertEqual(place.tileFeatureID, 73_740_002_501)

    place.properties.gid = "openstreetmap:venue:way/123"
    XCTAssertEqual(place.tileFeatureID, 1232)

    place.properties.gid = "openaddresses:address:us/wa/king:fb5f1693e02e7b67"
    XCTAssertNil(place.tileFeatureID)
  }

  func testPreviewOfTileFeature() throws {
    let location = LngLat(lng: -122.3, lat: 47.6)
    let place = try XCTUnwrap(
      Place(previewOf: "Zeitgeist Coffee", tileFeatureID: 73_740_002_501, at: location))
    XCTAssertEqual(place.id, .venue(gid: "openstreetmap:venue:node/7374000250"))
    XCTAssertTrue(place.isPreview)
    XCTAssertFalse(place.isPin)
    XCTAssertNil(Place(previewOf: "Nowhere", tileFeatureID: 10, at: location))
  }

  func testAddressedKeepsItsIdentity() {
    let preview = Place(previewOf: .trash, at: LngLat(lng: -122.3, lat: 47.6))
    var nearby = FixtureData.places[.zeitgeist]
    nearby.properties.locality = "Seattle"
    let place = preview.addressed(like: nearby)
    XCTAssertEqual(place.id, preview.id)
    XCTAssertEqual(place.name, "Trash can")
    XCTAssertEqual(place.locality, "Seattle")
    XCTAssertFalse(place.isPreview)
  }

  func testStyleExpression() {
    let subclass: [Any] = [
      "match", ["get", "subclass"], ["cafe", "bar"], ["concat", "poi_", ["get", "subclass"]],
      "poi_default",
    ]
    let icon: [Any] = ["match", ["get", "cuisine"], "pizza", ["image", "poi_pizza"], subclass]
    let evaluate = { StyleExpression.evaluate(icon, attributes: $0) as? String }

    XCTAssertEqual(evaluate(["cuisine": "pizza", "subclass": "bar"]), "poi_pizza")
    XCTAssertEqual(evaluate(["cuisine": "thai", "subclass": "bar"]), "poi_bar")
    XCTAssertEqual(evaluate([:]), "poi_default")
  }

  func testVariousRectangles() {
    let bbox = BBox(top: 89, right: 179, bottom: -90, left: -179)
    let bounds = Bounds(bbox: bbox)
    XCTAssertEqual(bbox.max, bounds.max)
    XCTAssertEqual(bbox.min, bounds.min)

    let mlnBounds = bounds.mlnBounds
    XCTAssertEqual(mlnBounds.ne, bounds.max.asCoordinate)
    XCTAssertEqual(mlnBounds.sw, bounds.min.asCoordinate)
  }
}
