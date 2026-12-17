//
//  MapControls.swift
//  maps.earth
//
//  Created by Michael Kirk on 3/20/24.
//

import Combine
import MapLibre
import SwiftUI

private let logger = FileLogger()

/// The buttons floating over the map, just above the sheet.
struct MapControls: View {
  @Binding var pendingMapFocus: MapFocus?
  static let controlHeight: CGFloat = 46

  @EnvironmentObject var preferences: Preferences

  var body: some View {
    VStack(spacing: 0) {
      SettingsButton()
        .frame(width: Self.controlHeight, height: Self.controlHeight)
      if preferences.offlineMapFeatureEnabled {
        Divider()
        OfflineModeToggleButton()
          .frame(width: Self.controlHeight, height: Self.controlHeight)
      }
      if preferences.devMode {
        Divider()
        ClearCacheButton()
          .frame(width: Self.controlHeight, height: Self.controlHeight)
        Divider()
        ZoomInButton()
          .frame(width: Self.controlHeight, height: Self.controlHeight)
        Divider()
        ZoomLevelDisplay()
        Divider()
        ZoomOutButton()
          .frame(width: Self.controlHeight, height: Self.controlHeight)
      }
      Divider()
      LocateMeButton(pendingMapFocus: $pendingMapFocus)
        .frame(width: Self.controlHeight, height: Self.controlHeight)
    }
    .frame(width: Self.controlHeight)
    .mapControlBackground(cornerRadius: Self.groupCornerRadius)
    .font(.system(size: 20))
    .imageScale(.medium)
    .tint(Self.tint)
  }

  static var groupCornerRadius: CGFloat {
    if #available(iOS 26.0, *) { controlHeight / 2 } else { 8 }
  }

  static var tint: Color {
    if #available(iOS 26.0, *) { .primary } else { .hw_sheetCloseForeground }
  }
}

extension View {
  /// The material a floating map control sits on.
  @ViewBuilder
  func mapControlBackground(cornerRadius: CGFloat) -> some View {
    if #available(iOS 26.0, *) {
      self.glassEffect(.regular.interactive(), in: .rect(cornerRadius: cornerRadius))
    } else {
      self
        .background(Color.hw_sheetBackground)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .shadow(radius: 3)
    }
  }
}

/// Shown only while the map is turned from north.
struct MapCompass: View {
  @EnvironmentObject var mapHeading: MapHeading

  var body: some View {
    ZStack {
      if mapHeading.isRotated {
        CompassButton()
          .frame(width: MapControls.controlHeight, height: MapControls.controlHeight)
          .mapControlBackground(cornerRadius: MapControls.controlHeight / 2)
          .transition(.scale)
      }
    }
    .animation(.easeInOut(duration: 0.2), value: mapHeading.isRotated)
  }
}

/// Where the topmost sheet over the map is, as it's shown, so the map controls can ride above it.
@MainActor
final class SheetFrames: NSObject, ObservableObject {
  static let shared = SheetFrames()

  /// The top of the sheet the controls stand on, in screen points.
  @Published private(set) var top: CGFloat?
  /// The sides of that sheet once it settles, in screen points.
  @Published private(set) var sides: ClosedRange<CGFloat>?
  /// Whether the controls are hidden, as under a sheet so tall it leaves no map to control.
  @Published private(set) var isHidden = false

  /// The controls, drawn on the top sheet itself so they move with it.
  var overlay: AnyView? {
    didSet { overlayHost?.rootView = overlay ?? AnyView(EmptyView()) }
  }
  private var overlayHost: UIHostingController<AnyView>?

  private weak var window: UIWindow?
  private var displayLink: CADisplayLink?
  /// Frames in a row nothing has moved.
  private var framesAtRest = 0
  private var transition: Transition?
  /// Shown controls waiting where the sheet will settle, rather than following it down from the top.
  private var isLanding = false
  private var lastGoal: CGFloat?
  /// Frames in a row the sheet has been headed to the same place, so it's not under a finger.
  private var framesGoalStill = 0

