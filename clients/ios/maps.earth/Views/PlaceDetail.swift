//
//  PlaceDetail.swift
//  maps.earth
//
//  Created by Michael Kirk on 2/5/24.
//

import CoreLocation
import Foundation
import SwiftUI

let addressFormatter = AddressFormatter()

struct PlaceDetailSheet: View {
  var place: Place
  @ObservedObject var tripPlan: TripPlan
  @Binding var presentationDetent: PresentationDetent
  var onClose: () -> Void
  var didCompleteTrip: () -> Void

  @EnvironmentObject var userLocationManager: UserLocationManager
  @State private var details: Place?

  var body: some View {
    let place = details ?? place
    // Only a pin is named by its details: a favorite keeps the name it was given.
    let title = self.place.isPin ? place.name : self.place.name
    let shareButton = ShareLink(item: UniversalLink.place(placeID: place.id).url) {
      SheetButtonLabel(systemName: "square.and.arrow.up").frame(width: 31, height: 31)
    }
    return SheetContents(
      title: title,
      onClose: onClose,
      headerStyle: .growing,
      currentDetent: $presentationDetent,
      navigationAccessoryContent: { shareButton }
    ) {
      ScrollView {
        PlaceDetail(
          place: place,
          tripPlan: tripPlan,
          didSelectNavigateTo: { place in
            tripPlan.navigateTo = place

            if let loc = userLocationManager.mostRecentUserLocation {
              tripPlan.navigateFrom = Place(currentLocation: loc)
            } else if userLocationManager.state == .initial {
              // start capturing location if we weren't already.
              // This is kind of a long chain of events that ultimately
              // sets mapView.showUserLocation = true, which induces maplibre to request location authorization
              userLocationManager.state = .showing
            }
          },
          didCompleteTrip: didCompleteTrip
        )
        .onChange(of: userLocationManager.mostRecentUserLocation) { loc in
          guard let loc, tripPlan.navigateTo != nil, tripPlan.navigateFrom == nil else { return }
          tripPlan.navigateFrom = Place(currentLocation: loc)
        }
      }
      // This is arguably useful.
      // Usually I just want to swipe down to get a better look at the map without closing out
      // of the place. If I actually want to dismiss, it's easy enough to hit the X
      .interactiveDismissDisabled(true)
    }
    .loadsDetails(of: self.place, into: $details)
  }
}

extension View {
  /// Looks up what a preview is missing while it's shown.
  fileprivate func loadsDetails(of place: Place, into details: Binding<Place?>) -> some View {
    task {
      guard place.isPreview else { return }
      let found = await GeocodeClient().details(of: place)
      guard !Task.isCancelled else { return }
      details.wrappedValue = found
    }
  }
}

struct PlaceDetail: View {
  var place: Place
  @ObservedObject var tripPlan: TripPlan
  var didSelectNavigateTo: (Place) -> Void
  var didCompleteTrip: () -> Void
  @EnvironmentObject var preferences: Preferences
  @ObservedObject private var carPlay = Env.current.carPlay

  /// Short enough for a tile sharing the row, where there is one.
  private var directionsTitle: String {
    if #available(iOS 26.0, *) { "Route" } else { "Directions" }
  }

  @State private var showingCustomNameAlert = false
  @State private var customName = ""

