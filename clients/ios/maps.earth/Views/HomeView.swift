//
//  HomeView.swift
//  maps.earth
//
//  Created by Michael Kirk on 1/29/24.
//

import MapLibre
import SwiftUI

private let logger = FileLogger()

func AssertMainThread() {
  assert(Thread.isMainThread)
}

let minDetentHeight = PresentationDetent.height(68)
let initialDetentHeight = PresentationDetent.medium
struct HomeView: View {
  @State var selectedPlace: Place?

  @ObservedObject @MainActor var tripPlan: TripPlan
  @EnvironmentObject var preferences: Preferences
  @Environment(\.isMapRevealed) var isMapRevealed

  @StateObject var searchQueue: SearchQueue = SearchQueue()
  @State var queryText: String = ""
  @State private var searchedKind: PlaceKind?

  @State var searchDetent: PresentationDetent = initialDetentHeight
  @State var placeDetailsDetent: PresentationDetent = .medium

  @StateObject var userLocationManager = UserLocationManager()
  // start by zooming to the user's current location if we have it
  @State var pendingMapFocus: MapFocus? = .userLocation {
    didSet {
      print(
        "pendingMapFocus: \(String(describing: oldValue)) -> \(String(describing: pendingMapFocus))"
      )
    }
  }

  @State var showOfflineDownloadPrompt = false
  @ObservedObject var navigator = Env.current.navigator
  @ObservedObject var carPlay = Env.current.carPlay
  @State var driveDetent: PresentationDetent = .medium

