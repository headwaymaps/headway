//
//  CarPlayController.swift
//  maps.earth
//

import CarPlay
import Combine
import FerrostarCarPlayUI
import FerrostarCore
import FerrostarCoreFFI
import FerrostarMapLibreUI
import FerrostarSwiftUI
import MapKit
import MapLibre
import MapLibreSwiftDSL
import MapLibreSwiftUI
import MapboxDirections
import SwiftUI
import Turf

private let logger = FileLogger()

/// Drives the car's templates from the navigator the phone shares.
@MainActor
final class CarPlayController: NSObject, CPMapTemplateDelegate, CPSearchTemplateDelegate {
  private let interfaceController: CPInterfaceController
  private let mapTemplate: CPMapTemplate
  private let navigator = Env.current.navigator
  private let window: CPWindow
  private let map: CarPlayMap
  private let tripPlan = Env.current.tripPlan!

  /// The navigator's session, tracked here since `$session` publishes before the navigator
  /// itself changes.
  private var session: NavigationSession?
  private var tripSession: CPNavigationSession?
  /// One per previewed trip.
  private var previewCPTrips: [CPTrip] = []
  /// The routes to drive the previewed trips by, fetched ahead so GO starts at once.
  private var driveRoutes: Task<[MapboxDirections.Route], Error>?
  private var sessionSubscription: AnyCancellable?
  private var tripPlanSubscription: AnyCancellable?
  private var navigationStateSubscription: AnyCancellable?
  private var followingSubscription: AnyCancellable?

  init(interfaceController: CPInterfaceController, mapTemplate: CPMapTemplate, window: CPWindow) {
    self.interfaceController = interfaceController
    self.mapTemplate = mapTemplate
    self.window = window
    map = CarPlayMap(window: window)
    super.init()

    let mapController = CarPlayMapController(
      rootView: CarPlayMapView(navigator: navigator, map: map))
    // MapLibre draws the puck in the map's tint, which CarPlay otherwise leaves white.
    mapController.view.tintColor = .systemBlue
    window.rootViewController = mapController
    mapTemplate.mapDelegate = self
    // Dark gray. CarPlay picks the text color, white, to contrast with it.
    mapTemplate.guidanceBackgroundColor = UIColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1)
    Env.current.coreLocationProvider.startUpdating()

