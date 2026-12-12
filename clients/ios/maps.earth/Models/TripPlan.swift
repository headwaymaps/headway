//
//  TripPlan.swift
//  maps.earth
//
//  Created by Michael Kirk on 3/8/24.
//

import Combine
import CoreLocation
import Foundation
import MapboxDirections

/// A row in a trip's list of stops, which stays the same row as its place is picked or changed.
struct TripStop: Identifiable, Equatable {
  var id = UUID()
  var place: Place?
}

// TODO: split this into something like TripQuery and TripResponse
//       since many of these fields will be blank.
@MainActor
class TripPlan: ObservableObject {
  /// From start to end: always at least two, though only the ends can be blank.
  @Published private(set) var stops: [TripStop] = [TripStop(), TripStop()]

  var navigateFrom: Place? {
    get { stops.first!.place }
    set { stops[0].place = newValue }
  }

  var navigateTo: Place? {
    get { stops.last!.place }
    set { stops[stops.count - 1].place = newValue }
  }

  /// The places the trip passes through on its way, in order.
  var vias: [Place] { stops.dropFirst().dropLast().map { $0.place! } }

  /// A place picked on the map while planning, which can be added as a stop.
  @Published var stopCandidate: Place?

  /// Replaces the stops, dropping any blank one between the ends.
  func setStops(_ newStops: [TripStop]) {
    assert(newStops.count >= 2)
    stops = newStops.enumerated().filter { index, stop in
      index == 0 || index == newStops.count - 1 || stop.place != nil
    }.map(\.element)
  }

  func setPlace(_ place: Place?, of id: TripStop.ID) {
    setStops(stops.map { $0.id == id ? TripStop(id: id, place: place) : $0 })
  }

  func moveStops(fromOffsets source: IndexSet, toOffset destination: Int) {
    var newStops = stops
    newStops.move(fromOffsets: source, toOffset: destination)
    setStops(newStops)
  }

  func removeStop(id: TripStop.ID) {
    guard stops.count > 2 else { return }
    setStops(stops.filter { $0.id != id })
  }

  func insertStop(_ place: Place, at index: Int) {
    var newStops = stops
    newStops.insert(TripStop(place: place), at: index)
    setStops(newStops)
  }

  /// Fills a blank end with `place`, or else adds it between the stops it detours least from,
  /// keeping the map where it was picked.
  func addStop(_ place: Place) {
    if navigateFrom == nil {
      navigateFrom = place
      return
    }
    if navigateTo == nil {
      navigateTo = place
      return
    }
    let location = place.location
    let points = stops.map { $0.place!.location }
    let detours = zip(points, points.dropFirst()).map { previous, next in
      previous.distance(to: location) + location.distance(to: next) - previous.distance(to: next)
    }
    let gap = detours.indices.min { detours[$0] < detours[$1] }!
    keepsMapViewForNextQuery = true
    insertStop(place, at: gap + 1)
  }

  /// A trip replanned through a stop picked on the map keeps the map where it was picked, rather
  /// than zooming to fit. Read once, by the next query.
  private var keepsMapViewForNextQuery = false
  func takeKeepsMapView() -> Bool {
    defer { keepsMapViewForNextQuery = false }
    return keepsMapViewForNextQuery
  }
  /// The trip the map stays put for when it's selected, rather than zooming to fit.
  var tripKeepingMapView: Trip?

  @Published
  var mode: TravelMode
  /// Whether the stops between the first and last are folded away, to make room for the trips.
  @Published var collapsesStops = false

  @Published var transitWithBike: Bool = false
  @Published var tripDate: TripDateMode = .departNow
  /// The rider only brings a bike on transit, though the option outlives a switch to another mode.
  var bringsBike: Bool { mode == .transit && transitWithBike }
  @Published var bounds: Bounds?
  @Published var trips: Result<[Trip], Error>
  /// Route queries sent but not yet answered.
  @Published private(set) var isLoadingTrips = false
  /// The latest query, which supersedes any before it.
  private var tripQuery: Task<Void, Never>?
  @Published var selectedTrip: Trip? {
    didSet {
      if selectedTrip == nil {
        isShowingSteps = false
      }
      if selectedTrip != oldValue {
        scrubFraction = nil
        focusedClimb = nil
        focusedStep = nil
      }
    }
  }