  /// A sheet sliding on or off, over which the controls glide from where they stood to where the
  /// top sheet will settle, in step with it, rather than dipping with any sheet underneath.
  private struct Transition {
    let sheet: UIViewController
    let fromTop: CGFloat
    /// Where the controls were drawn as it began, swollen under a finger or not.
    let overlayStart: OverlayPlacement?
    /// Where the sheet was once its animation began.
    var sheetStart: CGFloat?
  }

  private struct OverlayPlacement {
    let center: CGPoint
    let scale: CGFloat
  }

  /// Follows the sheets until they come to rest.
  func wake(in window: UIWindow?) {
    if let window {
      self.window = window
    }
    framesAtRest = 0
    guard displayLink == nil else {
      return
    }
    let displayLink = CADisplayLink(target: self, selector: #selector(step))
    displayLink.add(to: .main, forMode: .common)
    self.displayLink = displayLink
    step()
  }

  @objc private func step() {
    guard let window, let root = window.rootViewController else {
      return stop()
    }
    var sheets: [UIViewController] = []
    var presenter = root
    while let sheet = presenter.presentedViewController {
      sheets.append(sheet)
      presenter = sheet
    }
    let destination = sheets.last { !$0.isBeingDismissed }
    // Between one sheet leaving and the next arriving, the controls hold their place.
    let goal =
      destination.map { Self.settledFrame(of: $0, in: window).minY } ?? top ?? window.bounds.maxY
    let moving = sheets.last { $0.isBeingPresented || $0.isBeingDismissed }

    framesGoalStill = lastGoal.map { abs($0 - goal) < 0.5 } == true ? framesGoalStill + 1 : 0
    lastGoal = goal

    let followed: CGFloat
    var progress: CGFloat = 1
    if let moving {
      if transition?.sheet !== moving {
        transition = Transition(
          sheet: moving, fromTop: isHidden ? goal : top ?? goal,
          overlayStart: isHidden ? nil : overlayShown(in: window))
      }
      let now = Self.shownFrame(of: moving, in: window).minY
      let end = Self.settledFrame(of: moving, in: window).minY
      if transition?.sheetStart == nil, abs(now - end) > 0.5 {
        transition?.sheetStart = now
      }
      let fromTop = transition?.fromTop ?? goal
      if let start = transition?.sheetStart, abs(end - start) > 0.5 {
        progress = min(max((now - start) / (end - start), 0), 1)
        followed = fromTop + (goal - fromTop) * progress
      } else {
        progress = 0
        followed = fromTop
      }
    } else {
      transition = nil
      followed = destination.map { Self.shownFrame(of: $0, in: window).minY } ?? goal
    }

    // While sheets come and go, the controls are drawn over every sheet, so they hide wherever
    // the moving one covers them.
    let isCovered =
      moving.map {
        Self.shownFrame(of: $0, in: window).minY < (isHidden ? goal : followed) - 1
      } ?? false
    // Hidden controls stay hidden until the sheet is let go, then appear where it will settle.
    if isHidden {
      if !isCovered && !isFull(goal, in: window) && framesGoalStill >= 4 {
        isHidden = false
        isLanding = true
      }
    } else if isCovered || isFull(followed, in: window) {
      isHidden = true
    }
    if isLanding && (abs(followed - goal) < 0.5 || framesGoalStill == 0) {
      isLanding = false
    }
    let newTop = isLanding ? goal : followed

    if top.map({ abs($0 - newTop) > 0.25 }) ?? true {
      top = newTop
    }
    // Sheets under one sliding on or off are drawn inset, which isn't where they'll settle.
    let newSides = destination.map { Self.settledFrame(of: $0, in: window) }.map {
      $0.minX...$0.maxX
    }
    if moving == nil && !isFull(goal, in: window) && newSides != sides {
      sides = newSides
    }

    if moving == nil {
      carryOverlay(on: destination, top: newTop, sides: sides, in: window)
    } else {
      carryOverlay(
        top: goal, sides: newSides ?? sides, from: transition?.overlayStart, progress: progress,
        in: window)
    }

    let isAtRest = moving == nil && abs(newTop - goal) < 0.5 && isHidden == isFull(goal, in: window)
    framesAtRest = isAtRest ? framesAtRest + 1 : 0
    if framesAtRest > 2 {
      stop()
    }
  }

  /// Rides the controls on a resting or dragged sheet, and over the map while sheets come and go.
  private func carryOverlay(
    on sheet: UIViewController? = nil, top: CGFloat, sides: ClosedRange<CGFloat>?,
    from start: OverlayPlacement? = nil, progress: CGFloat = 1, in window: UIWindow
  ) {
    guard let overlay, let mapView = window.rootViewController?.view else {
      return
    }
    let host =
      overlayHost
      ?? {
        let host = UIHostingController(rootView: overlay)
        host.view.backgroundColor = .clear
        host.safeAreaRegions = []
        // Taps go to the controls' twin over the map; the sheet's own gestures swallow them here.
        host.view.isUserInteractionEnabled = false
        overlayHost = host
        return host
      }()
    // Steps can run inside a sheet's transition, whose animation would otherwise sweep the controls in.
    UIView.performWithoutAnimation {
      place(
        host, on: sheet, top: top, sides: sides, from: start, progress: progress, in: window,
        above: mapView)
    }
    let alpha: CGFloat = isHidden ? 0 : 1
    if host.view.alpha != alpha {
      UIView.animate(withDuration: 0.2) { host.view.alpha = alpha }
    }
  }

  private func place(
    _ host: UIHostingController<AnyView>, on sheet: UIViewController?, top: CGFloat,
    sides: ClosedRange<CGFloat>?, from start: OverlayPlacement?, progress: CGFloat,
    in window: UIWindow, above mapView: UIView
  ) {
    let width = window.bounds.width
    let height = host.sizeThatFits(in: CGSize(width: width, height: 1000)).height
    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
    if let sheet {
      let sheetView = Self.sheetView(sheet)
      if host.view.superview !== sheetView {
        host.view.removeFromSuperview()
        host.view.transform = .identity
        sheetView.addSubview(host.view)
      }
      let frame = bounds.offsetBy(dx: 0, dy: -height - 12)
      if host.view.frame != frame {
        host.view.frame = frame
      }
    } else {
      if host.view.superview !== window {
        host.view.removeFromSuperview()
        window.insertSubview(host.view, aboveSubview: mapView)
      }
      // Scaled like the sheet it's headed for, so the handoff to it doesn't budge it.
      let sides = sides ?? 0...width
      let scale = (sides.upperBound - sides.lowerBound) / width
      let center = CGPoint(
        x: (sides.lowerBound + sides.upperBound) / 2, y: top - (12 + height / 2) * scale)
      let start = start ?? OverlayPlacement(center: center, scale: scale)
      let shownScale = start.scale + (scale - start.scale) * progress
      host.view.bounds = bounds
      host.view.transform = CGAffineTransform(scaleX: shownScale, y: shownScale)
      host.view.center = CGPoint(
        x: start.center.x + (center.x - start.center.x) * progress,
        y: start.center.y + (center.y - start.center.y) * progress)
    }
  }

  /// Where the controls are drawn this frame, mid-animation included.
  private func overlayShown(in window: UIWindow) -> OverlayPlacement? {
    guard let view = overlayHost?.view, view.superview != nil else {
      return nil
    }
    let layer = view.layer.presentation() ?? view.layer
    let frame = layer.convert(layer.bounds, to: window.layer.presentation() ?? window.layer)
    return OverlayPlacement(
      center: CGPoint(x: frame.midX, y: frame.midY), scale: frame.width / layer.bounds.width)
  }

  private func isFull(_ top: CGFloat, in window: UIWindow) -> Bool {
    top < window.bounds.height * 0.3
  }

  private func stop() {
    displayLink?.invalidate()
    displayLink = nil
  }

  private static func sheetView(_ sheet: UIViewController) -> UIView {
    sheet.presentationController?.presentedView ?? sheet.view
  }

  /// Where the sheet is on screen this frame, mid-animation included.
  private static func shownFrame(of sheet: UIViewController, in window: UIWindow) -> CGRect {
    let layer = sheetView(sheet).layer
    let shown = layer.presentation() ?? layer
    return shown.convert(shown.bounds, to: window.layer.presentation() ?? window.layer)
  }

  /// Where the sheet is headed.
  private static func settledFrame(of sheet: UIViewController, in window: UIWindow) -> CGRect {
    let view = sheetView(sheet)
    return view.convert(view.bounds, to: window)
  }
}

/// Wakes the sheet follower whenever this sheet starts to appear, disappear, or change size.
private struct SheetWaker: UIViewControllerRepresentable {
  final class Controller: UIViewController {
    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      wake()
    }

