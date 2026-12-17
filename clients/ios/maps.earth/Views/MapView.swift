//
//  MapView.swift
//  maps.earth
//
//  Created by Michael Kirk on 1/29/24.
//

import Foundation
import MapLibre
import MapboxDirections
import SwiftUI
import Turf

private let logger = FileLogger()

enum UserLocationState {
  case initial
  case showing
  case following
  case denied
}

extension UserLocationState: CustomStringConvertible {
  var description: String {
    switch self {
    case .initial:
      ".initial"
    case .showing:
      ".showing"
    case .following:
      ".following"
    case .denied:
      ".denied"
    }
  }
}

enum PendingRecenter {
  case pending
  case resolved(CLLocation)
}

let DefaultZoomLevel: CGFloat = 13

enum MapFocus: Equatable {
  case place(Place)
  case trip(Trip)
  case pendingSearchResults(SearchQueue.Query)
  case searchResults([Place])
  case userLocation
  case viewport(MapViewport)
}

extension MapFocus: CustomStringConvertible {
  var description: String {
    switch self {
    case .place(let place):
      "MapFocus.place(\(place.name))"
    case .trip(let trip):
      "MapFocus.trip(\(trip.from.name) -> \(trip.to.name))"
    case .pendingSearchResults(let query):
      "MapFocus.pendingSearchResults(\(query))"
    case .searchResults(let places):
      "MapFocus.searchResults([\(places.count) Places])"
    case .userLocation:
      "MapFocus.userLocation"
    case .viewport(let viewport):
      "MapFocus.viewport(\(viewport.urlFragment))"
    }
  }
}

enum MarkerLocation: Hashable, Equatable {
  case place(Place)
  case tripPlace(TripPlace)

  static func == (lhs: MarkerLocation, rhs: MarkerLocation) -> Bool {
    switch (lhs, rhs) {
    case (.place(let lhs), .place(let rhs)): lhs == rhs
    case (.tripPlace(let lhs), .tripPlace(let rhs)): lhs == rhs
    default: false
    }
  }

  var location: LngLat {
    switch self {
    case .place(let place): place.location
    case .tripPlace(let tripPlace): tripPlace.location
    }
  }

  var lng: Float64 {
    self.location.lng
  }

  var lat: Float64 {
    self.location.lat
  }

  var name: String? {
    switch self {
    case .place(let place): place.name
    case .tripPlace(let tripPlace): tripPlace.name
    }
  }
}

protocol IntoMarkerLocation {
  var intoMarkerLocation: MarkerLocation { get }
}

extension Place: IntoMarkerLocation {
  var intoMarkerLocation: MarkerLocation {
    .place(self)
  }
}
extension TripPlace: IntoMarkerLocation {
  var intoMarkerLocation: MarkerLocation {
    .tripPlace(self)
  }
}

struct MapView: View {
  @Binding var searchResults: [Place]?
  var searchedKind: PlaceKind?
  @Binding var selectedPlace: Place?
  @Binding var pendingMapFocus: MapFocus?
  @ObservedObject var tripPlan: TripPlan
  @EnvironmentObject var userLocationManager: UserLocationManager
  @EnvironmentObject var preferences: Preferences
  @Binding var showOfflineDownloadPrompt: Bool
  @StateObject private var mapHeading = MapHeading()
  @ObservedObject private var sheetFrames = SheetFrames.shared

  var body: some View {
    GeometryReader { geometry in
      let screen = geometry.frame(in: .global)
      let screenHeight = screen.maxY
      let sheetTop = sheetFrames.top ?? screenHeight
      let sides = sheetFrames.sides
      ZStack {
        MapViewWrapper(
          searchResults: $searchResults, searchedKind: searchedKind, selectedPlace: $selectedPlace,
          pendingMapFocus: $pendingMapFocus, tripPlan: tripPlan,
          userLocationManager: _userLocationManager,
          showOfflineDownloadPrompt: $showOfflineDownloadPrompt,
          mapHeading: mapHeading)
        // An invisible twin of the controls drawn on the sheet, to take their taps.
        HStack(alignment: .bottom) {
          MapCompass()
            .environmentObject(mapHeading)
          Spacer()
          MapControls(pendingMapFocus: $pendingMapFocus)
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
        .padding(.leading, Self.sideMargin(sides.map { $0.lowerBound - screen.minX }))
        .padding(.trailing, Self.sideMargin(sides.map { screen.maxX - $0.upperBound }))
        .opacity(0.011)
        .allowsHitTesting(!sheetFrames.isHidden)
        .padding(.bottom, screenHeight - sheetTop + 12)
      }
      .ignoresSafeArea()
    }
    .onAppear {
      sheetFrames.overlay = AnyView(
        HStack(alignment: .bottom) {
          MapCompass()
            .environmentObject(mapHeading)
          Spacer()
          MapControls(pendingMapFocus: $pendingMapFocus)
        }
        .padding(.horizontal, 12)
        .environmentObject(preferences)
        .environmentObject(userLocationManager))
    }
  }
}

extension MapView {
  /// The controls' distance from the screen's side, given the sheet's.
  fileprivate static func sideMargin(_ sheetInset: CGFloat?) -> CGFloat {
    max(sheetInset ?? 0, 12)
  }
}

struct MapViewWrapper {
  @Binding var searchResults: [Place]?
  let searchedKind: PlaceKind?
  @Binding var selectedPlace: Place?
  @Binding var pendingMapFocus: MapFocus?
  @ObservedObject var tripPlan: TripPlan
  @EnvironmentObject var userLocationManager: UserLocationManager
  @EnvironmentObject var preferences: Preferences
  @Binding var showOfflineDownloadPrompt: Bool
  let mapHeading: MapHeading
  @Environment(\.isMapRevealed) var isMapRevealed
  @ObservedObject var navigator = Env.current.navigator

  /// Whether the map has yet to center on the user's location.
  var isAwaitingUserLocation: Bool {
    pendingMapFocus == .userLocation && userLocationManager.state != .denied
  }
}

extension MapViewWrapper: UIViewRepresentable {
  func makeCoordinator() -> Coordinator {
    return Coordinator(self)
  }