  /// How far along the selected trip the elevation scrubber is, shared by its chart and the map.
  @Published var scrubFraction: Double?
  /// The climb the rider picked, which the map zooms to and highlights.
  @Published var focusedClimb: SteepSection?
  /// The step the rider picked, which the map zooms to. New for each pick, so picking the same
  /// step again zooms back to it.
  @Published var focusedStep: FocusedStep?

  struct FocusedStep: Equatable {
    let location: LngLat
    let label: Label
    let id = UUID()

    /// What the rider does there, labeled on the map.
    enum Label: Equatable {
      /// e.g. "3 minute walk"
      case text(String)
      /// "Board the [D Line] at 3rd Ave & Pine St", its route drawn as a pill.
      case board(RouteBadge, emoji: String, stop: String?)

      var description: String {
        switch self {
        case .text(let text): text
        case .board(let route, _, stop: nil): "Board the \(route.label)"
        case .board(let route, _, let stop?): "Board the \(route.label) at \(stop)"
        }
      }
    }
  }

  /// Scrubs to the middle of `climb` and shows it on the map.
  func select(climb: SteepSection, of elevation: LegElevation) {
    scrubFraction = elevation.midpointFraction(of: climb)
    focusedClimb = climb
  }

  /// Whether the rider has opened the selected trip's details.
  @Published var isShowingSteps: Bool = false

  init(
    from fromPlace: Place? = nil,
    to toPlace: Place? = nil,
    mode: TravelMode = .walk,
    trips: Result<[Trip], Error> = .success([]),
    selectedTrip: Trip? = nil,
    bounds: Bounds? = nil
  ) {
    self.stops = [TripStop(place: fromPlace), TripStop(place: toPlace)]
    self.mode = mode
    self.trips = trips
    if case .success(let trips) = trips {
      self.selectedTrip = selectedTrip ?? trips.first
    } else {
      assert(self.selectedTrip == nil)
    }
    self.bounds = bounds
  }

  var isEmpty: Bool {
    if stops.allSatisfy({ $0.place == nil }) {
      assert(self.bounds == nil)
      switch self.trips {
      case .success([]):
        break
      default:
        assertionFailure("unexpected trips: \(self.trips)")
      }
      assert(self.selectedTrip == nil)
      return true
    } else {
      return false
    }
  }

  /// Changes mode, clearing the old mode's trips.
  func switchMode(to mode: TravelMode) {
    guard self.mode != mode else { return }
    selectedTrip = nil
    trips = .success([])
    self.mode = mode
  }

  private var querying: AnyCancellable?

  /// Plans the trip anew whenever what it asks for changes, wherever it was changed from.
  func startQuerying() {
    querying = Publishers.Merge4(
      $stops.map { $0.map(\.place) }.removeDuplicates().map { _ in () },
      $mode.removeDuplicates().map { _ in () },
      $tripDate.removeDuplicates().map { _ in () },
      $transitWithBike.removeDuplicates().map { _ in () }
    )
    // After the change lands, once for changes made together.
    .debounce(for: 0, scheduler: RunLoop.main)
    .sink { [weak self] in self?.queryIfReady() }
  }

  private func queryIfReady() {
    guard let from = navigateFrom, let to = navigateTo else {
      return
    }

    let keepsMapView = takeKeepsMapView()
    tripQuery?.cancel()
    isLoadingTrips = true
    tripQuery = Task {
      do {
        let trips = try await searcher.query(
          from: from, vias: vias, to: to, mode: mode, tripDate: tripDate,
          transitWithBike: bringsBike)
        guard !Task.isCancelled else { return }
        isLoadingTrips = false
        self.trips = trips.mapError { $0 as any Error }
        if case .success(let trips) = trips {
          tripKeepingMapView = keepsMapView ? trips.first : nil
          selectedTrip = trips.first
        }
      } catch {
        guard !Task.isCancelled else { return }
        isLoadingTrips = false
        print("error in query: \(error)")
        self.trips = .failure(error)
        selectedTrip = nil
      }
    }
  }

  func clear() {
    tripQuery?.cancel()
    isLoadingTrips = false
    self.stops = [TripStop(), TripStop()]
    self.stopCandidate = nil
    self.bounds = nil
    self.trips = .success([])
    self.selectedTrip = nil
  }
}