  var body: some View {
    MapView(
      searchResults: $searchQueue.mostRecentResults, searchedKind: searchedKind,
      selectedPlace: $selectedPlace,
      pendingMapFocus: $pendingMapFocus,
      tripPlan: tripPlan,
      showOfflineDownloadPrompt: $showOfflineDownloadPrompt
    )
    .environmentObject(userLocationManager)
    .edgesIgnoringSafeArea(.all)
    .sheet(isPresented: .constant(isMapRevealed)) {
      if let session = navigator.session, carPlay.isConnected {
        SheetContentsWithoutTitle(
          presentationDetents: [.large, .medium, CarPlayDriveSteps.progressDetent],
          currentDetent: $driveDetent
        ) {
          CarPlayDriveSteps(session: session, detent: $driveDetent) { navigator.stop() }
        }
        .interactiveDismissDisabled(true)
      } else if showOfflineDownloadPrompt {
        OfflineDownloadPrompt(isPresented: $showOfflineDownloadPrompt)
          .presentationDetents([minDetentHeight])
          .presentationBackgroundInteraction(
            .enabled(upThrough: minDetentHeight)
          )
          .interactiveDismissDisabled(true)
          .tracksSheetFrame()
      } else {
        FrontPageSearch(
          hasPendingQuery: searchQueue.hasPendingQuery,
          places: $searchQueue.mostRecentResults,
          queryText: $queryText,
          selectedPlace: $selectedPlace,
          tripPlan: tripPlan,
          didDismissSearch: {
            queryText = ""
            searchDetent = initialDetentHeight
            dismissKeyboard()
          },
          didSubmitSearch: {
            if let kind = PlaceKind.suggested(for: queryText), kind.isNamed(queryText) {
              show(kind)
              return
            }
            searchDetent = .medium
            guard let mostRecentlySubmittedQuery = searchQueue.mostRecentlySubmittedQuery else {
              // submitted "search" with empty query, so nothing to do
              return
            }

            guard let mostRecentlyCompletedQuery = searchQueue.mostRecentlyCompletedQuery,
              mostRecentlyCompletedQuery.queryId >= mostRecentlySubmittedQuery.queryId
            else {
              // Wait for query to complete
              self.pendingMapFocus = .pendingSearchResults(mostRecentlySubmittedQuery)
              return
            }

            // query is already ready - zoom to results
            guard let mostRecentResults = searchQueue.mostRecentResults else {
              assertionFailure("mostRecentlySubmittedQuery, but no mostRecentResults")
              return
            }
            self.pendingMapFocus = .searchResults(mostRecentResults)
          },
          didFocusSearch: {
            if searchDetent == minDetentHeight {
              searchDetent = .medium
            }
          },
          didSelectKind: show,
          placeDetailsDetent: $placeDetailsDetent
        )
        .presentationDetents([.large, .medium, minDetentHeight], selection: $searchDetent)
        .presentationBackgroundInteraction(
          .enabled(upThrough: .medium)
        )
        .tappableDragIndicator($searchDetent)
        .interactiveDismissDisabled(true)
        .tracksSheetFrame()
        .environmentObject(userLocationManager)
        .onChange(of: queryText) { newValue in
          if newValue == searchedKind?.pluralName { return }
          searchedKind = nil
          searchQueue.textDidChange(newValue: newValue)
        }
      }
    }.onAppear {
      switch CLLocationManager().authorizationStatus {
      case .notDetermined:
        break
      case .denied, .restricted:
        self.userLocationManager.state = .denied
      case .authorizedAlways, .authorizedWhenInUse:
        self.userLocationManager.state = .showing
        // TODO: on change? Consolidate location managers?
        Env.current.coreLocationProvider.startUpdating()
      @unknown default:
        break
      }
    }.onChange(of: selectedPlace) { newValue in
      logger.debug(
        "selectedPlace did change -> \(String(describing: newValue))"
      )
      if let newValue = newValue {
        self.pendingMapFocus = .place(newValue)
        self.searchDetent = minDetentHeight
        self.placeDetailsDetent = .medium
      } else if searchedKind == nil,
        searchQueue.mostRecentResults != nil || !preferences.favoritePlaces.isEmpty
      {
        // return to previous search results
        self.searchDetent = .medium
      }
    }.onChange(of: navigator.session == nil) { hasEnded in
      // The car clears the drive's plan; its destination goes with it.
      if hasEnded, carPlay.isConnected {
        selectedPlace = nil
      }
    }.onChange(of: tripPlan.navigateTo) { newValue in
      // A trip planned in the car, shown on the phone from its destination as one planned here.
      if let newValue, selectedPlace == nil {
        selectedPlace = newValue
      }
    }.onChange(of: tripPlan.selectedTrip) { newValue in
      logger.debug(
        "selectedTrip did change -> \(String(describing: newValue))"
      )
      let keepsMapView = newValue != nil && newValue == tripPlan.tripKeepingMapView
      tripPlan.tripKeepingMapView = nil
      if let newValue = newValue {
        if !keepsMapView {
          self.pendingMapFocus = .trip(newValue)
        }
        self.placeDetailsDetent = minTitledDetentHeight
      } else {
        self.placeDetailsDetent = .medium
      }
    }.onChange(of: searchQueue.mostRecentResults) { newValue in
      if case .pendingSearchResults(let pendingQuery) = self.pendingMapFocus {
        guard let mostRecentlyCompletedQuery = searchQueue.mostRecentlyCompletedQuery else {
          // no query completed yet
          return
        }
        if mostRecentlyCompletedQuery.queryId >= pendingQuery.queryId {
          guard let mostRecentResults = searchQueue.mostRecentResults else {
            assertionFailure("mostRecentlySubmittedQuery, but no mostRecentResults")
            return
          }
          self.pendingMapFocus = .searchResults(mostRecentResults)
        }
      }
    }.onOpenURL { url in
      self.handleUniversalLink(url: url)
    }
    // For testing universal links you can feed a URL directly.
    // You can also run: `$ xcrun simctl openurl booted "https://dev.maps.earth/directions/foo"`
    // But then you are subject to any caching of the www hosted `.well-known/apple-app-site-association` that Apple's CDN might do (allegedly up to 24 hours of caching)
    //
    //    .onAppear {
    //      let placeUrl = URL(string:"https://maps.earth/place/openstreetmap%3Avenue%3Anode%2F2485251324")!
    //      let directionsUrl = URL(string:"https://maps.earth/directions/bicycle/openstreetmap%3Avenue%3Anode%2F2485251324/openstreetmap%3Avenue%3Away%2F12903132")!
    //      let url = directionsUrl
    //      self.handleUniversalLink(url: url)
    //    }
  }