  typealias UIViewType = MLNMapView
  func makeUIView(context: Context) -> Self.UIViewType {
    let styleURL = preferences.tileserverStyleUrl

    // Route MapLibre's internal (C++/mbgl) logs into our app logger — that's
    // where tile parse/decode failures are reported.
    //
    // MapLibre logs a failed tile parse at warning severity, so .error would
    // drop the decode failures this exists to catch.
    MLNLoggingConfiguration.shared.loggingLevel = .warning
    MLNLoggingConfiguration.shared.handler = { level, filePath, line, message in
      let text = "MLN[\(mlnLogLevelName(level))] \(message) (\(filePath):\(line))"
      // Decode failures at error level so they show up without
      // `log show --info --debug`; the rest (missing glyphs, sprites) stays quiet.
      if level == .error || level == .fault || message.contains("[event]:ParseTile") {
        logger.error("\(text, privacy: .public)")
      } else {
        logger.debug("\(text, privacy: .public)")
      }
    }

    assert(MLNNetworkConfiguration.sharedManager.delegate == nil)
    MLNNetworkConfiguration.sharedManager.delegate = context.coordinator

    // create the mapview
    let mlnMapView = MLNMapView(frame: .zero, styleURL: styleURL)
    context.coordinator.mlnMapView = mlnMapView
    context.coordinator.revealMap = context.environment.revealMap

    mlnMapView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    mlnMapView.logoView.isHidden = true

    let tapGesture = UITapGestureRecognizer(
      target: context.coordinator, action: #selector(context.coordinator.mapView(didTap:)))
    mlnMapView.gestureRecognizers?.forEach(tapGesture.require(toFail:))
    mlnMapView.addGestureRecognizer(tapGesture)

    // Not waiting for the map's gestures to fail: a pan only fails once the finger lifts. A finger
    // that moves fails the press instead, and one that recognizes keeps the others from it.
    let longPressGesture = UILongPressGestureRecognizer(
      target: context.coordinator, action: #selector(context.coordinator.mapView(didLongPress:)))
    mlnMapView.addGestureRecognizer(longPressGesture)

    Env.current.getMapFocus = { LngLat(coord: mlnMapView.centerCoordinate) }
    Env.current.getMapCamera = { (mlnMapView.camera.copy() as! MLNMapCamera) }
    Env.current.getMapView = { mlnMapView }
    Env.current.refreshMap = { [weak mlnMapView] bounds in
      guard let mapView = mlnMapView else { return }
      print("zoom level before bounds: \(mapView.zoomLevel)")
      if let bounds {
        mapView.setVisibleCoordinateBounds(bounds, animated: false)
      }
      print("zoom level after bounds: \(mapView.zoomLevel)")
      mapView.setZoomLevel(mapView.zoomLevel + 2, animated: true)
      context.coordinator.updateOfflineDownloadPrompt(mapView: mapView)
    }
    do {
      var padding = UIEdgeInsets.zero
      // This is a conservative estimate for notched devices.
      // TODO: calculate this dynamically (the trick is we wont know it until the view has been laid out)
      padding.top += 60

      // TODO: calculate this dynamically based on wether a sheet is presented and bottom safe area insets
      padding.bottom += UIScreen.main.bounds.height / 2
      mlnMapView.setContentInset(padding, animated: false, completionHandler: nil)

      // The built-in attribution control is positioned relative to the contentInset, which means it'll appear in the middle of the screen.
      // Instead attribution is handled in a custom control.
      mlnMapView.attributionButton.isHidden = true
    }

    let originalLocationManagerDelegate = mlnMapView.locationManager.delegate
    mlnMapView.locationManager.delegate = context.coordinator
    context.coordinator.originalLocationManagerDelegate = originalLocationManagerDelegate

    // MapControls draws its own compass.
    mlnMapView.compassView.compassVisibility = .hidden

    // FIXME: pull from storage, else start somewhere interesting.
    mlnMapView.setCenter(
      CLLocationCoordinate2D(latitude: 47.6, longitude: -122.3),
      zoomLevel: 8,
      animated: false)

    mlnMapView.delegate = context.coordinator
    return mlnMapView
  }

  func updateUIView(_ mapView: Self.UIViewType, context: Context) {
    // Reload style if tileserver URL changed (e.g., offline mode toggled)
    if mapView.styleURL != preferences.tileserverStyleUrl {
      print("Updating styleURL to \(preferences.tileserverStyleUrl)")
      mapView.styleURL = preferences.tileserverStyleUrl
      context.coordinator.updateOfflineDownloadPrompt(mapView: mapView)
    }

    if self.pendingMapFocus != nil {
      Task { @MainActor in
        guard let pendingMapFocus = self.pendingMapFocus else {
          // since expired
          return
        }
        switch pendingMapFocus {
        case .place(let place):
          self.pendingMapFocus = nil
          if self.userLocationManager.state == .following {
            self.userLocationManager.state = .showing
          }
          context.coordinator.focus(place: place, mapView: mapView)
        case .trip(let trip):
          self.pendingMapFocus = nil
          if self.userLocationManager.state == .following {
            self.userLocationManager.state = .showing
          }
          let bounds = trip.raw.bounds
          context.coordinator.zoom(
            mapView: mapView, bounds: bounds.mlnBounds, bufferMeters: 0, animated: true)
        case .pendingSearchResults(_):
          // do nothing. still waiting.
          break
        case .searchResults(let places):
          guard let bounds = Bounds(lngLats: places.map { $0.location }) else {
            return
          }
          self.pendingMapFocus = nil
          if self.userLocationManager.state == .following {
            self.userLocationManager.state = .showing
          }

          context.coordinator.zoom(
            mapView: mapView, bounds: bounds.mlnBounds, bufferMeters: 0, animated: true)
        case .userLocation:
          guard let location = self.userLocationManager.mostRecentUserLocation else {
            // still waiting for user location
            return
          }
          self.pendingMapFocus = nil
          mapView.setCenter(location.coordinate, zoomLevel: 14, animated: self.isMapRevealed)
        case .viewport(let viewport):
          self.pendingMapFocus = nil
          if self.userLocationManager.state == .following {
            self.userLocationManager.state = .showing
          }
          mapView.setCenter(
            viewport.center.asCoordinate, zoomLevel: viewport.zoom, direction: viewport.bearing,
            animated: false)
          let camera = mapView.camera
          camera.pitch = viewport.pitch
          mapView.setCamera(camera, animated: false)
        }
      }
    }

    let mapContents: MapContents
    if navigator.session != nil {
      // Render the destination as a pin over the route.
      mapContents = .pins(
        selected: tripPlan.navigateTo.map {
          PlaceMarker(place: $0.intoMarkerLocation, style: .pin)
        },
        unselected: [])
    } else if case .success(let trips) = self.tripPlan.trips,
      let selectedTrip = self.tripPlan.selectedTrip
    {
      let selected = MapTrip(trip: selectedTrip, isSelected: true)
      // A rider reading a trip's details has chosen: the routes they passed over are no longer
      // theirs to compare, and neither are the vehicles running them. Departures of one trip
      // share a line, so each other row draws just one.
      let alternates =
        self.tripPlan.isShowingSteps
        ? [] : TripGroup.group(trips).filter { !$0.trips.contains(selectedTrip) }.map(\.first)
      mapContents = .trips(
        selected: selected, unselected: alternates.map { MapTrip(trip: $0, isSelected: false) })
    } else if let selectedPlace {
      mapContents = .place(selectedPlace)
    } else if let searchedKind {
      mapContents = .kind(searchedKind)
    } else if let places = self.searchResults {
      mapContents = .pins(
        selected: nil,
        unselected: places.map { PlaceMarker(place: $0.intoMarkerLocation, style: .pin) })
    } else {
      mapContents = .empty
    }
    context.coordinator.reconcile(newContents: mapContents, mapView: mapView)
    // A picked climb zooms to fit; otherwise the scrubber only pans the map to stay in view.
    let didFocusClimb = context.coordinator.focus(
      climb: self.tripPlan.focusedClimb, mapView: mapView)
    let didFocusStep = context.coordinator.focus(step: self.tripPlan.focusedStep, mapView: mapView)
    let didFocus = didFocusClimb || didFocusStep
    context.coordinator.updateElevationScrubber(mapView: mapView, keepInView: !didFocus)
    context.coordinator.updateVias(mapView: mapView)
    context.coordinator.updateStopCandidate(mapView: mapView)
    context.coordinator.updateDrive(navigator.session, mapView: mapView)

    switch userLocationManager.state {
    case .initial:
      // This should be transitory - UserLocationManager prompts for location upon launch.
      break
    case .showing:
      if !mapView.showsUserLocation {
        mapView.showsUserLocation = true
        mapView.showsUserHeadingIndicator = true
      }
      if mapView.userTrackingMode != .none {
        logger.debug(
          "setting tracking mode from \(String(describing: mapView.userTrackingMode)) -> .none")
        mapView.setUserTrackingMode(
          .none, animated: true,
          completionHandler: {
            let newTrackingMode = mapView.userTrackingMode
            logger.debug("set new tracking mode \(debugString(newTrackingMode))")
          })
      }
    case .following:
      if !mapView.showsUserLocation {
        mapView.showsUserLocation = true
        mapView.showsUserHeadingIndicator = true
      }
      if mapView.userTrackingMode != .follow {
        logger.debug(
          "setting tracking mode from \(String(describing: mapView.userTrackingMode)) -> .follow")
        mapView.setUserTrackingMode(
          .follow, animated: true,
          completionHandler: {
            let newTrackingMode = mapView.userTrackingMode
            logger.debug("set new tracking mode \(debugString(newTrackingMode))")
          })
      }
    case .denied:
      break
    }
  }

  class Coordinator: NSObject {
    weak var originalLocationManagerDelegate: MLNLocationManagerDelegate?

    let mapView: MapViewWrapper
    weak var mlnMapView: MLNMapView?
    var revealMap: @MainActor () -> Void = {}

    var mapContents: MapContents = .empty
    /// The drive under way, drawn while the car shows its turns.
    private weak var drawnDrive: NavigationSession?

    func updateDrive(_ session: NavigationSession?, mapView: MLNMapView) {
      guard let style = mapView.style, session !== drawnDrive else { return }
      drawnDrive = session
      let identifier = "drive-route"
      if let layer = style.layer(withIdentifier: identifier) {
        style.removeLayer(layer)
      }
      if let source = style.source(withIdentifier: identifier) {
        style.removeSource(source)
      }
      guard let session else { return }
      let coordinates = session.route.geometry.map {
        CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng)
      }
      let source = MLNShapeSource(
        identifier: identifier,
        shape: MLNPolylineFeature(coordinates: coordinates, count: UInt(coordinates.count)))
      style.addSource(source)
      let layer = MLNLineStyleLayer(identifier: identifier, source: source)
      layer.lineJoin = NSExpression(forConstantValue: "round")
      layer.lineCap = NSExpression(forConstantValue: "round")
      layer.lineColor = NSExpression(forConstantValue: UIColor(Color.hw_activeRoute))
      layer.lineWidth = NSExpression(forConstantValue: NSNumber(value: LineWidth.active))
      style.addLayer(layer)
    }
    let vehicleOverlay = VehicleOverlay()
    var selectedTrips: [Trip: (MLNShapeSource, MLNLineStyleLayer)] = [:]
    var unselectedTrips: [Trip: (MLNShapeSource, MLNLineStyleLayer)] = [:]

    init(
      _ mapView: MapViewWrapper
    ) {
      self.mapView = mapView
    }

    deinit {
      // The overlay's display link keeps it alive, so nothing else would stop it polling once the
      // map is gone.
      let vehicleOverlay = self.vehicleOverlay
      Task { @MainActor in vehicleOverlay.stop() }
    }

    /// Centers on the place, zooming in if need be. Only zooms out for one that isn't in view.
    @MainActor
    func focus(place: Place, mapView: MLNMapView) {
      let center = place.location.asCoordinate
      let bounds =
        place.bbox.map { Bounds(bbox: $0).mlnBounds } ?? MLNCoordinateBounds(sw: center, ne: center)
      let bufferMeters: Float64 = place.bbox == nil ? 100 : 200
      let camera = mapView.cameraThatFitsCoordinateBounds(
        bounds.extend(bufferMeters: bufferMeters), edgePadding: Self.boundsPadding)
      let placeZoomLevel = MLNZoomLevelForAltitude(
        camera.altitude, camera.pitch, center.latitude, mapView.bounds.size)
      let isInView = mapView.bounds.contains(mapView.convert(center, toPointTo: mapView))
      if mapView.zoomLevel >= placeZoomLevel, isInView || place.bbox == nil {
        mapView.setCenter(center, animated: true)
      } else {
        zoom(mapView: mapView, bounds: bounds, bufferMeters: bufferMeters, animated: true)
      }
    }

    private static let boundsPadding = UIEdgeInsets(top: 30, left: 30, bottom: 50, right: 30)

    // Zooms, with bottom padding so that bottom sheet doesn't cover the point.
    func zoom(mapView: MLNMapView, center: LngLat, bufferMeters: Float64, animated isAnimated: Bool)
    {
      let bounds = MLNCoordinateBounds(sw: center.asCoordinate, ne: center.asCoordinate)
      self.zoom(mapView: mapView, bounds: bounds, bufferMeters: bufferMeters, animated: isAnimated)
    }

    // Zooms, with bottom padding so that bottom sheet doesn't cover the bounds
    func zoom(
      mapView: MLNMapView, bounds: MLNCoordinateBounds, bufferMeters: Float64,
      animated isAnimated: Bool
    ) {
      let bufferedBounds = bounds.extend(bufferMeters: bufferMeters)

      mapView.setVisibleCoordinateBounds(
        bufferedBounds, edgePadding: Self.boundsPadding, animated: true, completionHandler: nil)
    }

    /// The leg the elevation scrubber runs along: the selected trip's, when it's a single walking or
    /// cycling leg with an elevation chart.
    @MainActor
    var scrubbedLeg: TripLeg? {
      guard let trip = self.mapView.tripPlan.selectedTrip, trip.elevation != nil,
        trip.legs.count == 1
      else {
        return nil
      }
      return trip.legs[0]
    }
    var elevationScrubber: ElevationScrubberAnnotation?

    @MainActor
    func updateElevationScrubber(mapView: MLNMapView, keepInView: Bool) {
      guard let leg = scrubbedLeg, let fraction = self.mapView.tripPlan.scrubFraction else {
        if let elevationScrubber {
          mapView.removeAnnotation(elevationScrubber)
          self.elevationScrubber = nil
        }
        return
      }
      let coordinate = leg.pointAlong(fraction: fraction)
      let previous = elevationScrubber?.coordinate
      if let elevationScrubber {
        guard elevationScrubber.coordinate != coordinate else {
          return
        }
        elevationScrubber.coordinate = coordinate
      } else {
        let elevationScrubber = ElevationScrubberAnnotation()
        elevationScrubber.coordinate = coordinate
        mapView.addAnnotation(elevationScrubber)
        self.elevationScrubber = elevationScrubber
      }
      // Dragged on the map, the dot is already under the rider's finger.
      if keepInView && !isDraggingElevationScrubber {
        slideMap(mapView: mapView, under: coordinate, from: previous)
      }
      isDraggingElevationScrubber = false
    }

    var isDraggingElevationScrubber = false

    /// Moves the map, without zooming, so that `coordinate` lands where the scrubber's dot was at
    /// `previous`: the dot holds still while the map slides under it. A dot out of view is first
    /// brought just into it.
    @MainActor
    func slideMap(
      mapView: MLNMapView, under coordinate: CLLocationCoordinate2D,
      from previous: CLLocationCoordinate2D?
    ) {
      // The content inset already leaves out the controls up top and the sheet below.
      let margin: CGFloat = 24
      let visible = mapView.bounds.inset(by: mapView.contentInset).insetBy(dx: margin, dy: margin)
      let dot = mapView.convert(previous ?? coordinate, toPointTo: mapView)
      let anchor = CGPoint(
        x: min(max(dot.x, visible.minX), visible.maxX),
        y: min(max(dot.y, visible.minY), visible.maxY))
      let point = mapView.convert(coordinate, toPointTo: mapView)
      // The map centers within its content inset, not its bounds, so shift from where its center
      // actually is.
      let center = mapView.convert(mapView.centerCoordinate, toPointTo: mapView)
      let newCenter = CGPoint(x: center.x + point.x - anchor.x, y: center.y + point.y - anchor.y)
      mapView.setCenter(mapView.convert(newCenter, toCoordinateFrom: mapView), animated: false)
    }

    /// Slides the scrubber along the route to its nearest point to `coordinate`.
    @MainActor
    func dragElevationScrubber(to coordinate: CLLocationCoordinate2D) {
      guard let leg = scrubbedLeg else {
        return
      }
      isDraggingElevationScrubber = true
      self.mapView.tripPlan.scrubFraction = leg.fractionNearest(coordinate)
    }

    private var durationAnnotations: [TripDurationAnnotation] = []
    /// Where each trip's label goes, worked out once per set of trips: placing them is slow, and
    /// picking another trip shouldn't move them.
    private var labelPlacements: (tripIds: [UUID], placements: [UUID: TripLabelPlacement])?
    /// The trips whose labels are being placed, off the main thread.
    private var placingTripIds: [UUID]?

    /// Labels each trip on the map with how long it takes, once their places are worked out.
    @MainActor
    func updateTripDurations(mapView: MLNMapView) {
      let shown: [(trip: Trip, isSelected: Bool)] =
        switch mapContents {
        case .trips(let selected, let unselected):
          [(selected.trip, true)] + unselected.map { ($0.trip, false) }
        case .place, .kind, .pins, .empty: []
        }
      guard case .success(let trips) = self.mapView.tripPlan.trips, !shown.isEmpty else {
        showDurations([], mapView: mapView)
        return
      }
      let tripIds = trips.map(\.id)
      guard let labelPlacements, labelPlacements.tripIds == tripIds else {
        showDurations([], mapView: mapView)
        placeLabels(for: trips, mapView: mapView)
        return
      }
      guard shown.map(\.trip.id) != durationAnnotations.map(\.trip.id) else {
        return
      }
      showDurations(
        shown.compactMap { trip, isSelected in
          labelPlacements.placements[trip.id].map {
            TripDurationAnnotation(trip: trip, isSelected: isSelected, placement: $0)
          }
        }, mapView: mapView)
    }

    @MainActor
    private func showDurations(_ annotations: [TripDurationAnnotation], mapView: MLNMapView) {
      mapView.removeAnnotations(durationAnnotations)
      durationAnnotations = annotations
      mapView.addAnnotations(annotations)
    }

    @MainActor
    private func placeLabels(for trips: [Trip], mapView: MLNMapView) {
      let tripIds = trips.map(\.id)
      guard placingTripIds != tripIds else {
        return
      }
      placingTripIds = tripIds
      Task { [weak self, weak mapView] in
        let placements = await Task.detached(priority: .userInitiated) {
          TripLabelPlacement.placements(for: trips)
        }.value
        // Newer trips may have arrived meanwhile.
        guard let self, let mapView, self.placingTripIds == tripIds else {
          return
        }
        self.placingTripIds = nil
        self.labelPlacements = (tripIds, placements)
        self.updateTripDurations(mapView: mapView)
      }
    }

    private var viaAnnotations: [ViaAnnotation] = []

    @MainActor
    func updateVias(mapView: MLNMapView) {
      let vias = self.mapView.tripPlan.vias.map(\.location)
      guard vias != viaAnnotations.map({ LngLat(coord: $0.coordinate) }) else {
        return
      }
      mapView.removeAnnotations(viaAnnotations)
      viaAnnotations = vias.map(ViaAnnotation.init(location:))
      mapView.addAnnotations(viaAnnotations)
    }

    private var stopCandidateAnnotation: MLNPointAnnotation?
    /// Whether the next pin shown is the one a long press just dropped, which lands with a flourish.
    var dropsNextPin = false

    @MainActor
    func updateStopCandidate(mapView: MLNMapView) {
      let location = self.mapView.tripPlan.stopCandidate?.location
      guard location != stopCandidateAnnotation.map({ LngLat(coord: $0.coordinate) }) else {
        return
      }
      if let stopCandidateAnnotation {
        mapView.removeAnnotation(stopCandidateAnnotation)
      }
      stopCandidateAnnotation = location.map {
        let annotation = MLNPointAnnotation()
        annotation.coordinate = $0.asCoordinate
        return annotation
      }
      if let stopCandidateAnnotation {
        mapView.addAnnotation(stopCandidateAnnotation)
      }
    }

    var focusedClimb: SteepSection?
    var focusedStep: TripPlan.FocusedStep?
    private var stepCallout: StepCalloutAnnotation?

    /// Zooms to where `step` happens, labeled with what the rider does there. Says whether it
    /// zoomed.
    @MainActor
    func focus(step: TripPlan.FocusedStep?, mapView: MLNMapView) -> Bool {
      guard step != focusedStep else {
        return false
      }
      focusedStep = step
      if let stepCallout {
        mapView.removeAnnotation(stepCallout)
        self.stepCallout = nil
      }
      guard let step else {
        return false
      }
      let callout = StepCalloutAnnotation(step: step)
      mapView.addAnnotation(callout)
      stepCallout = callout
      zoom(mapView: mapView, center: step.location, bufferMeters: 100, animated: true)
      return true
    }

    /// Zooms to `climb`, highlighting its marker over the others. Says whether it zoomed.
    @MainActor
    @discardableResult
    func focus(climb: SteepSection?, mapView: MLNMapView) -> Bool {
      guard climb != focusedClimb else {
        return false
      }
      focusedClimb = climb
      for case let annotation as SteepClimbAnnotation in mapView.annotations ?? [] {
        (mapView.view(for: annotation) as? SteepClimbMarkerView)?.isEmphasized =
          annotation.climb == climb
      }
      guard let climb else {
        return false
      }
      let box = BoundingBox(from: climb.geometry.coordinates)!
      let bounds = MLNCoordinateBounds(sw: box.southWest, ne: box.northEast)
      zoom(mapView: mapView, bounds: bounds, bufferMeters: 50, animated: true)
      return true
    }

    private var kindLayer: PlaceKindLayer?

    @MainActor
    private func reconcileSearchedKind(from oldContents: MapContents, mapView: MLNMapView) {
      let searchedKind = mapContents.searchedKind
      guard searchedKind != oldContents.searchedKind else { return }
      if let style = mapView.style {
        kindLayer?.remove(from: style)
        drawSearchedKind(in: style)
      }
      if searchedKind != nil, mapView.zoomLevel < PlaceKindLayer.minimumZoomLevel {
        mapView.setCenter(
          mapView.centerCoordinate, zoomLevel: PlaceKindLayer.arrivalZoomLevel, animated: true)
      }
    }

    fileprivate func drawSearchedKind(in style: MLNStyle) {
      kindLayer = mapContents.searchedKind.flatMap { PlaceKindLayer(kind: $0, in: style) }
    }

    fileprivate var raisedBadge: RaisedBadgeAnnotation?
    /// Badges standing in for their places' own icons, until the map has drawn those again.
    private var departingBadges: [DepartingBadge] = []

    @MainActor
    private func reconcileBadge(from oldContents: MapContents, mapView: MLNMapView) {
      guard mapContents.badge != oldContents.badge else { return }
      lowerBadge(mapView: mapView)
      if mapContents.badge != nil { restoreIcons(mapView: mapView) }
      raiseBadge(mapView: mapView)
    }

    /// Swaps the place's pin for its badge, once the map has it.
    @MainActor
    func raiseBadge(mapView: MLNMapView) {
      guard raisedBadge == nil, let style = mapView.style,
        let annotation = mapContents.badge?.raise(in: style)
      else { return }
      raisedBadge = annotation
      removeDepartingBadges(mapView: mapView) { $0.annotation.featureID == annotation.featureID }
      mapView.addAnnotation(annotation)
      updateSelectedPin(mapView: mapView)
    }

    @MainActor
    func lowerBadge(mapView: MLNMapView) {
      guard let raisedBadge else { return }
      self.raisedBadge = nil
      updateSelectedPin(mapView: mapView)
      let departing = DepartingBadge(annotation: raisedBadge)
      departingBadges.append(departing)
      let land = { [weak self, weak mapView] in
        departing.hasLanded = true
        guard let self, let mapView else { return }
        self.restoreIcons(mapView: mapView)
        self.removeDepartingBadges(mapView: mapView) { $0.isReplaced }
      }
      if let view = mapView.view(for: raisedBadge) as? RaisedBadgeView {
        view.lower(completion: land)
      } else {
        land()
      }
    }

    /// Has the map draw the departing places' own icons again.
    @MainActor
    fileprivate func restoreIcons(mapView: MLNMapView) {
      for departing in departingBadges where departing.icon == .hidden {
        departing.icon = .restoring
        if let style = mapView.style {
          SelectedBadge.lower(departing.annotation, in: style)
        }
      }
    }

    @MainActor
    fileprivate func didDrawIcons(mapView: MLNMapView) {
      for departing in departingBadges where departing.icon == .restoring {
        departing.icon = .drawn
      }
      removeDepartingBadges(mapView: mapView) { $0.isReplaced }
    }

    @MainActor
    private func removeDepartingBadges(
      mapView: MLNMapView, where isDone: (DepartingBadge) -> Bool
    ) {
      mapView.removeAnnotations(departingBadges.filter(isDone).map(\.annotation))
      departingBadges.removeAll(where: isDone)
    }

    @MainActor
    private func updateSelectedPin(mapView: MLNMapView) {
      guard let selected = mapContents.selectedPin else { return }
      mapView.view(for: selected.annotation)?.alpha = selectedPinAlpha
    }

    fileprivate var selectedPinAlpha: CGFloat { raisedBadge == nil ? 1 : 0 }

    @MainActor
    func reconcile(newContents: MapContents, mapView: MLNMapView) {
      AssertMainThread()
      var diff = mapContents.diff(newContents: newContents)
      if case .trips(let oldSelected, _) = mapContents,
        case .trips(let newSelected, _) = newContents,
        newSelected.adoptLayers(of: oldSelected)
      {
        diff = MapContents.Diff(
          adds: diff.adds.filter { $0 != .trip(newSelected) },
          removes: diff.removes.filter { $0 != .trip(oldSelected) })
      }
      for remove in diff.removes {
        remove.remove(from: mapView)
      }
      for add in diff.adds {
        add.add(to: mapView)
      }
      let oldContents = self.mapContents
      self.mapContents = newContents
      reconcileSearchedKind(from: oldContents, mapView: mapView)
      reconcileBadge(from: oldContents, mapView: mapView)

      // transit vehicle locations poll to update more often than the rest of the contents
      // so we update them separately
      switch newContents {
      case .trips(let selected, let unselected):
        self.vehicleOverlay.update(mapView: mapView, selected: selected, unselected: unselected)
      case .place, .kind, .pins, .empty:
        self.vehicleOverlay.stop()
      }
      updateTripDurations(mapView: mapView)
    }

    @MainActor
    func mapView(_ mapView: MLNMapView, didTapTripLegId tripLegId: TripLegId) {
      selectGroup(ofTrip: tripLegId.tripId)
    }

    /// Picks the next departure of a trip tapped on the map, as its group's row shows: the map
    /// draws each group of departures once.
    @MainActor
    func selectGroup(ofTrip tripId: UUID) {
      AssertMainThread()
      guard case Result.success(let trips) = self.mapView.tripPlan.trips else {
        assertionFailure("no trips found")
        return
      }
      guard
        let group = TripGroup.group(trips).first(where: {
          $0.trips.contains { $0.id == tripId }
        })
      else {
        assertionFailure("no trip found for tapped id: \(tripId)")
        return
      }
      self.mapView.tripPlan.selectedTrip = group.nextDeparture(at: .now)
    }

    /// Where a picked place goes: shown on its own, or offered as a stop while planning a trip.
    @MainActor
    private var pickedPlace: Binding<Place?> {
      if self.mapView.tripPlan.isEmpty {
        self.mapView.$selectedPlace
      } else {
        Binding(
          get: { self.mapView.tripPlan.stopCandidate },
          set: { self.mapView.tripPlan.stopCandidate = $0 })
      }
    }

    /// Looks up the place at `lngLat`, and picks it unless another was picked in the meantime.
    @MainActor
    func pickPlace(at lngLat: LngLat) {
      pickPlace {
        try await GeocodeClient().details(placeID: .lngLat(lngLat))
          ?? Place(location: lngLat.asCLLocation)
      }
    }

    /// Looks up one of the places of the kind searched for. The geocoder only knows the named ones.
    @MainActor
    private func pickPlace(_ feature: MLNPointFeature, of kind: PlaceKind) {
      let location = LngLat(coord: feature.coordinate)
      let hasName = feature.attribute(forKey: "name") != nil
      let gid = (feature.identifier as? NSNumber).flatMap { Place.gid(tileFeatureID: $0.intValue) }
      pickPlace {
        if hasName, let gid,
          let place = try? await GeocodeClient().details(placeID: .venue(gid: gid))
        {
          return place
        }
        return (try? await GeocodeClient().details(placeID: .kind(kind, at: location)))
          ?? Place(kind: kind, location: location)
      }
    }

    @MainActor
    private func pickPlace(_ lookUp: @escaping () async throws -> Place) {
      let picked = pickedPlace
      let initialPlace = picked.wrappedValue
      Task {
        do {
          let place = try await lookUp()
          await MainActor.run {
            guard initialPlace == picked.wrappedValue else {
              print("ignoring picked place since user has since picked another place.")
              return
            }
            picked.wrappedValue = place
          }
        } catch {
          logger.error("error fetching picked place: \(error)")
        }
      }
    }

    /// The point of interest labeled under `point`, if any.
    @MainActor
    func poi(at point: CGPoint, mapView: MLNMapView) -> MLNPointFeature? {
      // to get layerIds: print(">>>> mapView layers: \(mapView.style!.layers)")
      let poiLayers = Set(["poi_ranked", "poi_transit", "poi_stop"])
      return mapView.visibleFeatures(at: point, styleLayerIdentifiers: poiLayers).first
        as? MLNPointFeature
    }

    @objc
    @MainActor
    func mapView(didTap sender: UITapGestureRecognizer) {
      guard let view = sender.view else {
        assertionFailure("gesture was not in view")
        return
      }
      guard let mapView = view as? MLNMapView else {
        assertionFailure("view hosting gesture was not an MLNMapView")
        return
      }

      let touchPoint = sender.location(in: mapView)
      // Tapping elsewhere on the map dismisses a step's label.
      self.mapView.tripPlan.focusedStep = nil

      if !self.mapView.tripPlan.isEmpty,
        let tripLegId = tripLegId(near: touchPoint, mapView: mapView)
      {
        self.mapView(mapView, didTapTripLegId: tripLegId)
      } else if let searchedKind = mapContents.searchedKind,
        let found = searchedPlace(near: touchPoint, mapView: mapView)
      {
        pickPlace(found, of: searchedKind)
      } else if let poi = poi(at: touchPoint, mapView: mapView) {
        pickPlace(at: LngLat(coord: poi.coordinate))
      }
    }

    /// The closest place of the kind searched for, if any is near `point`.
    @MainActor
    private func searchedPlace(near point: CGPoint, mapView: MLNMapView) -> MLNPointFeature? {
      let slop: CGFloat = 10
      let touchRect = CGRect(origin: point, size: .zero).insetBy(dx: -slop, dy: -slop)
      let distance = { (feature: MLNPointFeature) in
        let drawn = mapView.convert(feature.coordinate, toPointTo: mapView)
        return hypot(drawn.x - point.x, drawn.y - point.y)
      }
      return mapView.visibleFeatures(
        in: touchRect, styleLayerIdentifiers: [PlaceKindLayer.layerIdentifier]
      ).compactMap { $0 as? MLNPointFeature }.min { distance($0) < distance($1) }
    }

    /// The trip leg drawn near `point`, if any.
    @MainActor
    func tripLegId(near point: CGPoint, mapView: MLNMapView) -> TripLegId? {
      // `visibleFeatures(at: point)` requires a very precise tap.
      //
      // Anecdotally, I find myself tapping multiple times before I successfully select the route.
      // so we add some slop and use a Rect selector rather than the point selector
      let slop: CGFloat = 10
      let touchRect = CGRect(
        x: point.x - slop, y: point.y - slop, width: slop * 2, height: slop * 2)
      // If there are multiple features, we return whichever is first, not necessarily which is closest.
      // If this proves problematc, we can sort the results by distance from touchPoint.
      return mapView.visibleFeatures(in: touchRect).lazy.compactMap { feature in
        (feature.identifier as? String).flatMap { try? TripLegId(string: $0) }
      }.first
    }

    @objc
    @MainActor
    func mapView(didLongPress gesture: UILongPressGestureRecognizer) {
      guard let mapView: MLNMapView = gesture.view as? MLNMapView else {
        assertionFailure("mapView was unexpectedly nil")
        return
      }
      guard gesture.state == .began else {
        return
      }
      UIImpactFeedbackGenerator(style: .medium).impactOccurred()
      dropsNextPin = true
      let point = gesture.location(in: mapView)
      pickPlace(at: LngLat(coord: mapView.convert(point, toCoordinateFrom: mapView)))
    }
  }
}

extension MapViewWrapper.Coordinator: @MainActor MLNMapViewDelegate {
  @MainActor
  func mapView(_ mapView: MLNMapView, regionDidChangeAnimated animated: Bool) {
    self.mapView.mapHeading.update(direction: mapView.direction)
    updateOfflineDownloadPrompt(mapView: mapView)
  }

