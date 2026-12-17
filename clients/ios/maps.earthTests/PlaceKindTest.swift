import XCTest

@testable import maps_earth

final class PlaceKindTest: XCTestCase {
  func testSuggestsKind() {
    let expected: [(String, PlaceKind)] = [
      ("tra", .trash), ("Trash  Cans", .trash), ("papelera", .trash), ("baños", .bathroom),
      ("wc", .bathroom), ("ATM", .atm), ("park", .parking), ("bike p", .bikeParking),
      ("dog park", .dogPark), ("mailbox", .postBox), ("fountain", .drinkingWater),
    ]
    for (text, kind) in expected {
      XCTAssertEqual(PlaceKind.suggested(for: text), kind, text)
    }
    for text in ["", "tr", "can", "trash can pub", "train"] {
      XCTAssertNil(PlaceKind.suggested(for: text), text)
    }
  }

  func testEachNameSuggestsOnlyItsKind() {
    for kind in PlaceKind.allCases {
      for name in kind.searchNames {
        XCTAssertEqual(PlaceKind.suggested(for: name), kind, name)
      }
    }
  }

  func testIsNamedByWholeTerm() {
    XCTAssertTrue(PlaceKind.trash.isNamed(" Trash Cans "))
    XCTAssertFalse(PlaceKind.trash.isNamed("tras"))
  }

  func testPlaceID() {
    let location = LngLat(lng: -122.3, lat: 47.6)
    let placeID = PlaceID.kind(.trash, at: location)
    XCTAssertEqual(placeID.serialized, "47.6,-122.3,trash")
    XCTAssertEqual(PlaceID(string: placeID.serialized), placeID)
    XCTAssertEqual(Place(kind: .trash, location: location).id, placeID)

    let gid = "openstreetmap:venue:node/123"
    XCTAssertEqual(PlaceID(string: "\(gid),dog-park"), .venue(gid: gid))
  }
}
