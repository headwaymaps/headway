import CoreLocation
import XCTest

@testable import maps_earth

@MainActor
final class TripPlanTest: XCTestCase {
  private func place(lat: Double) -> Place {
    Place(location: CLLocation(latitude: lat, longitude: -122.30))
  }

  func testStopsAreAddedWhereTheyDetourLeast() {
    let tripPlan = TripPlan(from: place(lat: 47.60), to: place(lat: 47.70))
    let near = place(lat: 47.62)
    let far = place(lat: 47.68)

    tripPlan.addStop(far)
    tripPlan.addStop(near)

    XCTAssertEqual(tripPlan.vias, [near, far])
  }

  func testMovingAStopToTheTopMakesItTheStart() {
    let (a, b, c) = (place(lat: 47.60), place(lat: 47.65), place(lat: 47.70))
    let tripPlan = TripPlan(from: a, to: b)
    tripPlan.insertStop(c, at: 2)

    tripPlan.moveStops(fromOffsets: [2], toOffset: 0)

    XCTAssertEqual(tripPlan.navigateFrom, c)
    XCTAssertEqual(tripPlan.vias, [a])
    XCTAssertEqual(tripPlan.navigateTo, b)
  }

  func testRemovingTheStartMakesTheNextStopTheStart() {
    let (a, b, c) = (place(lat: 47.60), place(lat: 47.65), place(lat: 47.70))
    let tripPlan = TripPlan(from: a, to: b)
    tripPlan.insertStop(c, at: 2)

    tripPlan.removeStop(id: tripPlan.stops[0].id)

    XCTAssertEqual(tripPlan.navigateFrom, b)
    XCTAssertEqual(tripPlan.navigateTo, c)
  }

  func testATripKeepsTwoStops() {
    let tripPlan = TripPlan(from: place(lat: 47.60), to: place(lat: 47.70))

    tripPlan.removeStop(id: tripPlan.stops[0].id)

    XCTAssertEqual(tripPlan.stops.count, 2)
  }

  func testABlankStopMovedBetweenTheEndsIsDropped() {
    let (b, c) = (place(lat: 47.65), place(lat: 47.70))
    let tripPlan = TripPlan(to: b)
    tripPlan.insertStop(c, at: 2)

    tripPlan.moveStops(fromOffsets: [0], toOffset: 2)

    XCTAssertEqual(tripPlan.stops.map(\.place), [b, c])
  }

  func testPickingAPlaceKeepsItsRow() {
    let tripPlan = TripPlan(to: place(lat: 47.70))
    let row = tripPlan.stops[0].id

    tripPlan.setPlace(place(lat: 47.60), of: row)

    XCTAssertEqual(tripPlan.stops[0].id, row)
  }

  func testAStopFillsABlankEndFirst() {
    let a = place(lat: 47.60)
    let b = place(lat: 47.70)
    let tripPlan = TripPlan(to: b)
    tripPlan.addStop(a)
    XCTAssertEqual(tripPlan.stops.map(\.place), [a, b])
  }
}