    sessionSubscription = navigator.$session.sink { [weak self] session in
      self?.sessionDidChange(session)
    }
    tripPlanSubscription = Publishers.Merge3(
      tripPlan.$trips.map { _ in () }, tripPlan.$selectedTrip.map { _ in () },
      tripPlan.$mode.map { _ in () }
    )
    // After the change lands, once for changes made together.
    .debounce(for: 0, scheduler: RunLoop.main)
    .sink { [weak self] in self?.tripPlanDidChange() }
    followingSubscription = map.$camera.map(\.isFollowing).removeDuplicates().dropFirst()
      .sink { [weak self] _ in
        // After the change lands, since `updateButtons` reads it.
        DispatchQueue.main.async { self?.updateButtons() }
      }
    tripPlanDidChange()
    askToDriveSafely()
  }

  private static let agreedToDriveSafelyKey = "carPlayAgreedToDriveSafely"

  /// Once, before the app is first used in the car.
  private func askToDriveSafely() {
    guard !UserDefaults.standard.bool(forKey: Self.agreedToDriveSafelyKey) else { return }
    let alert = CPAlertTemplate(
      titleVariants: [
        "I agree to drive safely, and not to let maps.earth distract me from the road.",
        "I agree to drive safely.",
      ],
      actions: [
        CPAlertAction(title: "I Agree", style: .default) { [weak self] _ in
          UserDefaults.standard.set(true, forKey: Self.agreedToDriveSafelyKey)
          self?.interfaceController.dismissTemplate(animated: true, completion: logFailure)
        }
      ])
    interfaceController.presentTemplate(alert, animated: false, completion: logFailure)
  }

  private var currentLocation: CLLocation? {
    Env.current.coreLocationProvider.lastLocation?.clLocation
  }

  private var units: MKDistanceFormatter.Units {
    searcher.measurementSystem == .metric ? .metric : .imperial
  }

  // MARK: Navigation

  private func sessionDidChange(_ session: NavigationSession?) {
    // Clear the map when a drive is finished.
    if self.session != nil, session == nil {
      tripPlan.clear()
      mapTemplate.dismissNavigationAlert(animated: true) { _ in }
    }
    self.session = session
    tripSession?.cancelTrip()
    tripSession = nil
    navigationStateSubscription = nil

    map.navigationState = session?.navigationState
    if let session {
      hidePreview()
      map.startNavigating(
        from: session.navigationState?.preferredUserLocation?.clLocation
          ?? currentLocation
          ?? CLLocation(
            latitude: session.route.geometry[0].lat, longitude: session.route.geometry[0].lng))
      tripSession = mapTemplate.startNavigationSession(for: session.cpTrip)
      navigationStateSubscription = session.$navigationState.sink { [weak self] state in
        self?.navigationStateDidChange(state)
      }
    }
    recenter()
    updateButtons()
    tripPlanDidChange()
  }

  private func navigationStateDidChange(_ state: NavigationState?) {
    map.navigationState = state
    guard let state, let tripSession else { return }
    if case .complete = state.tripState {
      tripSession.finishTrip()
      self.tripSession = nil
      showArrival()
    } else {
      // Ours, with a white arrow for our dark card, and the next step's off the route.
      if let step = state.remainingSteps?.first,
        let instruction = state.currentVisualInstruction ?? step.visualInstructions.first,
        tripSession.upcomingManeuvers.first?.visualInstruction != instruction
      {
        tripSession.upcomingManeuvers = [maneuver(for: instruction, of: step)]
      }
      state.updateEstimates(mapTemplate: mapTemplate, session: tripSession, units: units)
    }
  }

  /// Ferrostar's maneuver, with a white arrow for our dark card.
  private func maneuver(
    for instruction: FerrostarCoreFFI.VisualInstruction, of step: FerrostarCoreFFI.RouteStep
  ) -> CPManeuver {
    let maneuver = instruction.maneuver(
      stepDuration: step.duration,
      stepDistance: CarPlayMeasurementLength(units: units, distance: step.distance).rounded())
    maneuver.symbolImage = maneuver.symbolImage?.filled(with: .white)
    return maneuver
  }

  // MARK: Buttons

  private func recenter() {
    map.camera = session == nil ? CarPlayMap.browsingCamera : TravelMode.car.navigationCamera
  }

  private func showArrival() {
    let arrived = session?.destination.name.map { "Arrived at \($0)" }
    mapTemplate.present(
      navigationAlert: CPNavigationAlert(
        titleVariants: [arrived, "Arrived"].compactMap { $0 }, subtitleVariants: nil, image: nil,
        primaryAction: CPAlertAction(title: "Done", style: .default) { [weak self] _ in
          self?.navigator.stop()
        },
        secondaryAction: nil, duration: 0),
      animated: true)
  }

  private func updateButtons() {
    let isPanning = mapTemplate.isPanningInterfaceVisible
    // While driving, the bar gives the turn card the top until the screen is touched.
    mapTemplate.automaticallyHidesNavigationBar = session != nil && !isPanning
    if isPanning {
      mapTemplate.leadingNavigationBarButtons = []
      mapTemplate.trailingNavigationBarButtons = [
        CPBarButton(title: "Done") { [weak self] _ in
          self?.mapTemplate.dismissPanningInterface(animated: true)
        }
      ]
    } else if session != nil {
      mapTemplate.leadingNavigationBarButtons = []
      mapTemplate.trailingNavigationBarButtons = [
        CPBarButton(title: "End") { [weak self] _ in self?.navigator.stop() }
      ]
    } else if !map.previewTrips.isEmpty {
      mapTemplate.leadingNavigationBarButtons = [
        CPBarButton(title: "Cancel") { [weak self] _ in self?.tripPlan.clear() }
      ]
      mapTemplate.trailingNavigationBarButtons = []
    } else {
      mapTemplate.leadingNavigationBarButtons = [
        CPBarButton(title: "Favorites") { [weak self] _ in self?.showFavorites() },
        CPBarButton(title: "Search") { [weak self] _ in self?.showSearch() },
      ]
      mapTemplate.trailingNavigationBarButtons = []
    }

    let zoomIn = CarPlayMapButtons.zoomIn { [weak self] in self?.map.zoom(by: 1) }
    let zoomOut = CarPlayMapButtons.zoomOut { [weak self] in self?.map.zoom(by: -1) }
    guard !isPanning else {
      mapTemplate.mapButtons = [zoomIn, zoomOut]
      return
    }
    let mute = session.map { session in
      let spokenInstructions = session.ferrostarCore.spokenInstructionObserver
      return CarPlayMapButtons.toggleMute(spokenInstructions.isMuted) { [weak self] in
        spokenInstructions.toggleMute()
        self?.updateButtons()
      }
    }
    let pan = CarPlayMapButtons.pan { [weak self] in
      self?.mapTemplate.showPanningInterface(animated: true)
    }
    let recenter =
      map.camera.isFollowing
      ? nil : CarPlayMapButtons.camera(.showRecenter { [weak self] in self?.recenter() })
    // CarPlay shows at most four, so while driving off the route, recentering displaces panning,
    // which a drag still does.
    let showsPan = mute == nil || recenter == nil
    mapTemplate.mapButtons = [mute, showsPan ? pan : nil, zoomIn, zoomOut, recenter].compactMap {
      $0
    }
  }

  // MARK: Panning

  func mapTemplateDidShowPanningInterface(_ mapTemplate: CPMapTemplate) {
    updateButtons()
  }

  func mapTemplateDidDismissPanningInterface(_ mapTemplate: CPMapTemplate) {
    updateButtons()
  }

  func mapTemplate(_ mapTemplate: CPMapTemplate, panWith direction: CPMapTemplate.PanDirection) {
    map.nudge(direction)
  }

  /// `translation` is since the last update, not since the drag began.
  func mapTemplate(
    _ mapTemplate: CPMapTemplate, didUpdatePanGestureWithTranslation translation: CGPoint,
    velocity: CGPoint
  ) {
    map.drag(by: CGVector(dx: translation.x, dy: translation.y))
  }

  func mapTemplate(_ mapTemplate: CPMapTemplate, didEndPanGestureWithVelocity velocity: CGPoint) {
    map.endDrag()
  }

  // MARK: Destinations

  private func showFavorites() {
    let items = Env.current.preferences.favoritePlaces.map { favorite in
      let item = favorite.asPlace.cpListItem
      item.handler = { [weak self] _, completion in
        self?.plan(to: favorite.asPlace)
        completion()
      }
      return item
    }
    let favorites = CPListTemplate(title: "Favorites", sections: [CPListSection(items: items)])
    favorites.emptyViewTitleVariants = ["No Favorites"]
    favorites.emptyViewSubtitleVariants = ["Add favorites in the app on your phone"]
    interfaceController.pushTemplate(favorites, animated: true, completion: logFailure)
  }

  private func showSearch() {
    let searchTemplate = CPSearchTemplate()
    searchTemplate.delegate = self
    interfaceController.pushTemplate(searchTemplate, animated: true, completion: logFailure)
  }

  func searchTemplate(
    _ searchTemplate: CPSearchTemplate, updatedSearchText searchText: String,
    completionHandler: @escaping ([CPListItem]) -> Void
  ) {
    guard !searchText.isEmpty else {
      completionHandler([])
      return
    }
    let focus = currentLocation.map { LngLat(coord: $0.coordinate) }
    Task {
      do {
        let places = try await GeocodeClient().autocomplete(text: searchText, focus: focus)
        completionHandler(places.map(\.cpListItem))
      } catch {
        logger.error("CarPlay search failed: \(error)")
        completionHandler([])
      }
    }
  }

  func searchTemplate(
    _ searchTemplate: CPSearchTemplate, selectedResult item: CPListItem,
    completionHandler: @escaping () -> Void
  ) {
    plan(to: item.userInfo as! Place)
    completionHandler()
  }

  // MARK: Trip preview

  /// Plans a drive from here to `destination`, which the phone shows too.
  private func plan(to destination: Place) {
    guard let currentLocation else {
      showAlert("Your location isn't available yet")
      return
    }
    if interfaceController.templates.count > 1 {
      interfaceController.popToRootTemplate(animated: true, completion: logFailure)
    }
    tripPlan.setStops([
      TripStop(place: Place(currentLocation: currentLocation)), TripStop(place: destination),
    ])
  }

  /// Previews the plan's drives, selecting the one the phone has selected.
  private func tripPlanDidChange() {
    guard session == nil else { return }
    guard tripPlan.mode == .car, case .success(let trips) = tripPlan.trips, !trips.isEmpty else {
      if !map.previewTrips.isEmpty {
        hidePreview()
      }
      return
    }
    let selected = tripPlan.selectedTrip.flatMap(trips.firstIndex(of:)) ?? 0
    if trips != map.previewTrips {
      showPreview(trips, selected: selected)
    } else if selected != map.selectedRoute {
      mapTemplate.showTripPreviews(
        previewCPTrips, selectedTrip: previewCPTrips[selected], textConfiguration: nil)
      showEstimates(selected)
      map.selectedRoute = selected
    }
  }

  /// The card's distance and arrival time, which it shows only once told after a trip is shown.
  private func showEstimates(_ idx: Int) {
    let trip = map.previewTrips[idx]
    mapTemplate.updateEstimates(
      CPTravelEstimates(
        distanceRemaining: CarPlayMeasurementLength(units: units, distance: trip.distanceMeters)
          .rounded(), timeRemaining: trip.duration),
      for: previewCPTrips[idx])
  }

  private func showPreview(_ trips: [Trip], selected: Int) {
    map.preview(trips, selected: selected)
    // A CPTrip per trip, so the card's arrows step through them.
    previewCPTrips = trips.enumerated().map { index, trip in
      let summary = trip.summary(units: units)
      let choice = CPRouteChoice(
        summaryVariants: [summary], additionalInformationVariants: [],
        selectionSummaryVariants: [summary])
      choice.userInfo = index
      return CPTrip(
        origin: MKMapItem(
          placemark: MKPlacemark(coordinate: trip.from.location.asCLLocation.coordinate)),
        destination: trip.to.mkMapItem, routeChoices: [choice])
    }
    mapTemplate.showTripPreviews(
      previewCPTrips, selectedTrip: previewCPTrips[selected], textConfiguration: nil)
    previewCPTrips.indices.forEach(showEstimates)
    let first = trips[0]
    driveRoutes?.cancel()
    driveRoutes = Task {
      try await DirectionsService().routes(
        from: first.from, vias: first.vias.map(\.location), to: first.to, mode: .car,
        transitWithBike: false)
    }
    updateButtons()
  }

  func mapTemplate(
    _ mapTemplate: CPMapTemplate, selectedPreviewFor trip: CPTrip, using routeChoice: CPRouteChoice
  ) {
    let selected = routeChoice.userInfo as! Int
    showEstimates(selected)
    map.selectedRoute = selected
    tripPlan.selectedTrip = map.previewTrips[selected]
  }

  private func hidePreview() {
    previewCPTrips = []
    driveRoutes?.cancel()
    driveRoutes = nil
    map.endPreview()
    mapTemplate.hideTripPreviews()
    updateButtons()
  }

  func mapTemplate(
    _ mapTemplate: CPMapTemplate, startedTrip trip: CPTrip, using routeChoice: CPRouteChoice
  ) {
    let selected = routeChoice.userInfo as! Int
    guard let driveRoutes else { return }
    Task {
      do {
        let routes = try await driveRoutes.value
        navigator.start(
          route: routes[selected], travelMode: .car, measurementSystem: searcher.measurementSystem)
      } catch {
        logger.error("CarPlay routing failed: \(error)")
        showAlert("Couldn't find a route")
      }
    }
  }

  func mapTemplateDidCancelNavigation(_ mapTemplate: CPMapTemplate) {
    navigator.stop()
  }

  private func showAlert(_ title: String) {
    guard interfaceController.presentedTemplate == nil else { return }
    let alert = CPAlertTemplate(
      titleVariants: [title],
      actions: [
        CPAlertAction(title: "OK", style: .cancel) { [weak self] _ in
          self?.interfaceController.dismissTemplate(animated: true, completion: logFailure)
        }
      ])
    interfaceController.presentTemplate(alert, animated: true, completion: logFailure)
  }
}

