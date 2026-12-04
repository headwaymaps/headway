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
  static let controlHeight: CGFloat = 38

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
          .transition(.scale.combined(with: .opacity))
      }
    }
    .animation(.easeInOut(duration: 0.2), value: mapHeading.isRotated)
  }
}

/// The top of the sheets over the map, so the map controls can stay above them.
@MainActor
final class SheetTops: ObservableObject {
  static let shared = SheetTops()

  @Published private var tops: [UUID: CGFloat] = [:]

  /// The highest sheet's top, in screen points.
  var highest: CGFloat? {
    tops.values.min()
  }

  func set(_ top: CGFloat?, for sheet: UUID) {
    tops[sheet] = top
  }
}

private struct TracksSheetTop: ViewModifier {
  @State private var id = UUID()

  func body(content: Content) -> some View {
    content
      .onGeometryChange(for: CGFloat.self) {
        $0.frame(in: .global).minY
      } action: { top in
        SheetTops.shared.set(top, for: id)
      }
      .onDisappear { SheetTops.shared.set(nil, for: id) }
  }
}

extension View {
  /// Keeps the map controls above this sheet.
  func tracksSheetTop() -> some View {
    modifier(TracksSheetTop())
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
        Text("N").font(.system(size: 10, weight: .bold))
        Image(systemName: "arrowtriangle.up.fill")
          .font(.system(size: 9))
          .foregroundStyle(.red)
      }
      .rotationEffect(.degrees(-mapHeading.direction))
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
      .font(.system(size: 12, weight: .medium, design: .monospaced))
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
