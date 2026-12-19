//
//  CarPlaySceneDelegate.swift
//  maps.earth
//

import CarPlay
import SwiftUI

private let logger = FileLogger()

/// Connects the app to a car's display.
class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
  private var connecting: Task<Void, Never>?
  private var controller: CarPlayController?

  func templateApplicationScene(
    _ templateApplicationScene: CPTemplateApplicationScene,
    didConnect interfaceController: CPInterfaceController,
    to window: CPWindow
  ) {
    let mapTemplate = CPMapTemplate()
    interfaceController.setRootTemplate(mapTemplate, animated: false) { _, error in
      if let error {
        logger.error("CarPlay failed to show its map: \(error)")
      }
    }
    window.rootViewController = UIHostingController(rootView: Text("Loading..."))

    // CarPlay can launch the app without the phone ever showing it.
    connecting = Task { @MainActor in
      do {
        try await AppStartup.loaded.value
      } catch {
        logger.error("CarPlay failed to load: \(error)")
        window.rootViewController = UIHostingController(
          rootView: Text("Error: \(error.localizedDescription)"))
        return
      }
      guard !Task.isCancelled else { return }
      controller = CarPlayController(
        interfaceController: interfaceController, mapTemplate: mapTemplate, window: window)
      Env.current.carPlay.isConnected = true
      // In the car, we only drive.
      Env.current.tripPlan.switchMode(to: .car)
    }
  }

  func templateApplicationScene(
    _ templateApplicationScene: CPTemplateApplicationScene,
    didDisconnect interfaceController: CPInterfaceController,
    from window: CPWindow
  ) {
    logger.info("CarPlay disconnected")
    disconnect()
  }

  func sceneDidDisconnect(_ scene: UIScene) {
    logger.info("CarPlay scene discarded")
    disconnect()
  }

  private func disconnect() {
    connecting?.cancel()
    if controller != nil {
      Env.current.carPlay.isConnected = false
      Env.current.tripPlan.switchMode(to: Env.current.preferences.preferredTravelMode)
    }
    controller = nil
  }
}