/// For CarPlay's template changes, which raise when one fails without a completion handler.
private func logFailure(_ success: Bool, _ error: Error?) {
  if let error {
    logger.error("CarPlay template change failed: \(error)")
  }
}

/// The camera on the car's map, and the routes it previews.
@MainActor
final class CarPlayMap: ObservableObject {
  /// Top down, following us, for when we're not navigating.
  static let browsingCamera = MapViewCamera.trackUserLocationWithCourse(
    zoom: startingZoom, pitch: 0)

  /// Where we last were, so the map doesn't fly in from 0,0 before following us.
  let startingCoordinate: CLLocationCoordinate2D?
  static let startingZoom: Double = 16
  @Published var camera: MapViewCamera
  @Published var navigationState: NavigationState?
  /// The map as drawn, for moving it by screen points.
  var proxy: MapViewProxy?
  private let navigatingLocation = StaticLocationManager(initialLocation: CLLocation())
  var locationManagers: NavigationLocationManagerConfiguration {
    NavigationLocationManagerConfiguration(navigatingLocationManager: navigatingLocation)
  }

  /// Starts the puck at `location`, rather than flying in from 0,0 once navigation reports one.
  func startNavigating(from location: CLLocation) {
    navigatingLocation.lastLocation = location
  }

  /// The part of the map the trip preview's card covers, which framing keeps clear of.
  @Published private(set) var previewInset: UIEdgeInsets?
  /// What CarPlay's trip card, bars and buttons cover.
  var safeArea = UIEdgeInsets.zero {
    didSet {
      guard previewInset != nil, safeArea != oldValue else { return }
      previewInset = safeArea
      labelPreviewRoutes()
    }
  }
  private let window: CPWindow
  private var screen: CGSize { window.bounds.size }
  @Published private(set) var previewTrips: [Trip] = []
  @Published var selectedRoute = 0 {
    didSet { labelPreviewRoutes() }
  }
  /// How long each previewed route takes, rendered for the map, by route.
  @Published private(set) var previewLabels: [RoutePreviewLayers.Label?] = []

