//
//  Navigator.swift
//  maps.earth
//

import Foundation
import MapboxDirections

/// The turn-by-turn session in progress, shared by the phone and CarPlay.
@MainActor
final class Navigator: ObservableObject {
  @Published private(set) var session: NavigationSession?

  func start(
    route: MapboxDirections.Route, travelMode: TravelMode, measurementSystem: MeasurementSystem
  ) {
    stop()
    session = NavigationSession(
      mapboxRoute: route, travelMode: travelMode, measurementSystem: measurementSystem)
  }

  func stop() {
    session?.ferrostarCore.stopNavigation()
    session = nil
  }
}

/// Whether a car's display is connected.
@MainActor
final class CarPlayLink: ObservableObject {
  @Published var isConnected = false
}
