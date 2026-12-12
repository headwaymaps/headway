//
//  TripList.swift
//  maps.earth
//
//  Created by Michael Kirk on 5/23/24.
//

import SwiftUI

struct TripList: View {
  @ObservedObject var tripPlan: TripPlan
  @Binding var trips: [Trip]
  @State var stepsDetent: PresentationDetent = initialDetentHeight
  @State private var selectedGroupId: UUID?

  /// Side by side, swiped between, rather than stacked: for a sheet with room for one trip.
  var isCarousel = false
  /// The carousel's trip group in view.
  @State private var scrolledGroupId: UUID?
  @State private var directionsError: Error?
  @Environment(\.reportCarouselBottom) private var reportCarouselBottom
  @Environment(\.didPickTripFromList) private var didPickTripFromList

  var body: some View {
    Group {
      if isCarousel, #available(iOS 17.0, *) {
        carousel
      } else {
        list
      }
    }.sheet(item: stepsTrip, onDismiss: { stepsDetent = initialDetentHeight }) { trip in
      let _ = assert(trip.legs.count > 0)
      if trip.legs.count == 1, case .nonTransit(let nonTransitLeg) = trip.legs[0].modeLeg {
        ManeuverListSheetContents(
          trip: trip, tripPlan: tripPlan, maneuvers: nonTransitLeg.maneuvers,
          currentDetent: $stepsDetent,
          // Like the trip list, a transit search has no GO, even for a trip that's all walking.
          onGo: tripPlan.mode == .transit
            ? nil
            : {
              // Navigation covers the whole screen, which it can't do over the steps sheet.
              tripPlan.isShowingSteps = false
              navigate(trip: trip)
            },
          onClose: { tripPlan.isShowingSteps = false })
      } else {
        MultiModalTripDetailsSheetContents(
          trip: trip, currentDetent: $stepsDetent,
          onFocus: { tripPlan.focusedStep = $0 },
          onClose: { tripPlan.isShowingSteps = false })
      }
    }
  }

  private var list: some View {
    ScrollViewReader { scrollView in
      LazyVStack(spacing: Space.s) {
        ForEach(groups, id: \.id) { group in
          let card = RoundedRectangle(cornerRadius: Color.hw_contentAreaCornerRadius)
          row(group)
            .background(Color.hw_contentArea)
            .clipShape(card)
            .overlay {
              if tripPlan.selectedTrip.map(group.contains) == true {
                card.strokeBorder(Color.hw_activeRoute, lineWidth: 2)
              }
            }
            .id(group.id)
        }
      }
      .padding(.bottom, Space.xl)
      .onChange(of: tripPlan.selectedTrip) { newValue in
        guard let newValue, let group = groups.first(where: { $0.contains(newValue) }) else {
          return
        }
        // Picking another departure of the same trip leaves its row where the rider tapped it.
        guard group.id != selectedGroupId else {
          return
        }
        selectedGroupId = group.id
        withAnimation {
          scrollView.scrollTo(group.id, anchor: .top)
        }
      }
    }
  }

  @available(iOS 17.0, *)
  private var carousel: some View {
    VStack(spacing: Space.xs) {
      carouselCards
      if groups.count > 1 {
        PageDots(
          count: groups.count,
          current: Binding(
            get: { groups.firstIndex { $0.id == scrolledGroupId } ?? 0 },
            set: { idx in withAnimation { scrolledGroupId = groups[idx].id } })
        )
      }
    }
    .onGeometryChange(for: CGFloat.self) {
      $0.frame(in: .named(TripPlanSheetContents.contentSpace)).maxY
    } action: { bottom in
      // Between one mode's trips and the next's, the sheet keeps its height, so it goes
      // straight from one to the other.
      if !groups.isEmpty {
        reportCarouselBottom(bottom)
      }
    }
    .padding(.bottom, Space.xl)
  }

  @available(iOS 17.0, *)
  private var carouselCards: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      // Not lazy: the carousel is as tall as its tallest card, even one not yet in view.
      HStack(alignment: .top, spacing: Space.s) {
        ForEach(groups, id: \.id) { group in
          row(group)
            // Level with the row's own top padding, so a sparse card's content sits centered.
            .padding(.bottom, Space.s)
            .frame(maxHeight: .infinity)
            .background(Color.hw_contentArea)
            .clipShape(RoundedRectangle(cornerRadius: Color.hw_contentAreaCornerRadius))
            .containerRelativeFrame(.horizontal)
            .id(group.id)
        }
      }
      .scrollTargetLayout()
    }
    .scrollTargetBehavior(.viewAligned)
    .scrollPosition(id: $scrolledGroupId)
    // Edge to edge, each card centered as it's picked, as wide as the rest of the sheet's
    // controls, with its neighbors peeking in either side.
    .contentMargins(.horizontal, Space.l, for: .scrollContent)
    .padding(.horizontal, -Space.l)
    .onAppear {
      scrolledGroupId = tripPlan.selectedTrip.flatMap { selected in
        groups.first { $0.contains(selected) }?.id
      }
    }
    // Swiping to a trip picks it.
    .onChange(of: scrolledGroupId) { groupId in
      guard let group = groups.first(where: { $0.id == groupId }),
        tripPlan.selectedTrip.map(group.contains) != true
      else {
        return
      }
      tripPlan.selectedTrip = group.nextDeparture(at: .now)
    }
    // Picking a trip elsewhere, like on the map, brings it into view.
    .onChange(of: tripPlan.selectedTrip) { selected in
      guard let selected, let group = groups.first(where: { $0.contains(selected) }),
        group.id != scrolledGroupId
      else {
        return
      }
      withAnimation { scrolledGroupId = group.id }
    }
    .alert(
      "Couldn't get directions",
      isPresented: Binding(get: { directionsError != nil }, set: { _ in directionsError = nil })
    ) {
    } message: {
      Text(directionsError?.localizedDescription ?? "")
    }
  }

  /// A trip group's row: its shown departure, which a tap picks, or once picked, opens.
  private func row(_ group: TripGroup) -> some View {
    // Re-read, so a row moves on to its next departure as earlier ones leave.
    TimelineView(.periodic(from: .now, by: 30)) { context in
      let trip = shownTrip(group, now: context.date)
      VStack(alignment: .leading) {
        Button(action: {
          if tripPlan.selectedTrip == trip {
            // single-mode steps from OTP aren't supported yet
            if trip.legs.count > 1 || tripPlan.mode != .transit {
              tripPlan.isShowingSteps = true
            }
          } else {
            pick(trip)
          }
        }) {
          HStack {
            if tripPlan.mode == .transit {
              TransitPlanItem(
                group: group, trip: trip,
                onSelect: { pick($0) },
                onFocus: { focus($0, of: trip) }
              ) {
                tripPlan.selectedTrip = trip
                tripPlan.isShowingSteps = true
              }
            } else {
              NonTransitPlanItem(trip: trip) { navigate(trip: trip) }
            }
          }
          .padding(.top, Space.s)
          .padding(.leading, Space.l)
          // The whole row picks the trip, not just what's drawn in it.
          .contentShape(Rectangle())
        }
        // Not tinted, as it was as a List row.
        .buttonStyle(.plain)
      }
    }
  }

  private func pick(_ trip: Trip) {
    tripPlan.selectedTrip = trip
    if !isCarousel {
      didPickTripFromList()
    }
  }

  private var groups: [TripGroup] {
    TripGroup.group(trips)
  }

  /// The group's picked departure, else the next one yet to leave.
  private func shownTrip(_ group: TripGroup, now: Date) -> Trip {
    if let selected = tripPlan.selectedTrip, group.contains(selected) {
      return selected
    }
    return group.nextDeparture(at: now)
  }

  /// Picks `trip`, or once it's picked, zooms to where its leg at `legIdx` starts.
  private func focus(_ step: TripPlan.FocusedStep, of trip: Trip) {
    guard tripPlan.selectedTrip == trip else {
      tripPlan.selectedTrip = trip
      return
    }
    tripPlan.focusedStep = step
  }

  /// Starts turn-by-turn navigation along `trip`.
  private func navigate(trip: Trip) {
    // The directions API answers with the same list, so matches the trip by position in it.
    let tripIdx = trips.firstIndex(of: trip)!
    tripPlan.selectedTrip = trip
    Task {
      do {
        let route = try await DirectionsService().route(
          from: trip.from, vias: tripPlan.vias.map(\.location), to: trip.to, mode: tripPlan.mode,
          transitWithBike: tripPlan.bringsBike, tripIdx: tripIdx)
        Env.current.navigator.start(
          route: route, travelMode: tripPlan.mode, measurementSystem: searcher.measurementSystem)
      } catch {
        print("error when getting directions: \(error)")
        directionsError = error
      }
    }
  }

  /// The trip whose steps are showing, if any.
  var stepsTrip: Binding<Trip?> {
    Binding(
      get: { tripPlan.isShowingSteps ? tripPlan.selectedTrip : nil },
      set: { tripPlan.isShowingSteps = $0 != nil })
  }
}