  init(window: CPWindow) {
    self.window = window
    startingCoordinate = CLLocationManager().location?.coordinate
    camera =
      startingCoordinate.map { .center($0, zoom: Self.startingZoom) } ?? Self.browsingCamera
  }

  /// The column of map buttons, below the space CarPlay leaves above them.
  private var mapButtonsFrame: CGRect {
    let above = window.mapButtonSafeAreaLayoutGuide.layoutFrame
    return CGRect(
      x: above.minX, y: above.maxY, width: screen.width - above.minX,
      height: screen.height - above.maxY)
  }

  private func labelPreviewRoutes() {
    let render = { (idx: Int, tail: CalloutTail) -> UIImage? in
      let renderer = ImageRenderer(
        content: TripDurationCallout(
          duration: self.previewTrips[idx].durationFormatted, isSelected: idx == self.selectedRoute,
          tail: tail))
      renderer.scale = UIScreen.main.scale
      return renderer.uiImage
    }
    let placements = TripLabelPlacement.placements(
      for: previewTrips.map(\.geometry),
      on: labelScreen { render($0, .bottomLeading)?.size ?? .zero })
    previewLabels = zip(previewTrips.indices, placements).map { idx, placement in
      guard let placement else { return nil }
      let tail = CalloutTail(labelAngle: placement.bearing)
      guard let image = render(idx, tail) else { return nil }
      return RoutePreviewLayers.Label(point: placement.point, tail: tail, image: image)
    }
  }

