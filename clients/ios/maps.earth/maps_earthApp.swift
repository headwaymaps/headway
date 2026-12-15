//
//  maps_earthApp.swift
//  maps.earth
//
//  Created by Michael Kirk on 1/29/24.
//

import Headway
import MapLibre
import SwiftUI

private let logger = FileLogger()

@main
struct maps_earthApp: App {
  var body: some Scene {
    WindowGroup {
      AppWithEnv()
    }
  }
}

struct AppWithEnv: View {
  @State
  var error: Swift.Error? = nil

  @State
  var isLoaded = false

  /// Whether the loading screen has given way to the map.
  @State
  var isMapRevealed = false

  @State
  var isMapReady = false

  var body: some View {
    ZStack {
      if isLoaded {
        HomeView(tripPlan: Env.current.tripPlan)
          .environmentObject(Env.current.preferences)
          .environment(\.isMapRevealed, isMapRevealed)
          .environment(\.revealMap, revealMap)
          .task {
            try? await Task.sleep(for: .seconds(4))
            revealMap()
          }
      }
      if !isMapRevealed {
        LoadingView(error: error, isMapReady: isMapReady) {
          isMapRevealed = true
        }
      }
    }.task {
      do {
        try await AppStartup.loaded.value
        isLoaded = true
      } catch {
        self.error = error
      }
    }
  }

  func revealMap() {
    guard !isMapReady else { return }
    isMapReady = true
  }
}

/// Loads the environment once, for whichever scene (phone or CarPlay) needs it first.
@MainActor
enum AppStartup {
  static let loaded = Task { try await load() }

  private static func load() async throws {
    // Enable logging for the headway lib
    enableLogging(subsystem: "headway.earth.maps", logLevel: .info)

    Env.current = try await Task {
      let env = Env()
      try await env.load()
      return env
    }.value

    // Download overview map if offline maps feature is enabled
    if Env.current.preferences.offlineMapFeatureEnabled {
      _ = await OfflineRegionManager.downloadOverviewMap()
    }

    Thread.detachNewThread {
      Task {
        // Start the tileserver
        do {
          try await Env.current.headwayServer.start(bindAddr: AppConfig().offlineServerHost)
        } catch {
          logger.error("tileserver failed to start: \(error)")
        }
      }
    }

    guard let response = try await testLocalServer() else {
      throw AssertionError("Local server startup was missing status")
    }
    print("✅ local server started with status: \(response)")
  }
}

/// Continues the launch screen while the app and map load.
struct LoadingView: View {
  let error: Swift.Error?
  let isMapReady: Bool
  let didReveal: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var showsProgress = false
  @State private var scale: CGFloat = 0.03
  @State private var opening: CGFloat = 0
  @State private var isDeparting = false

  // The launch glyph is 88 × 104⅔ points; its transparent windshield is centered at y = 44.
  private let glyphSize = CGSize(width: 88, height: 314.0 / 3)
  private let windshield = CGRect(x: 26.0 / 3, y: 76.0 / 3, width: 213.0 / 3, height: 112.0 / 3)

  var body: some View {
    GeometryReader { geometry in
      let size = geometry.size
      let exitScale = max(size.width / windshield.width, size.height / windshield.height) * 1.1
      let offsetY = (glyphSize.height / 2 - windshield.midY) * scale
      ZStack {
        WindshieldBackdrop(scale: scale, opening: opening, windshield: windshield)
          .fill(Color("LaunchScreenBackgroundColor"), style: FillStyle(eoFill: true))
        Image("LaunchGlyph")
          .resizable()
          .frame(width: glyphSize.width, height: glyphSize.height)
          .scaleEffect(scale)
          .offset(y: offsetY)
        status
          .frame(width: 300)
          .offset(y: 100)
          .opacity(isDeparting ? 0 : 1)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .onChange(of: isMapReady) { ready in
        if ready { depart(exitScale: exitScale) }
      }
      .onAppear {
        if isMapReady {
          depart(exitScale: exitScale)
        } else if reduceMotion {
          scale = 1
        } else {
          withAnimation(.easeOut(duration: 8)) { scale = 1.5 }
        }
      }
    }
    .ignoresSafeArea()
    .task {
      try? await Task.sleep(for: .seconds(1.5))
      withAnimation { showsProgress = true }
    }
  }

  private func depart(exitScale: CGFloat) {
    guard !isDeparting else { return }
    isDeparting = true
    if reduceMotion {
      didReveal()
      return
    }
    withAnimation(.easeIn(duration: 0.3)) {
      scale = exitScale
      opening = 1
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { didReveal() }
  }

  @ViewBuilder
  var status: some View {
    if let error {
      VStack(spacing: 8) {
        Text("Unable to start Maps.Earth")
          .font(.headline)
        Text(error.localizedDescription)
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
      .multilineTextAlignment(.center)
    } else if showsProgress {
      ProgressView()
        .transition(.opacity)
    }
  }
}

/// Covers the map except for the expanding windshield while the bus drives toward us.
private struct WindshieldBackdrop: Shape {
  var scale: CGFloat
  var opening: CGFloat
  let windshield: CGRect

  var animatableData: AnimatablePair<CGFloat, CGFloat> {
    get { AnimatablePair(scale, opening) }
    set { scale = newValue.first; opening = newValue.second }
  }

  func path(in rect: CGRect) -> Path {
    var path = Path()
    path.addRect(rect)
    let windowSize = CGSize(
      width: windshield.width * scale * opening,
      height: windshield.height * scale * opening)
    let window = CGRect(
      x: rect.midX - windowSize.width / 2, y: rect.midY - windowSize.height / 2,
      width: windowSize.width, height: windowSize.height)
    path.addRoundedRect(in: window, cornerSize: CGSize(width: 2 * scale, height: 2 * scale))
    return path
  }
}

extension EnvironmentValues {
  @Entry var isMapRevealed = true
  @Entry var revealMap: @MainActor () -> Void = {}
}

// Test the server
func testLocalServer() async throws -> String? {
  let url = AppConfig().offlineServerBase.appendingPathComponent("status")
  let (data, _) = try await URLSession.shared.data(from: url)
  return String(data: data, encoding: .utf8)
}

struct AssertionError: Swift.Error, CustomStringConvertible {
  let description: String
  init(_ message: String) {
    assertionFailure(message)
    self.description = message
  }
}
