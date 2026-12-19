//
//  ManeuverList.swift
//  maps.earth
//
//  Created by Michael Kirk on 3/14/24.
//

import FerrostarCore
import FerrostarCoreFFI
import MapKit
import SwiftUI

struct ManeuverElement: Identifiable {
  let maneuver: Maneuver
  let id: Int

  init(maneuver: Maneuver, id: Int) {
    self.maneuver = maneuver
    self.id = id
  }
}

func image(maneuverType: ManeuverType) -> Image? {
  guard let name = imageName(maneuverType: maneuverType) else {
    return nil
  }
  return Image(systemName: name)
}

func imageName(maneuverType: ManeuverType) -> String? {
  switch maneuverType {
  case .none:
    nil
  case .start:
    "mappin.circle"
  case .startRight:
    "mappin.circle"
  case .startLeft:
    "mappin.circle"
  case .destination:
    "flag.checkered.circle"
  case .destinationRight:
    "flag.checkered.circle"
  case .destinationLeft:
    "flag.checkered.circle"
  case .becomes:
    "info.circle"
  case .continue:
    "arrow.up"
  case .slightRight:
    "arrow.up.right"
  case .right:
    "arrow.turn.up.right"
  case .sharpRight:
    "arrow.turn.up.right"
  case .uturnRight:
    "arrow.uturn.right"
  case .uturnLeft:
    "arrow.uturn.left"
  case .sharpLeft:
    "arrow.turn.up.left"
  case .left:
    "arrow.turn.up.left"
  case .slightLeft:
    "arrow.up.left"
  case .rampStraight:
    "arrow.up"
  case .rampRight:
    "arrow.up.right"
  case .rampLeft:
    "arrow.up.left"
  case .exitRight:
    "arrow.up.right"
  case .exitLeft:
    "arrow.up.left"
  case .stayStraight:
    "arrow.up"
  case .stayRight:
    "arrow.up.right"
  case .stayLeft:
    "arrow.up.left"
  case .merge:
    "arrow.merge"
  case .roundaboutEnter:
    "arrow.triangle.2.circlepath"
  case .roundaboutExit:
    "arrow.triangle.2.circlepath"
  case .ferryEnter:
    "ferry"
  case .ferryExit:
    "ferry"
  case .transit:
    "info.circle"
  case .transitTransfer:
    "info.circle"
  case .transitRemainOn:
    "info.circle"
  case .transitConnectionStart:
    "info.circle"
  case .transitConnectionTransfer:
    "info.circle"
  case .transitConnectionDestination:
    "info.circle"
  case .postTransitConnectionDestination:
    "info.circle"
  case .mergeRight:
    "arrow.merge"
  case .mergeLeft:
    "arrow.merge"
  case .elevatorEnter:
    "square.and.arrow.down"
  case .stepsEnter:
    "stairs"
  case .escalatorEnter:
    "stairs"
  case .buildingEnter:
    "door.left.hand.open"
  case .buildingExit:
    "door.right.hand.open"
  }
}

struct ManeuverList: View {
  var trip: Trip
  @ObservedObject var tripPlan: TripPlan
  var maneuvers: [Maneuver]
  var onGo: (() -> Void)?
  @State private var isShowingClimbs = false