  /// The previewed map as framed now, its obstacles the card and the map buttons.
  private func labelScreen(labelSize: (Int) -> CGSize) -> LabelScreen? {
    guard let inset = previewInset,
      case .rect(let box, let padding) = camera.state
    else { return nil }
    let bounds = CGRect(origin: .zero, size: screen)
    return LabelScreen(
      bounds: bounds.insetBy(dx: 4, dy: 4),
      obstacles: [CGRect(x: 0, y: 0, width: inset.left, height: screen.height), mapButtonsFrame],
      labelSizes: previewTrips.indices.map(labelSize),
      fitting: box,
      into: bounds.inset(by: inset).inset(by: padding))
  }

  /// Frames all of `trips` beside the trip preview card, which covers the leading part of the map.
  func preview(_ trips: [Trip], selected: Int) {
    let box = BoundingBox(from: trips.flatMap(\.geometry.coordinates))!
    previewInset = safeArea
    camera = .boundingBox(
      MLNCoordinateBounds(sw: box.southWest, ne: box.northEast),
      edgePadding: UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16))
    previewTrips = trips
    selectedRoute = selected
  }

  /// A framed area, as in a preview, zooms by shrinking or growing around its center, since the
  /// map that knows its actual zoom isn't ours to ask.
  func zoom(by increment: Double) {
    guard case .rect(let box, let padding) = camera.state else {
      camera.incrementZoom(by: increment)
      return
    }
    let factor = pow(2, -increment) / 2
    let center = CLLocationCoordinate2D(
      latitude: (box.sw.latitude + box.ne.latitude) / 2,
      longitude: (box.sw.longitude + box.ne.longitude) / 2)
    let halfLat = (box.ne.latitude - box.sw.latitude) * factor
    let halfLng = (box.ne.longitude - box.sw.longitude) * factor
    camera = .boundingBox(
      MLNCoordinateBounds(
        sw: CLLocationCoordinate2D(
          latitude: center.latitude - halfLat, longitude: center.longitude - halfLng),
        ne: CLLocationCoordinate2D(
          latitude: center.latitude + halfLat, longitude: center.longitude + halfLng)),
      edgePadding: padding)
    labelPreviewRoutes()
  }

  /// Moves the map a quarter of the screen toward `direction`, for the panning interface's arrows.
  func nudge(_ direction: CPMapTemplate.PanDirection) {
    let dx = screen.width / 4
    let dy = screen.height / 4
    var offset = CGVector.zero
    if direction.contains(.left) { offset.dx += dx }
    if direction.contains(.right) { offset.dx -= dx }
    if direction.contains(.up) { offset.dy += dy }
    if direction.contains(.down) { offset.dy -= dy }
    move(by: offset, animated: true)
    labelPreviewRoutes()
  }

  /// Moves the map's content with a finger dragging it by `offset`.
  func drag(by offset: CGVector) {
    move(by: offset, animated: false)
  }

  func endDrag() {
    camera.animated = true
    labelPreviewRoutes()
  }

  /// Moves the map's content by `offset` screen points, keeping a previewed area framed.
  private func move(by offset: CGVector, animated: Bool) {
    guard let proxy else { return }
    let drawnCenter = proxy.centerCoordinate
    let drawnCenterPoint = proxy.convert(drawnCenter, toPointTo: nil)
    let target = proxy.convert(
      CGPoint(x: drawnCenterPoint.x - offset.dx, y: drawnCenterPoint.y - offset.dy),
      toCoordinateFrom: nil)
    let dLat = target.latitude - drawnCenter.latitude
    let dLng = target.longitude - drawnCenter.longitude
    let shift = { (coordinate: CLLocationCoordinate2D) in
      CLLocationCoordinate2D(
        latitude: coordinate.latitude + dLat, longitude: coordinate.longitude + dLng)
    }
    // From the camera last set rather than the one drawn, which a drag can outpace.
    switch camera.state {
    case .rect(let box, let padding):
      camera = .boundingBox(
        MLNCoordinateBounds(sw: shift(box.sw), ne: shift(box.ne)), edgePadding: padding)
    case .centered(let center, let zoom, let pitch, _, let direction):
      camera = .center(shift(center), zoom: zoom, pitch: pitch, direction: direction)
    default:
      camera = .center(
        target, zoom: proxy.zoomLevel, pitch: proxy.pitch, direction: proxy.direction)
    }
    camera.animated = animated
  }

  func endPreview() {
    previewTrips = []
    previewLabels = []
    previewInset = nil
    camera = Self.browsingCamera
  }
}