  @MainActor
  func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
    drawSearchedKind(in: style)
    lowerBadge(mapView: mapView)
    restoreIcons(mapView: mapView)
    raiseBadge(mapView: mapView)
  }

  @MainActor
  func mapViewDidBecomeIdle(_ mapView: MLNMapView) {
    didDrawIcons(mapView: mapView)
    raiseBadge(mapView: mapView)
  }

  @MainActor
  func mapViewRegionIsChanging(_ mapView: MLNMapView) {
    if let raisedBadge, let view = mapView.view(for: raisedBadge) as? RaisedBadgeView {
      view.closeUpGrowth = Medallion.growth(zoomLevel: mapView.zoomLevel)
    }
    self.mapView.mapHeading.update(direction: mapView.direction)
  }

  @MainActor
  func updateOfflineDownloadPrompt(mapView: MLNMapView) {
    // Check if offline map feature is enabled and we're in offline mode
    guard Env.current.preferences.offlineMapFeatureEnabled,
      Env.current.preferences.offlineMode
    else {
      Task {
        self.mapView.showOfflineDownloadPrompt = false
      }
      return
    }

    let visibleBounds = BBox(mlnCoordinateBounds: mapView.visibleCoordinateBounds)
    let hasFullCoverage = Env.current.preferences.offlineRegions.contains {
      (region: OfflineRegion) in
      region.bounds.covers(visibleBounds)
    }

    let showOfflineDownloadPrompt = !hasFullCoverage
    if self.mapView.showOfflineDownloadPrompt != showOfflineDownloadPrompt {
      Task {
        self.mapView.showOfflineDownloadPrompt = showOfflineDownloadPrompt
      }
    }
  }