  var body: some View {
    let maneuversElements = maneuvers.enumerated().map {
      ManeuverElement(maneuver: $1, id: $0)
    }

    VStack(alignment: .leading) {
      HStack(alignment: .top) {
        StepsSummary(trip: trip)
        Spacer()
        if let onGo {
          GoButton(action: onGo).scenePadding(.trailing)
        }
      }.scenePadding(.leading)
      ScrollViewReader { scroller in
        List {
          StepsStopList(trip: trip) { idx in
            let stop = trip.stops[idx]
            tripPlan.focusedStep = stop.focusedStep
            // A walk, ride, or drive lists no stops, so the turn nearest one stands in for it.
            let nearest = maneuversElements.min {
              $0.maneuver.startPoint.lngLat.distance(to: stop.location)
                < $1.maneuver.startPoint.lngLat.distance(to: stop.location)
            }
            if let nearest {
              withAnimation { scroller.scrollTo(nearest.id, anchor: .center) }
            }
          }
          if let elevation = trip.elevation {
            ElevationChart(
              elevation: elevation, stopMeters: trip.stopMeters,
              scrubFraction: $tripPlan.scrubFraction,
              onSelectClimb: { tripPlan.select(climb: $0, of: elevation) }
            ).frame(height: 100)
            steepSections(elevation)
          }
          ForEach(maneuversElements) { el in
            let maneuver = el.maneuver
            Button {
              tripPlan.focusedStep = TripPlan.FocusedStep(
                location: maneuver.startPoint.lngLat, label: .text(maneuver.instruction ?? ""))
            } label: {
              ManeuverRow(
                type: maneuver.type, instruction: maneuver.instruction,
                detail: maneuver.verbalPostTransitionInstruction)
            }.buttonStyle(.plain)
          }
        }.hwListStyle()
      }
    }
  }

  /// The leg's steep stretches, collapsed under how far it climbs and descends in all.
  @ViewBuilder
  private func steepSections(_ elevation: LegElevation) -> some View {
    let header = HStack(spacing: 4) {
      Text("Hills:")
      ElevationTotals(trip: trip, elevation: elevation)
    }.hwText(.secondary)
    if elevation.steepSections.isEmpty {
      header
    } else {
      DisclosureGroup(isExpanded: $isShowingClimbs) {
        ForEach(elevation.steepSections, id: \.self) { section in
          Button {
            tripPlan.select(climb: section, of: elevation)
          } label: {
            SteepSectionRow(trip: trip, section: section)
          }.buttonStyle(.plain)
        }
      } label: {
        header
      }
    }
  }
}

/// e.g. "↗ 9%  200 ft on E Thomas St, steepest 12%"
struct SteepSectionRow: View {
  let trip: Trip
  let section: SteepSection

  var body: some View {
    HStack(spacing: Space.m) {
      Text("\(section.isClimb ? "↗" : "↘") \(section.percent)%").bold()
        .foregroundStyle(section.isClimb ? Color.hw_amber700 : Color.hw_teal700)
      Text(description)
      Spacer()
    }.contentShape(Rectangle())
  }

  private var description: String {
    let length = trip.formatFeetOrMeters(meters: section.endMeters - section.startMeters)
    let steepest = "\(Int((abs(section.maxGrade) * 100).rounded()))%"
    if let streetName = section.streetName {
      return "\(length) on \(streetName), steepest \(steepest)"
    } else {
      return "\(length), steepest \(steepest)"
    }
  }
}

struct ManeuverListSheetContents: View {
  var trip: Trip
  @ObservedObject var tripPlan: TripPlan
  var maneuvers: [Maneuver]
  @Binding var currentDetent: PresentationDetent
  var onGo: (() -> Void)?
  var onClose: () -> Void

  var body: some View {
    SheetContents(title: "Steps", onClose: onClose, currentDetent: $currentDetent) {
      ManeuverList(trip: trip, tripPlan: tripPlan, maneuvers: maneuvers, onGo: onGo)
    }
    // The map moves to show a tapped step or climb, which is no use behind a full-height sheet.
    .onChange(of: tripPlan.focusedStep) { focusedStep in
      if focusedStep != nil { dropFromFullHeight() }
    }
    .onChange(of: tripPlan.focusedClimb) { focusedClimb in
      if focusedClimb != nil { dropFromFullHeight() }
    }
  }

  private func dropFromFullHeight() {
    if currentDetent == .large {
      currentDetent = .medium
    }
  }
}

/// A turn in a list of steps: its icon, what to do, and what follows.
struct ManeuverRow: View {
  var type: ManeuverType
  var instruction: String?
  var detail: String?

  var body: some View {
    HStack(spacing: Space.l) {
      image(maneuverType: type).imageScale(.large)
      VStack(alignment: .leading) {
        if let instruction {
          Text(instruction)
        }
        if let detail {
          Text(detail).hwText(.secondary)
        }
      }
      Spacer()
    }.contentShape(Rectangle())
  }
}