/// Hosts the car's map, telling it the safe area, which CarPlay updates as its trip card comes and
/// goes.
private final class CarPlayMapController: UIHostingController<CarPlayMapView> {
  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    rootView.map.safeArea = view.safeAreaInsets
  }
}

/// The map on the car's display, following the shared navigation session if there is one.
struct CarPlayMapView: View {
  @ObservedObject var navigator: Navigator
  @ObservedObject var map: CarPlayMap

  /// One map from browsing through preview into navigation, so starting a drive needn't load a
  /// new one.
  var body: some View {
    CarPlayNavigationView(
      styleURL: Env.current.preferences.tileserverStyleUrl, camera: $map.camera,
      navigationCamera: navigator.session?.travelMode.navigationCamera
        ?? CarPlayMap.browsingCamera,
      navigationState: map.navigationState, locationManagerConfiguration: map.locationManagers
    ) {
      RoutePreviewLayers(
        trips: map.previewTrips, selected: map.selectedRoute, labels: map.previewLabels)
    }
    .mapStart(at: map.startingCoordinate, zoom: CarPlayMap.startingZoom)
    .onMapViewProxyUpdate { [map] proxy in map.proxy = proxy }
    // Insets of the whole screen rather than ferrostar's of the safe area, so the map doesn't
    // recenter as CarPlay's bars come and go.
    .environment(\.mapContentInset, map.previewInset ?? .zero)
    .navigationMapViewContentInset(
      NavigationMapViewContentInsetBundle(
        landscape: { geometry in
          let screen = geometry.screenSize
          return .edgeInset(
            UIEdgeInsets(top: screen.height * 0.6, left: screen.width * 0.5, bottom: 0, right: 0))
        },
        portrait: { geometry in
          .edgeInset(
            UIEdgeInsets(
              top: max(0, geometry.screenSize.height - 270), left: 0, bottom: 0, right: 0))
        }))
  }
}