  @MainActor
  func mapView(_ mapView: MLNMapView, didSelect annotation: MLNAnnotation) {
    if let vehicle = annotation as? TransitVehicleAnnotation {
      self.selectTrip(runningPattern: vehicle.vehicle.patternCode)
      return
    }
    if let duration = annotation as? TripDurationAnnotation {
      mapView.deselectAnnotation(annotation, animated: false)
      if !duration.isSelected {
        self.selectGroup(ofTrip: duration.trip.id)
      }
      return
    }
    if let climbAnnotation = annotation as? SteepClimbAnnotation {
      // so tapping the same climb again picks it again
      mapView.deselectAnnotation(annotation, animated: false)
      self.mapView.tripPlan.isShowingSteps = true
      self.mapView.tripPlan.select(climb: climbAnnotation.climb, of: climbAnnotation.elevation)
      return
    }
    switch self.mapContents {
    case .trips, .place, .kind, .empty:
      break
    case .pins(selected: _, let unselected):
      if let mapPlace = unselected.first(where: { $0.annotation.isEqual(annotation) }) {
        switch mapPlace.place {
        case .place(let place):
          self.mapView.selectedPlace = place
        case .tripPlace(let tripPlace):
          assertionFailure(
            "selecting 'TripPlace': \(tripPlace) not currently supported (or expected)")
        }
      }
    }
  }