/// While the user is navigating in CarPlay, the phone shows a simplified UI.
struct CarPlayDriveSteps: View {
  @ObservedObject var session: NavigationSession
  @Binding var detent: PresentationDetent
  var onEnd: () -> Void

  /// A turn, and the drive until the next one.
  private struct Turn {
    let type: ManeuverType
    let instruction: String
    let distanceAfter: Double?
  }

  /// Just tall enough for the trip's progress and End.
  static let progressDetent = PresentationDetent.height(96)

  var body: some View {
    let turns = self.turns
    let next = nextTurnIndex
    VStack(alignment: .leading) {
      if session.hasArrived {
        TripCompleteBanner(destinationName: session.destination.name, onTapExit: onEnd)
      } else {
        HStack {
          progress
          Spacer()
          GoButton(kind: .endDrive, action: onEnd)
        }
      }
      if !session.hasArrived, detent != Self.progressDetent {
        Text(session.destination.name ?? "").hwText(.heading).padding(.top)
        ScrollViewReader { scroller in
          List(turns.indices, id: \.self) { idx in
            let turn = turns[idx]
            ManeuverRow(
              type: turn.type, instruction: turn.instruction,
              detail: turn.distanceAfter.map {
                "Continue for \(Self.distanceFormatter.string(fromDistance: $0))."
              }
            )
            .fontWeight(idx == next ? .semibold : nil)
            .opacity(next.map { idx < $0 } ?? false ? 0.5 : 1)
            .listRowBackground(idx == next ? Color.hw_activeRoute.opacity(0.15) : nil)
          }
          .hwListStyle()
          .onAppear {
            if let next { scroller.scrollTo(next, anchor: .center) }
          }
          .onChange(of: next) { next in
            if let next { withAnimation { scroller.scrollTo(next, anchor: .center) } }
          }
        }
      }
    }
    .frame(maxHeight: .infinity, alignment: .top)
    .onChange(of: session.hasArrived) { hasArrived in
      if hasArrived { withAnimation { detent = .medium } }
    }
  }

  /// When we'll arrive, and how long and far until then.
  private var progress: some View {
    let progress = session.navigationState?.currentProgress
    return HStack(spacing: 20) {
      stat(
        progress.map {
          Date.now.addingTimeInterval($0.durationRemaining).formatted(
            date: .omitted, time: .shortened)
        }, "Arrival")
      stat(
        progress.flatMap {
          DateComponentsFormatter.hoursMinutes.string(from: $0.durationRemaining)
        },
        "Duration")
      stat(
        progress.map { Self.distanceFormatter.string(fromDistance: $0.distanceRemaining) },
        "Distance")
    }
  }

  private func stat(_ value: String?, _ label: String) -> some View {
    VStack {
      Text(value ?? "–").hwText(.heading).monospacedDigit()
      Text(label).hwText(.caption)
    }
  }

  /// The start, then the turn ending each step, as the car announces it. The route ends with a
  /// step of its own for arriving, which the step before it already announces.
  private var turns: [Turn] {
    let steps = session.route.steps
    let start = Turn(
      type: .start, instruction: steps.first?.roadName.map { "Start on \($0)" } ?? "Start",
      distanceAfter: steps.first?.distance)
    return [start]
      + steps.indices.dropLast().compactMap { idx in
        guard let banner = steps[idx].visualInstructions.first?.primaryContent else { return nil }
        let distanceAfter = steps[idx + 1].distance
        return Turn(
          type: ManeuverType(banner.maneuverType, banner.maneuverModifier),
          instruction: banner.text,
          distanceAfter: distanceAfter > 0 ? distanceAfter : nil)
      }
  }

  /// The turn ending the step we're on, or arriving once we're on the last.
  private var nextTurnIndex: Int? {
    let steps = session.route.steps
    guard let remaining = session.navigationState?.remainingSteps, !remaining.isEmpty else {
      return nil
    }
    return min(steps.count - remaining.count + 1, steps.count - 1)
  }

