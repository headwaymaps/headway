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
        LoadingView(error: error)
          .transition(.opacity)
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
    guard !isMapRevealed else { return }
    withAnimation(.easeOut(duration: 0.3)) {
      isMapRevealed = true
    }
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

  @State
  var showsProgress = false

  var body: some View {
    ZStack {
      Color("LaunchScreenBackgroundColor")
      // Centered on the full screen, as the launch screen centers it.
      Image("LaunchGlyph")
        .overlay(alignment: .bottom) {
          status
            .frame(width: 300)
            .fixedSize(horizontal: false, vertical: true)
            .alignmentGuide(.bottom) { _ in -24 }
        }
    }
    .ignoresSafeArea()
    .task {
      try? await Task.sleep(for: .seconds(1.5))
      withAnimation { showsProgress = true }
    }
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