  /// Picks the trip a tapped vehicle is running, leaving the selection alone when the rider is
  /// already on it or when no trip on screen runs the pattern.
  @MainActor
  private func selectTrip(runningPattern patternCode: String) {
    let tripPlan = self.mapView.tripPlan
    guard case .success(let trips) = tripPlan.trips,
      tripPlan.selectedTrip?.patternCodes.contains(patternCode) != true,
      let trip = trips.first(where: { $0.patternCodes.contains(patternCode) })
    else {
      return
    }
    tripPlan.selectedTrip = trip
  }

  @MainActor
  func mapViewDidFinishRenderingMap(_ mapView: MLNMapView, fullyRendered: Bool) {
    guard fullyRendered, !self.mapView.isAwaitingUserLocation else { return }
    revealMap()
  }

  @MainActor
  func mapViewDidFailLoadingMap(_ mapView: MLNMapView, withError error: any Error) {
    print(">>failed to load: \(error)")
  }

  @MainActor
  func mapView(
    _ mapView: MLNMapView, tileDidTriggerAction operation: MLNTileOperation, x: Int, y: Int, z: Int,
    wrap: Int, overscaledZ: Int, sourceID: String
  ) {
    // Failures only: this fires for every operation on every tile. Why a tile
    // failed is in MapLibre's own log, see the MLNLoggingConfiguration handler.
    guard case .error = operation else { return }
    logger.error(
      "tile error: \(z)/\(x)/\(y) (overscaledZ: \(overscaledZ), wrap: \(wrap)) source: \(sourceID)"
    )
  }