    override func viewWillDisappear(_ animated: Bool) {
      super.viewWillDisappear(animated)
      wake()
    }

    override func viewDidLayoutSubviews() {
      super.viewDidLayoutSubviews()
      wake()
    }

    func wake() {
      SheetFrames.shared.wake(in: view.window)
    }
  }

  func makeUIViewController(context: Context) -> Controller {
    let controller = Controller()
    controller.view.isUserInteractionEnabled = false
    return controller
  }

  func updateUIViewController(_ controller: Controller, context: Context) {}
}

private struct TracksSheetFrame: ViewModifier {
  @State private var waker = SheetWaker()

  func body(content: Content) -> some View {
    content
      .background(waker)
      .onGeometryChange(for: CGRect.self) {
        $0.frame(in: .global)
      } action: { _ in
        SheetFrames.shared.wake(in: nil)
      }
      .onDisappear { SheetFrames.shared.wake(in: nil) }
  }
}

extension View {
  /// Keeps the map controls above this sheet, and in line with its sides.
  func tracksSheetFrame() -> some View {
    modifier(TracksSheetFrame())
  }
}

/// Which way the map faces, for the compass.
@MainActor
class MapHeading: ObservableObject {
  /// Degrees clockwise from north, rounded to keep the compass from redrawing on every frame.
  @Published private(set) var direction: CLLocationDirection = 0