  var body: some View {
    let isShowingDirections = Binding(
      get: { () -> Bool in
        let value = tripPlan.navigateTo != nil || tripPlan.navigateFrom != nil
        return value
      },
      set: { newValue in
      }
    )
    VStack(alignment: .leading) {
      HStack {
        Button(action: { didSelectNavigateTo(place) }) {
          PlaceActionLabel(title: directionsTitle) {
            if #available(iOS 26.0, *) {
              // How directions will be given: in the car, or else the way last chosen.
              Image(
                systemName: carPlay.isConnected
                  ? TravelMode.car.systemImage : preferences.preferredTravelMode.systemImage)
            }
          }
        }
        .placeActionStyle(prominent: true)
        .accessibilityLabel("Directions")
        .sheet(isPresented: isShowingDirections) {
          TripPlanSheetContents(tripPlan: tripPlan, didCompleteTrip: didCompleteTrip)
            .interactiveDismissDisabled()
        }
        if #unavailable(iOS 26.0) {
          Spacer()
        }
        if let phoneURL = place.phoneURL {
          Link(destination: phoneURL) {
            PlaceActionLabel(title: "Call") {
              Image(systemName: "phone.fill").foregroundStyle(Color.hw_blue)
            }
          }
          .placeActionStyle(prominent: false)
        }
        if let websiteURL = place.websiteURL {
          Link(destination: websiteURL) {
            PlaceActionLabel(title: "Website") {
              Image(systemName: "safari.fill").foregroundStyle(Color.hw_blue)
            }
          }
          .placeActionStyle(prominent: false)
        }
        if let favoritePlace = preferences.favoritePlaces.first(where: { $0.placeId == place.id }) {
          Button(action: {
            Task {
              await preferences.removeFavoritePlace(place: place)
            }
          }) {
            PlaceActionLabel(title: "Saved") {
              favoritePlace.saveButtonIcon.foregroundStyle(Color.hw_blue)
            }
          }
          .placeActionStyle(prominent: false)
        } else {
          Button(action: {
            Task {
              await preferences.addFavoritePlace(place: place, as: .other(place.name))
            }
          }) {
            PlaceActionLabel(title: "Save") {
              Image(systemName: "star").foregroundStyle(Color.hw_blue)
            }
          }
          .placeActionStyle(prominent: false)
          .contextMenu {
            Button(action: {
              Task {
                await preferences.addFavoritePlace(place: place, as: .home)
              }
            }) {
              Label("Save as Home", systemImage: "house.fill")
            }

            Button(action: {
              Task {
                await preferences.addFavoritePlace(place: place, as: .work)
              }
            }) {
              Label("Save as Work", systemImage: "briefcase.fill")
            }

            Button(action: {
              customName = place.name
              showingCustomNameAlert = true
            }) {
              Label("Save as other...", systemImage: "mappin")
            }
          }
        }
      }
      // Every action as tall as the tallest.
      .fixedSize(horizontal: false, vertical: true)
      .scenePadding(.bottom)
      // Revealed once the details have filled in, rather than gaining buttons as they arrive.
      .opacity(place.isPreview ? 0 : 1)
      .allowsHitTesting(!place.isPreview)
      .animation(.easeIn(duration: 0.15), value: place.isPreview)

      PlaceDetailsSection(place: place)
    }.scenePadding(.leading)
      .scenePadding(.trailing)
      .alert("Save as Favorite", isPresented: $showingCustomNameAlert) {
        TextField("Name", text: $customName)
        Button("Save") {
          Task {
            await preferences.addFavoritePlace(place: place, as: .other(customName))
          }
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("Enter a custom name for this favorite place.")
      }
  }
}

/// A place's action, like Directions or Save: on glass, a tile with its icon over its title.
private struct PlaceActionLabel<Icon: View>: View {
  let title: String
  @ViewBuilder let icon: Icon

  var body: some View {
    if #available(iOS 26.0, *) {
      // Sharing the row, however many there are.
      VStack(spacing: 2) {
        icon.font(.body)
        Text(title).font(.caption.weight(.semibold)).lineLimit(1)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .padding(.vertical, 2)
    } else {
      HStack {
        icon
        Text(title)
      }
    }
  }
}

extension View {
  /// A place's action, like Directions or Save: `prominent` for the main one.
  @ViewBuilder
  fileprivate func placeActionStyle(prominent: Bool) -> some View {
    if #available(iOS 26.0, *) {
      if prominent {
        self.buttonStyle(.glassProminent).tint(Color.hw_blue)
          .buttonBorderShape(.roundedRectangle(radius: 14))
      } else {
        self.buttonStyle(.glass).foregroundStyle(.primary)
          .buttonBorderShape(.roundedRectangle(radius: 14))
      }
    } else {
      self.padding()
        .foregroundColor(prominent ? .white : .primary)
        .background(prominent ? Color.hw_blue : .white)
        .cornerRadius(4)
    }
  }
}

/// How to reach a place, and where it is.
struct PlaceDetailsSection: View {
  var place: Place

  var body: some View {
    if place.isPreview || hasDetails {
      section
    }
  }

  private var hasDetails: Bool {
    place.phoneURL != nil || place.websiteURL != nil
      || addressFormatter.format(place: place, includeCountry: true) != nil
  }