  @MainActor
  func mapView(_ mapView: MLNMapView, annotationCanShowCallout annotation: MLNAnnotation) -> Bool {
    annotation is TransitVehicleAnnotation
  }

  @MainActor
  func mapView(_ mapView: MLNMapView, calloutViewFor annotation: MLNAnnotation)
    -> (any MLNCalloutView)?
  {
    guard let vehicleAnnotation = annotation as? TransitVehicleAnnotation else {
      return nil
    }
    return TransitVehicleCalloutView(annotation: vehicleAnnotation)
  }

  @MainActor
  private func pinView() -> PinMarkerView {
    let view = PinMarkerView()
    if dropsNextPin {
      dropsNextPin = false
      view.prepareToDrop()
      // Once it's on the map, so it animates from where it lands.
      DispatchQueue.main.async { view.drop() }
    }
    return view
  }

  @MainActor
  func mapView(_ mapView: MLNMapView, viewFor annotation: MLNAnnotation)
    -> MLNAnnotationView?
  {
    if let vehicleAnnotation = annotation as? TransitVehicleAnnotation {
      return TransitVehicleMarkerView(
        vehicle: vehicleAnnotation.vehicle, isFaded: vehicleAnnotation.isFaded)
    }
    if let climbAnnotation = annotation as? SteepClimbAnnotation {
      let view = SteepClimbMarkerView(climb: climbAnnotation.climb)
      view.isEmphasized = climbAnnotation.climb == focusedClimb
      return view
    }
    if let callout = annotation as? StepCalloutAnnotation {
      return StepCalloutView(label: callout.label)
    }
    if let duration = annotation as? TripDurationAnnotation {
      return TripDurationView(
        duration: duration.trip.durationFormatted, isSelected: duration.isSelected,
        tail: CalloutTail(labelAngle: duration.bearing - mapView.direction))
    }
    if annotation is ViaAnnotation {
      return ViaMarkerView()
    }
    if annotation is ElevationScrubberAnnotation {
      let view = ElevationScrubberView()
      view.onDrag = { [weak self] coordinate in
        self?.dragElevationScrubber(to: coordinate)
      }
      return view
    }

    if let stopCandidateAnnotation, annotation === stopCandidateAnnotation {
      return pinView()
    }
    if let raisedBadge = annotation as? RaisedBadgeAnnotation {
      let view = RaisedBadgeView(
        image: raisedBadge.image,
        closeUpGrowth: Medallion.growth(zoomLevel: mapView.zoomLevel))
      // Once it's on the map, so it animates from where it lands.
      DispatchQueue.main.async { view.rise() }
      return view
    }
    guard let pointAnnotation = annotation as? MLNPointAnnotation,
      let marker = PlaceMarker.markerLookup[pointAnnotation]
    else {
      return nil
    }
    switch marker.style {
    case .pin:
      let view = pinView()
      if marker == mapContents.selectedPin {
        view.alpha = selectedPinAlpha
      }
      return view
    case .start:
      let view = MLNAnnotationView()
      view.addSubview(StartMarkerView())
      return view
    case .selectedTripTransfer:
      let view = MLNAnnotationView()
      view.addSubview(TransferMarkerView(isSelected: true))
      return view
    case .unselectedTripTransfer:
      let view = MLNAnnotationView()
      view.addSubview(TransferMarkerView(isSelected: false))
      return view
    }
  }