  var isRotated: Bool {
    direction != 0
  }

  func update(direction: CLLocationDirection) {
    var rounded = direction.rounded()
    if rounded == 360 { rounded = 0 }
    if rounded != self.direction {
      self.direction = rounded
    }
  }
}

/// Shows which way is north while the map is rotated, and turns it back north when tapped.
struct CompassButton: View {
  @EnvironmentObject var mapHeading: MapHeading

  var body: some View {
    Button(action: {
      Env.current.getMapView()?.resetNorth()
    }) {
      VStack(spacing: -1) {
        Text("N").font(.system(size: 12, weight: .bold))
        Image(systemName: "arrowtriangle.up.fill")
          .font(.system(size: 11))
          .foregroundStyle(.red)
      }
      .rotationEffect(.degrees(-mapHeading.direction))
      // Animating the last step, from 359° to 0°, would spin it all the way around.
      .animation(nil, value: mapHeading.direction)
    }
    .accessibilityLabel("Compass, tap to face north")
  }
}

struct SettingsButton: View {
  @State var showingSettings: Bool = false

  var body: some View {
    Button(action: {
      showingSettings = true
    }) {
      Image(systemName: "gearshape")
    }.sheet(isPresented: $showingSettings) {
      SettingsView()
    }
  }
}

struct OfflineModeToggleButton: View {
  @EnvironmentObject var preferences: Preferences

  var body: some View {
    Button(action: {
      Task {
        await preferences.setOfflineMode(!preferences.offlineMode)
      }
    }) {
      Image(systemName: preferences.offlineMode ? "icloud.slash" : "icloud")
    }
  }
}

struct ZoomInButton: View {
  var body: some View {
    Button(action: {
      guard let mapView = Env.current.getMapView() else { return }
      mapView.setZoomLevel(mapView.zoomLevel + 1, animated: true)
    }) {
      Image(systemName: "plus")
    }
  }
}