extension GeometryProxy {
  /// Including the safe area, so it holds still as CarPlay's bars come and go.
  fileprivate var screenSize: CGSize {
    CGSize(
      width: size.width + safeAreaInsets.leading + safeAreaInsets.trailing,
      height: size.height + safeAreaInsets.top + safeAreaInsets.bottom)
  }
}

extension MapViewCamera {
  /// Following us, rather than where the map was moved to.
  fileprivate var isFollowing: Bool {
    switch state {
    case .trackingUserLocation, .trackingUserLocationWithHeading, .trackingUserLocationWithCourse:
      true
    case .centered, .rect, .showcase:
      false
    }
  }
}

extension NavigationSession {
  var cpTrip: CPTrip {
    let origin = route.geometry.first!.clLocationCoordinate2D
    let destinationItem = MKMapItem(placemark: MKPlacemark(coordinate: destination.coordinate))
    destinationItem.name = destination.name
    return CPTrip(
      origin: MKMapItem(placemark: MKPlacemark(coordinate: origin)),
      destination: destinationItem, routeChoices: [])
  }
}

extension UIImage {
  /// Flattened in one color, since CarPlay draws a tinted image untinted.
  fileprivate func filled(with color: UIColor) -> UIImage {
    UIGraphicsImageRenderer(size: size, format: imageRendererFormat).image { _ in
      color.setFill()
      withRenderingMode(.alwaysTemplate).withTintColor(color).draw(at: .zero)
    }
  }
}