  @MainActor
  func mapView(_ mapView: MLNMapView, didChange mode: MLNUserTrackingMode, animated: Bool) {
    Task {
      logger.debug("MLNUserTrackingMode didChange: \(debugString(mode))")
      switch mode {
      case .none:
        if self.mapView.userLocationManager.state == .following {
          self.mapView.userLocationManager.state = .showing
        }
      case .follow, .followWithHeading, .followWithCourse:
        if self.mapView.userLocationManager.state != .following {
          self.mapView.userLocationManager.state = .following
        }
      @unknown default:
        assertionFailure("unexpected MLNUserTrackingModeL \(String(describing: mode))")
      }
    }
  }
}

// Extend default delegate implementation
extension MapViewWrapper.Coordinator: MLNLocationManagerDelegate {

  // Explicit objc bindings avoid an error while compiling preview
  // Otherwise there's a conflict between method names
  @objc(locationManager:didUpdateLocations:)
  func locationManager(_ manager: any MLNLocationManager, didUpdate locations: [CLLocation]) {
    AssertMainThread()
    self.originalLocationManagerDelegate?.locationManager(manager, didUpdate: locations)

    guard let mostRecentLocation = locations.last else {
      logger.error("mostRecentLocation was unexpectedly nil in locationManger(_:didUpdate)")
      return
    }
    self.mapView.userLocationManager.mostRecentUserLocation = mostRecentLocation
  }