  private static let distanceFormatter = MKDistanceFormatter()
}

extension DateComponentsFormatter {
  /// e.g. "1 hr, 5 min"
  static let hoursMinutes: DateComponentsFormatter = {
    let formatter = DateComponentsFormatter()
    formatter.unitsStyle = .abbreviated
    formatter.allowedUnits = [.hour, .minute]
    return formatter
  }()
}

extension ManeuverType {
  /// The nearest of ours to a turn the car announces.
  init(_ type: FerrostarCoreFFI.ManeuverType?, _ modifier: FerrostarCoreFFI.ManeuverModifier?) {
    switch (type, modifier) {
    case (.depart, _): self = .start
    case (.arrive, _): self = .destination
    case (.roundabout, _), (.rotary, _), (.roundaboutTurn, _): self = .roundaboutEnter
    case (.exitRoundabout, _), (.exitRotary, _): self = .roundaboutExit
    case (.merge, _): self = .merge
    case (.onRamp, .some(.left)), (.onRamp, .some(.slightLeft)), (.onRamp, .some(.sharpLeft)):
      self = .rampLeft
    case (.onRamp, .some(.right)), (.onRamp, .some(.slightRight)), (.onRamp, .some(.sharpRight)):
      self = .rampRight
    case (.offRamp, .some(.left)), (.offRamp, .some(.slightLeft)), (.offRamp, .some(.sharpLeft)):
      self = .exitLeft
    case (.offRamp, _): self = .exitRight
    case (.fork, .some(.left)), (.fork, .some(.slightLeft)), (.fork, .some(.sharpLeft)):
      self = .stayLeft
    case (.fork, .some(.right)), (.fork, .some(.slightRight)), (.fork, .some(.sharpRight)):
      self = .stayRight
    case (_, .some(.uTurn)): self = .uturnLeft
    case (_, .some(.sharpRight)): self = .sharpRight
    case (_, .some(.right)): self = .right
    case (_, .some(.slightRight)): self = .slightRight
    case (_, .some(.slightLeft)): self = .slightLeft
    case (_, .some(.left)): self = .left
    case (_, .some(.sharpLeft)): self = .sharpLeft
    default: self = .continue
    }
  }
}

#Preview("Walking Maneuvers") {
  let trip = FixtureData.walkTrips[0]
  guard case .nonTransit(let nonTransitLeg) = trip.legs[0].modeLeg else {
    fatalError("unexpected legs for trip")
  }

  return Text("").sheet(isPresented: .constant(true)) {
    ManeuverListSheetContents(
      trip: trip, tripPlan: FixtureData.walkTripPlan, maneuvers: nonTransitLeg.maneuvers,
      currentDetent: .constant(initialDetentHeight), onGo: {}, onClose: {})
  }
}

#Preview("All Maneuvers") {
  let trip = FixtureData.walkTrips[0]
  let maneuvers = ManeuverType.allCases.map { maneuver in
    Maneuver(
      instruction: "maneuver: \(maneuver)", type: maneuver,
      verbalPostTransitionInstruction: "Go 123 miles.",
      startPoint: LonLatPair(LngLat(lng: -122.3, lat: 47.6)))
  }

  return Text("").sheet(isPresented: .constant(true)) {
    ManeuverListSheetContents(
      trip: trip, tripPlan: FixtureData.walkTripPlan, maneuvers: maneuvers,
      currentDetent: .constant(initialDetentHeight), onGo: {}, onClose: {})
  }
}

#Preview("Biking, with grades") {
  let tripPlan = FixtureData.bikeGradeTripPlan
  let trip = tripPlan.selectedTrip!
  guard case .nonTransit(let nonTransitLeg) = trip.legs[0].modeLeg else {
    fatalError("unexpected legs for trip")
  }

  return Text("").sheet(isPresented: .constant(true)) {
    ManeuverListSheetContents(
      trip: trip, tripPlan: tripPlan, maneuvers: nonTransitLeg.maneuvers,
      currentDetent: .constant(initialDetentHeight), onGo: {}, onClose: {})
  }
}