struct ZoomLevelDisplay: View {
  @State private var zoomLevel: Double = 0
  let timer = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()

  var body: some View {
    Text(zoomLevel > 0 ? String(format: "%.1f", zoomLevel) : "?")
      .font(.system(size: 14, weight: .medium, design: .monospaced))
      .frame(width: MapControls.controlHeight, height: MapControls.controlHeight)
      .onReceive(timer) { _ in
        guard let mapView = Env.current.getMapView() else { return }
        zoomLevel = mapView.zoomLevel
      }
  }
}

struct ZoomOutButton: View {
  var body: some View {
    Button(action: {
      guard let mapView = Env.current.getMapView() else { return }
      mapView.setZoomLevel(mapView.zoomLevel - 1, animated: true)
    }) {
      Image(systemName: "minus")
        .frame(width: MapControls.controlHeight, height: MapControls.controlHeight)
    }
  }
}

struct ClearCacheButton: View {
  var body: some View {
    Button(action: {
      Task {
        Env.current.getMapView()!.reloadStyle(nil)
        do {
          try await MLNOfflineStorage.shared.resetDatabase()
          try await MLNOfflineStorage.shared.clearAmbientCacheWithLogging(
            context: "manual button press")
        } catch {
          logger.error("Error while clearing map cache: \(error)")
        }
      }
    }) {
      Image(systemName: "trash")
    }
  }
}

extension AttributedString {
  mutating func linkify(rangeOf match: String, url: URL) {
    if let range = self.range(of: match) {
      let linkAttribute = AttributeContainer.link(url)
      self[range].mergeAttributes(linkAttribute)
    } else {
      assertionFailure("missing link text")
    }
  }
}

struct AppInfoSheetContents: View {

  var p1: AttributedString {
    var string = AttributedString(
      "This app is built on open source. Learn more at about.maps.earth")
    string.linkify(rangeOf: "about.maps.earth", url: URL(string: "https://about.maps.earth")!)
    return string
  }

  var p2: AttributedString {
    var string = AttributedString(
      "The services this app needs to function, such as routing, geo search, and the \"tiles\" used to render the map itself, are all built and provided by Headway — an open source self-hostable map stack."
    )
    string.linkify(rangeOf: "Headway", url: URL(string: "https://github.com/headwaymaps/headway")!)
    return string
  }

  var p3: AttributedString {
    var string = AttributedString(
      "Map data is sourced from OpenStreetMap, Daylight, OpenAddresses, OpenMapTiles, \"Who's On First\", and Natural Earth."
    )

    string.linkify(rangeOf: "OpenStreetMap", url: URL(string: "https://www.openstreetmap.org")!)
    string.linkify(rangeOf: "Daylight", url: URL(string: "https://daylightmap.org")!)
    string.linkify(rangeOf: "OpenMapTiles", url: URL(string: "https://www.openmaptiles.org")!)
    string.linkify(rangeOf: "OpenAddresses", url: URL(string: "https://www.openaddresses.io")!)
    string.linkify(rangeOf: "\"Who's On First\"", url: URL(string: "https://whosonfirst.org")!)
    string.linkify(rangeOf: "Natural Earth", url: URL(string: "https://www.naturalearthdata.com")!)

    return string
  }

  var p4: AttributedString {
    var string = AttributedString("😍Happy? 🤬Angry? 🤔Curious?\n\n✉️ info@maps.earth")
    string.linkify(rangeOf: "info@maps.earth", url: URL(string: "mailto:info@maps.earth")!)
    return string
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(p1)
      Text(p2)
      Text(p3)
    }
    .padding()
    Text(p4).multilineTextAlignment(.center).bold().padding(.top)
  }
}

#Preview("Controls") {
  MapControls(pendingMapFocus: .constant(nil))
    .environmentObject(Preferences.forTesting())
    .environmentObject(MapHeading())
}
#Preview("App Info") {
  AppInfoSheetContents()
}