  // Explicit objc bindings avoid an error while compiling preview
  // Otherwise there's a conflict between method names
  @objc(locationManager:didUpdateHeading:)
  func locationManager(_ manager: any MLNLocationManager, didUpdate newHeading: CLHeading) {
    AssertMainThread()
    self.originalLocationManagerDelegate?.locationManager(manager, didUpdate: newHeading)
  }

  func locationManagerShouldDisplayHeadingCalibration(_ manager: any MLNLocationManager) -> Bool {
    AssertMainThread()
    return self.originalLocationManagerDelegate?.locationManagerShouldDisplayHeadingCalibration(
      manager) ?? false
  }

  func locationManager(_ manager: any MLNLocationManager, didFailWithError error: any Error) {
    AssertMainThread()
    self.originalLocationManagerDelegate?.locationManager(manager, didFailWithError: error)
  }

  func locationManagerDidChangeAuthorization(_ manager: any MLNLocationManager) {
    AssertMainThread()
    self.originalLocationManagerDelegate?.locationManagerDidChangeAuthorization(manager)

    logger.info(
      "locationManagerDidChangeAuthorization. manager.authorizationStatus \(format(authorizationStatus: manager.authorizationStatus))"
    )
    if manager.authorizationStatus == .denied {
      self.mapView.userLocationManager.state = .denied
    }
  }
}

func debugString(_ trackingMode: MLNUserTrackingMode) -> String {
  switch trackingMode {
  case .none:
    "None"
  case .follow:
    "Follow"
  case .followWithHeading:
    "FollowWithHeading"
  case .followWithCourse:
    "FollowWithCourse"
  @unknown default:
    "unknown - rawValue:\(trackingMode.rawValue)"
  }
}

extension Bounds {
  var mlnBounds: MLNCoordinateBounds {
    MLNCoordinateBounds(sw: self.min.asCoordinate, ne: self.max.asCoordinate)
  }
}

extension MLNStyle {
  var firstSymbolLayer: MLNSymbolStyleLayer? {
    self.layers.compactMap { $0 as? MLNSymbolStyleLayer }.first
  }
}

private func format(authorizationStatus status: CLAuthorizationStatus) -> String {
  switch status {
  case .notDetermined:
    "notDetermined"
  case .restricted:
    "restricted"
  case .denied:
    "denied"
  case .authorizedAlways:
    "authorizedAlways"
  case .authorizedWhenInUse:
    "authorizedWhenInUse"
  @unknown default:
    "unknown: \(status)"
  }
}

struct OfflineDownloadPrompt: View {
  @Binding var isPresented: Bool
  @State private var showDownload = false

  var body: some View {
    HStack {
      VStack(alignment: .leading, spacing: Space.xs) {
        Text("This area not yet downloaded")
          .hwText(.heading)
        Text("Download this area for offline use")
          .hwText(.secondary)
      }
      Spacer()
      Button(action: {
        showDownload = true
      }) {
        Text("Download")
          .fontWeight(.semibold)
      }
      .buttonStyle(.borderedProminent)

      Button(action: {
        isPresented = false
      }) {
        Image(systemName: "xmark")
          .foregroundColor(.secondary)
      }
    }
    .padding()
    .sheet(isPresented: $showDownload) {
      AddOfflineRegionView()
    }
  }
}

#Preview("MapView") {
  let tripPlan = ObservedObject(initialValue: FixtureData.transitTripPlan)
  let searchQueue = Binding.constant(SearchQueue(mostRecentResults: FixtureData.places.all))
  return MapViewWrapper(
    searchResults: searchQueue.mostRecentResults, searchedKind: nil,
    selectedPlace: tripPlan.projectedValue.navigateTo,
    pendingMapFocus: .constant(nil),
    tripPlan: tripPlan.wrappedValue,
    showOfflineDownloadPrompt: .constant(false),
    mapHeading: MapHeading()
  )
  .edgesIgnoringSafeArea(.all)
}

private var reportedEncodings = Set<String>()
private let reportedEncodingsLock = NSLock()

extension MapViewWrapper.Coordinator: MLNNetworkConfigurationDelegate {
  func willSend(_ request: NSMutableURLRequest) -> NSMutableURLRequest {
    // Martin serves MVT unless the request asks for MLT, and MapLibre doesn't
    // add this itself — without it the "mlt" source silently returns MVT.
    if request.url?.path.contains("/tileserver/areamap-mlt") == true {
      request.setValue("application/vnd.maplibre-tile", forHTTPHeaderField: "Accept")
    }
    return request
  }

  func didReceive(_ response: MLNNetworkResponse) -> MLNNetworkResponse {
    // The style asking for MLT doesn't prove Martin sent it, so report what
    // each source actually serves — once per source, not once per tile.
    guard let http = response.response as? HTTPURLResponse,
      let path = http.url?.path,
      let source = path.split(separator: "/").dropLast(3).last,
      // A 304 carries no Content-Type, so it says nothing about the encoding.
      http.statusCode != 304,
      let contentType = http.value(forHTTPHeaderField: "Content-Type")
    else {
      return response
    }

    let key = "\(source)|\(contentType)"
    reportedEncodingsLock.lock()
    let isNew = reportedEncodings.insert(key).inserted
    reportedEncodingsLock.unlock()
    if isNew {
      logger.info("tile source '\(source)' is serving \(contentType)")
    }
    return response
  }
}

func mlnLogLevelName(_ level: MLNLoggingLevel) -> String {
  switch level {
  case .none: "none"
  case .fault: "fault"
  case .error: "error"
  case .warning: "warning"
  case .info: "info"
  case .debug: "debug"
  case .verbose: "verbose"
  @unknown default: "unknown"
  }
}

func opName(_ op: MLNTileOperation) -> String {
  switch op {
  case .requestedFromCache:
    ".requestedFromCache"
  case .requestedFromNetwork:
    ".requestedFromNetwork"
  case .loadFromNetwork:
    ".loadFromNetwork"
  case .loadFromCache:
    ".loadFromCache"
  case .startParse:
    ".startParse"
  case .endParse:
    ".endParse"
  case .error:
    ".error"
  case .cancelled:
    ".cancelled"
  case .nullOp:
    ".nullOp"
  @unknown default:
    "unknown"
  }
}