#Preview("walking") {
  let tripPlan = FixtureData.walkTripPlan
  let trips = try! tripPlan.trips.get()
  return TripList(tripPlan: tripPlan, trips: .constant(trips))
}

/// The system's dots for which of several pages is showing, which a tap or drag can also change.
private struct PageDots: UIViewRepresentable {
  let count: Int
  @Binding var current: Int

  func makeUIView(context: Context) -> UIPageControl {
    let control = UIPageControl()
    control.hidesForSinglePage = true
    control.currentPageIndicatorTintColor = .label
    control.pageIndicatorTintColor = .tertiaryLabel
    control.addTarget(
      context.coordinator, action: #selector(Coordinator.changed), for: .valueChanged)
    return control
  }

  func updateUIView(_ control: UIPageControl, context: Context) {
    context.coordinator.parent = self
    control.numberOfPages = count
    control.currentPage = current
  }

  func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

  final class Coordinator: NSObject {
    var parent: PageDots

    init(parent: PageDots) { self.parent = parent }

    @objc func changed(_ control: UIPageControl) { parent.current = control.currentPage }
  }
}

private struct ReportCarouselBottomKey: EnvironmentKey {
  static let defaultValue: (CGFloat) -> Void = { _ in }
}

private struct DidPickTripFromListKey: EnvironmentKey {
  static let defaultValue: () -> Void = {}
}

extension EnvironmentValues {
  /// Told when the rider picks a trip from the list, rather than swiping the carousel to it.
  var didPickTripFromList: () -> Void {
    get { self[DidPickTripFromListKey.self] }
    set { self[DidPickTripFromListKey.self] = newValue }
  }

  /// Told how far down the sheet's content the trip carousel ends, page dots and all.
  var reportCarouselBottom: (CGFloat) -> Void {
    get { self[ReportCarouselBottomKey.self] }
    set { self[ReportCarouselBottomKey.self] = newValue }
  }
}