extension Place {
  var cpListItem: CPListItem {
    let item = CPListItem(text: label, detailText: properties.address)
    item.userInfo = self
    return item
  }

  var mkMapItem: MKMapItem {
    // The car shows the address beneath the name, or else the name again.
    let item: MKMapItem
    if #available(iOS 26, *) {
      item = MKMapItem(
        location: location.asCLLocation,
        address: properties.address.flatMap { MKAddress(fullAddress: $0, shortAddress: nil) })
    } else {
      item = MKMapItem(placemark: MKPlacemark(coordinate: location.asCLLocation.coordinate))
    }
    item.name = name
    return item
  }
}

extension Trip {
  /// e.g. "23 min · 12 km"
  func summary(units: MKDistanceFormatter.Units) -> String {
    let distanceFormatter = MKDistanceFormatter()
    distanceFormatter.units = units
    return [
      DateComponentsFormatter.hoursMinutes.string(from: duration),
      distanceFormatter.string(fromDistance: distanceMeters),
    ].compactMap { $0 }.joined(separator: " · ")
  }
}

/// The trip preview's routes, the selected one on top, each labeled with how long it takes.
struct RoutePreviewLayers: StyleLayerCollection {
  /// Like the phone's, its tail on the route.
  struct Label {
    let point: CLLocationCoordinate2D
    let tail: CalloutTail
    let image: UIImage
  }

  let trips: [Trip]
  let selected: Int
  /// By route.
  let labels: [Label?]

  var layers: [StyleLayerDefinition] {
    // Drawn in order, so the selected route goes last to sit on top.
    let order = trips.indices.filter { $0 != selected } + (trips.isEmpty ? [] : [selected])
    let routeLayers = order.flatMap { idx in
      NavigationRouteLayer(
        polyline: MLNPolylineFeature(coordinates: trips[idx].geometry.coordinates),
        identifier: "preview-route-\(idx)",
        color: idx == selected ? .hw_activeRoute : .hw_inactiveRoute
      ).layers
    }
    let labelLayers = order.compactMap { idx -> StyleLayerDefinition? in
      guard let label = labels[idx] else { return nil }
      let source = ShapeSource(identifier: "preview-route-\(idx)-label-source") {
        MLNPointFeature(coordinate: label.point)
      }
      // The preview's map faces north, so the tail's corner is the anchor.
      let anchor =
        "\(label.tail.isBottom ? "bottom" : "top")-\(label.tail.isLeading ? "left" : "right")"
      return SymbolStyleLayer(identifier: "preview-route-\(idx)-label", source: source)
        .iconImage(label.image)
        .iconAnchor(anchor)
        .iconAllowsOverlap(true)
    }
    return routeLayers + labelLayers
  }
}