  private var section: some View {
    VStack(alignment: .leading) {
      Text("Details").hwText(.heading)
      VStack(alignment: .leading) {
        if place.isPreview {
          HStack {
            ProgressView()
              .scaleEffect(0.8)
            Text("Loading details...")
              .hwText(.secondary)
          }
          .padding(.vertical, Space.s)
        } else {
          if let phoneNumber = place.phoneNumber, let phoneURL = place.phoneURL {
            let readable = phoneNumberKit.format(phoneNumber, toType: .national)
            CopyableDetail(title: "Phone", text: readable) {
              Link(readable, destination: phoneURL)
            }
            Divider()
          }
          if let websiteURL = place.websiteURL {
            CopyableDetail(title: "Website", text: websiteURL.absoluteString) {
              Link(websiteURL.absoluteString, destination: websiteURL)
            }
            Divider()
          }
          if let formattedAddress = addressFormatter.format(place: place, includeCountry: true) {
            CopyableDetail(title: "Address", text: formattedAddress) {
              Text(formattedAddress)
            }
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding()
      .background(
        Color.hw_contentArea, in: RoundedRectangle(cornerRadius: Color.hw_contentAreaCornerRadius)
      )
    }
  }
}

/// A place picked on the map while planning a trip, which can be added to it as a stop.
struct StopCandidateSheet: View {
  var place: Place
  @ObservedObject var tripPlan: TripPlan
  @State private var detent: PresentationDetent = .medium
  @State private var details: Place?

  var body: some View {
    let place = details ?? place
    return SheetContents(
      title: self.place.isPin ? place.name : self.place.name,
      onClose: { tripPlan.stopCandidate = nil }, headerStyle: .growing,
      currentDetent: $detent
    ) {
      ScrollView {
        VStack(alignment: .leading, spacing: Space.l) {
          Button {
            tripPlan.stopCandidate = nil
            tripPlan.addStop(place)
          } label: {
            Label("Add a stop", systemImage: "mappin.and.ellipse")
              .font(.body.weight(.medium))
              .foregroundStyle(.black)
              .padding(.horizontal, Space.m)
              .padding(.vertical, Space.s)
              .background(Color.hw_searchFieldBackground, in: RoundedRectangle(cornerRadius: 7))
          }
          .disabled(place.isPreview)
          PlaceDetailsSection(place: place)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .scenePadding(.horizontal)
      }
    }
    .loadsDetails(of: self.place, into: $details)
  }
}

#Preview("Place Sheet") {
  Text("").sheet(isPresented: .constant(true)) {
    PlaceDetailSheet(
      place: FixtureData.places[.zeitgeist], tripPlan: TripPlan(),
      presentationDetent: .constant(.medium), onClose: {}, didCompleteTrip: {})
  }
}

/// One of a place's details: held, it offers to copy all of `text`, marked while the menu is up.
private struct CopyableDetail<Value: View>: View {
  let title: String
  let text: String
  @ViewBuilder let value: Value
  @State private var isCopying = false
  @State private var menuRequests = 0

  var body: some View {
    VStack(alignment: .leading) {
      Text(title).hwText(.secondary)
      value
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(CopyMenu(text: text, requests: menuRequests, isShowing: $isCopying))
    .padding(Space.s)
    .background(
      Color.primary.opacity(isCopying ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 10)
    )
    .scaleEffect(isCopying ? 1.03 : 1)
    .padding(-Space.s)
    .animation(.snappy(duration: 0.2), value: isCopying)
    .contentShape(Rectangle())
    // Over a link's tap, which still goes through when the press is short.
    .highPriorityGesture(LongPressGesture().onEnded { _ in menuRequests += 1 })
    .accessibilityAction(named: "Copy \(title)") { UIPasteboard.general.string = text }
  }
}

/// Shows the edit menu, offering to copy all of `text`, each time `requests` goes up.
private struct CopyMenu: UIViewRepresentable {
  let text: String
  let requests: Int
  @Binding var isShowing: Bool

  func makeCoordinator() -> Coordinator {
    Coordinator()
  }

  func makeUIView(context: Context) -> UIView {
    let view = UIView()
    let interaction = UIEditMenuInteraction(delegate: context.coordinator)
    view.addInteraction(interaction)
    context.coordinator.interaction = interaction
    context.coordinator.requests = requests
    return view
  }

  func updateUIView(_ view: UIView, context: Context) {
    let coordinator = context.coordinator
    coordinator.text = text
    coordinator.isShowing = $isShowing
    guard requests != coordinator.requests else {
      return
    }
    coordinator.requests = requests
    // After this update, which the menu's marking the detail would otherwise be part of.
    DispatchQueue.main.async {
      coordinator.interaction?.presentEditMenu(
        with: UIEditMenuConfiguration(
          identifier: nil, sourcePoint: CGPoint(x: view.bounds.midX, y: view.bounds.minY)))
    }
  }

  final class Coordinator: NSObject, UIEditMenuInteractionDelegate {
    var text = ""
    var requests = 0
    var isShowing: Binding<Bool>?
    weak var interaction: UIEditMenuInteraction?

    func editMenuInteraction(
      _ interaction: UIEditMenuInteraction,
      willPresentMenuFor configuration: UIEditMenuConfiguration,
      animator: UIEditMenuInteractionAnimating
    ) {
      isShowing?.wrappedValue = true
    }

    func editMenuInteraction(
      _ interaction: UIEditMenuInteraction,
      willDismissMenuFor configuration: UIEditMenuConfiguration,
      animator: UIEditMenuInteractionAnimating
    ) {
      isShowing?.wrappedValue = false
    }

    func editMenuInteraction(
      _ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
      suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
      UIMenu(children: [
        UIAction(title: "Copy") { [text] _ in UIPasteboard.general.string = text }
      ])
    }
  }
}