  /// Draws every place of `kind`, clear of the search sheet.
  private func show(_ kind: PlaceKind) {
    searchedKind = kind
    queryText = kind.pluralName
    searchQueue.cancelInFlightQueries()
    searchDetent = minDetentHeight
    dismissKeyboard()
  }

  func handleUniversalLink(url: URL) {
    logger.debug("opened URL: \(url)")
    guard let universalLink = UniversalLink(url: url) else {
      assertionFailure("failed to build universalLink for \(url)")
      return
    }

    logger.debug("received universalLink: \(String(describing: universalLink))")
    switch universalLink {
    case .home(let viewport):
      // Otherwise do nothing, probably best not to destroy any current state.
      if let viewport {
        self.pendingMapFocus = .viewport(viewport)
      }
    case .place(.lngLat(let location)):
      self.tripPlan.clear()
      self.selectedPlace = Place(previewOfPinAt: location)
    case .place(.kind(let kind, at: let location)):
      self.tripPlan.clear()
      self.selectedPlace = Place(previewOf: kind, at: location)
    case .place(let placeID):
      Task {
        do {
          guard let place = try await GeocodeClient().details(placeID: placeID) else {
            assertionFailure("unable to find place from url: \(url), placeID: \(placeID)")
            return
          }
          self.tripPlan.clear()
          self.selectedPlace = place
        } catch {
          logger.error("error while fetching place from url: \(url), error: \(error)")
        }
      }
    case .directions(let travelMode, let from, let vias, let to):
      Task {
        self.tripPlan.clear()
        self.tripPlan.mode = travelMode
        do {
          Task {
            // Will the user be surprised that the preferred travel mode is set here?
            await preferences.setPreferredTravelMode(travelMode)
          }
          let geocoder = GeocodeClient()
          var places: [Place?] = []
          for placeID in [from] + vias.map(Optional.some) + [to] {
            guard let placeID else {
              places.append(nil)
              continue
            }
            places.append(try await geocoder.details(placeID: placeID))
          }
          // This is a bit problematic, and I will probably regret it.
          // selectedPlace must be non-nil to present the route sheet.
          // *but* it might be disorienting to clobber an existing selected place.
          if selectedPlace == nil, let toPlace = places.last! {
            selectedPlace = toPlace
          }
          self.tripPlan.setStops(places.map { TripStop(place: $0) })
        } catch {
          logger.error("error while fetching places from url: \(url), error: \(error)")
        }
      }
    }
  }
}

#Preview("Search") {
  let searchQueue = SearchQueue(mostRecentResults: FixtureData.places.all)
  return HomeView(
    tripPlan: TripPlan(), searchQueue: searchQueue, queryText: "coffee", searchDetent: .large
  )
  .environmentObject(Preferences.forTesting())
}

#Preview("Place") {
  let searchQueue = SearchQueue(mostRecentResults: FixtureData.places.all)
  return HomeView(
    selectedPlace: FixtureData.places[.santaLucia], tripPlan: TripPlan(), searchQueue: searchQueue,
    queryText: "coffee"
  )
  .environmentObject(Preferences.forTesting())
}

#Preview("Trip") {
  let tripPlan = FixtureData.transitTripPlan
  let searchQueue = SearchQueue(mostRecentResults: FixtureData.places.all)
  return HomeView(
    selectedPlace: tripPlan.navigateTo, tripPlan: tripPlan, searchQueue: searchQueue,
    queryText: "coffee"
  )
  .environmentObject(Preferences.forTesting())
}

#Preview("Init") {
  HomeView(tripPlan: TripPlan())
    .environmentObject(Preferences.forTesting())
}
