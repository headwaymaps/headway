//
//  MultiModalTripDetails.swift
//  maps.earth
//
//  Created by Michael Kirk on 3/14/24.
//

import SwiftUI

struct TripDiagram {
  enum Element {
    case node(Node)
    case edge(TripLeg, badge: LegBadge)
  }

  enum Node {
    case origin(from: Place, departureTime: Date)
    case stop(departingLeg: TripLeg)
    /// A stop on the way the traveler asked for, rather than one the trip happens to make.
    case via(departingLeg: TripLeg, name: String)
    case destination(to: Place, arrivalTime: Date)

    var lngLat: LngLat {
      switch self {
      case .origin(from: let place, departureTime: _): place.location
      case .stop(let leg), .via(let leg, name: _): leg.fromPlace.location
      case .destination(to: let place, arrivalTime: _): place.location
      }
    }
  }

  let trip: Trip
  var elements: [Element]
  init(trip: Trip) {
    self.trip = trip
    var elements: [Element] = []
    let firstLeg = trip.legs[0]
    elements.append(
      .node(.origin(from: trip.from, departureTime: firstLeg.startTime))
    )
    let badges = TripGroup(trips: [trip]).legBadges
    let stopLegIndices = trip.stopLegIndices
    for (legIdx, leg) in trip.legs.enumerated() {
      if stopLegIndices.contains(legIdx) {
        elements.append(.node(.via(departingLeg: leg, name: trip.stopName(departingLeg: leg))))
      } else if legIdx > 0 {
        elements.append(.node(.stop(departingLeg: leg)))
      }
      elements.append(.edge(leg, badge: badges[legIdx]))
    }
    elements.append(
      .node(.destination(to: trip.to, arrivalTime: trip.legs.last!.endTime))
    )

    self.elements = elements
  }
}

extension MultiModalTripDetails {
  init(trip: Trip, onFocus: @escaping (TripPlan.FocusedStep) -> Void) {
    self.init(tripDiagram: TripDiagram(trip: trip), onFocus: onFocus)
  }
}

extension TripDiagram.Element {
  /// Where the map zooms to when the rider taps this step of `trip`, and what it says there.
  func focusedStep(in trip: Trip) -> TripPlan.FocusedStep {
    switch self {
    case .node(.origin(from: _, departureTime: _)): trip.legs[0].focusedStep
    case .node(.stop(let leg)), .edge(let leg, badge: _): leg.focusedStep
    // A stop names itself, rather than what sets off from it.
    case .node(.via(let leg, name: _)): trip.focusedStop(departingLeg: leg)
    case .node(.destination(let place, arrivalTime: _)):
      TripPlan.FocusedStep(location: place.location, label: .text("Arrive at your destination"))
    }
  }
}

struct MultiModalTripDetails: View {
  var tripDiagram: TripDiagram
  var onFocus: (TripPlan.FocusedStep) -> Void

  var trip: Trip {
    tripDiagram.trip
  }

  var body: some View {
    let stopIndices = stopIndices
    VStack(alignment: .leading) {
      StepsSummary(trip: trip).scenePadding(.leading)
      ScrollViewReader { scroller in
        ScrollView {
          StepsStopList(trip: trip) { idx in
            onFocus(trip.stops[idx].focusedStep)
            withAnimation { scroller.scrollTo(RowId.stop(idx), anchor: .center) }
          }
          .padding(.horizontal)
          Grid(alignment: .trailing, verticalSpacing: 0) {
            ForEach(Array(tripDiagram.elements.enumerated()), id: \.0) { elementIdx, step in
              GridRow(alignment: .top) {
                switch step {
                case .node(.origin(from: let place, departureTime: let departureTime)):
                  StepTime(time: departureTime, realTime: trip.legs[0].isRealTime)
                    .padding(.vertical, 4)
                  node(
                    StopDot(index: 0, count: 2, isSet: true),
                    lineBelow: trip.legs[0].activeLineColor)
                  HStack {
                    Text("Depart: \(place.name)")
                    Spacer()
                  }
                  .padding(.vertical, 4)
                case .node(.stop(let leg)):
                  StepTime(time: leg.startTime, realTime: leg.isRealTime)
                    .padding(.vertical, 4)
                  // A little smaller than the stops the rider named.
                  node(
                    Circle().strokeBorder(.secondary, lineWidth: 2)
                      .background(Circle().fill(.white))
                      .frame(width: ViaDot.size - 3, height: ViaDot.size - 3),
                    lineBelow: leg.activeLineColor)
                  HStack {
                    Text(leg.fromPlace.name ?? "")
                    Spacer()
                  }.padding(.top, 4)
                case .node(.via(let leg, let name)):
                  StepTime(time: leg.startTime, realTime: leg.isRealTime)
                    .padding(.vertical, 4)
                  node(ViaDot(), lineBelow: leg.activeLineColor)
                  HStack {
                    Text(name)
                    Spacer()
                  }
                  .padding(.vertical, 4)
                case .node(.destination(to: let place, arrivalTime: let arrivalTime)):
                  StepTime(time: arrivalTime, realTime: trip.legs[trip.legs.count - 1].isRealTime)
                    .padding(.vertical, 4)
                  node(StopDot(index: 1, count: 2, isSet: true), lineBelow: nil)
                  HStack {
                    Text("Arrive: \(place.name)")
                    Spacer()
                  }
                  .padding(.vertical, 4)

                case .edge(let leg, let badge):
                  RoutePill(badge: badge).padding(.top, 4)
                  Spacer().frame(minWidth: 4, maxWidth: 4, maxHeight: .infinity)
                    .padding(.vertical, 30)
                    // Into the middle of the nodes either side, which draw over it, as stops do
                    // over the route on the map.
                    .background(leg.activeLineColor.padding(.vertical, -16))
                    .frame(width: timelineWidth)
                    .zIndex(-1)
                  HStack {
                    legDescription(leg).padding(.top, 4)
                    Spacer()
                  }
                }
              }
              .contentShape(Rectangle())
              .onTapGesture { onFocus(step.focusedStep(in: trip)) }
              .accessibilityElement(children: .combine)
              .accessibilityAddTraits(.isButton)
              .accessibilityHint("Shows this step on the map")
              .accessibilityAction { onFocus(step.focusedStep(in: trip)) }
              .id(rowId(elementIdx: elementIdx, stopIndices: stopIndices))
            }
          }.padding()
        }
      }
    }
  }

  /// A row of the timeline, named by the stop it is, from the start, so tapping that stop above
  /// can scroll to it.
  private enum RowId: Hashable {
    case stop(Int)
    case element(Int)
  }

  private func rowId(elementIdx: Int, stopIndices: [Int?]) -> RowId {
    stopIndices[elementIdx].map { .stop($0) } ?? .element(elementIdx)
  }

  /// A node's marker, with its leg's line running from under the marker's middle to the next row,
  /// however tall this one is.
  private func node(_ marker: some View, lineBelow: Color?) -> some View {
    marker
      .frame(width: timelineWidth, height: timelineWidth)
      .padding(.vertical, 4)
      .frame(maxHeight: .infinity, alignment: .top)
      .background(alignment: .top) {
        if let lineBelow {
          lineBelow.frame(width: 4).padding(.top, 4 + timelineWidth / 2)
        }
      }
  }

  /// For each element of the timeline, which of the trip's stops it is, if any.
  private var stopIndices: [Int?] {
    var vias = 0
    return tripDiagram.elements.map { element in
      switch element {
      case .node(.origin): return 0
      case .node(.via):
        vias += 1
        return vias
      case .node(.destination): return trip.vias.count + 1
      case .node(.stop), .edge: return nil
      }
    }
  }
}

extension MultiModalTripDetails {
  /// What riding or walking a leg involves, beyond the pill beside it: "toward Lynnwood" over
  /// "25 min · 9 stops", or for a walk, how far.
  @ViewBuilder
  func legDescription(_ leg: TripLeg) -> some View {
    if let transitLeg = leg.transitLeg {
      let facts = [
        "\(leg.durationMinutes) min",
        leg.stopsRidden.map { $0 == 1 ? "1 stop" : "\($0) stops" },
      ].compactMap { $0 }.joined(separator: " · ")
      VStack(alignment: .leading) {
        if let headsign = transitLeg.headsign {
          Text("toward \(headsign)")
        }
        Text(facts).foregroundStyle(.secondary)
      }
    } else {
      Text(trip.legDistanceFormatted(meters: leg.geometry.distance() ?? 0))
    }
  }
}

/// When a step happens, marked when the time comes from live data.
struct StepTime: View {
  var time: Date
  var realTime: Bool

  var body: some View {
    HStack(spacing: 2) {
      if realTime {
        Image(systemName: "dot.radiowaves.up.forward").font(.caption)
          .accessibilityLabel("Live")
      }
      Text(time.formatted(date: .omitted, time: .shortened))
    }
  }
}

/// Atop a trip's steps: how long it takes, when it arrives, and each stop from start to end, which
/// shows that place on the map.
/// How long a trip takes, and when and how far it arrives.
struct StepsSummary: View {
  var trip: Trip

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
      Text(trip.durationFormatted).hwText(.heading)
      Text(trip.summaryFormatted).hwText(.secondary)
    }
  }
}

/// A trip's stops down a rail like the trip planner's, but with nothing to drag.
struct StepsStopList: View {
  var trip: Trip
  /// When the stop at this index, from the start, is tapped.
  var onSelect: (Int) -> Void

  var body: some View {
    let stops = trip.stops
    VStack(spacing: 0) {
      ForEach(stops.indices, id: \.self) { idx in
        Button {
          onSelect(idx)
        } label: {
          HStack(spacing: Space.xs) {
            StopDot(index: idx, count: stops.count, isSet: true)
              .frame(width: 36, height: 36)
              .background { railSegment(idx: idx, count: stops.count) }
            Text(stops[idx].name).lineLimit(1)
            Spacer(minLength: 0)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows this place on the map")
      }
    }
  }

  /// The rail's line through a stop's marker, from the one before to the one after.
  private func railSegment(idx: Int, count: Int) -> some View {
    VStack(spacing: 0) {
      Rectangle().fill(idx > 0 ? Color.hw_activeRoute : .clear)
      Rectangle().fill(idx < count - 1 ? Color.hw_activeRoute : .clear)
    }
    .frame(width: 4)
  }
}

extension Place {
  /// Shows the place on the map, labelled with its name.
  var focusedStep: TripPlan.FocusedStep {
    TripPlan.FocusedStep(location: location, label: .text(name))
  }
}

let timelineWidth: CGFloat = 24
struct MultiModalTripDetailsSheetContents: View {
  var trip: Trip
  @Binding var currentDetent: PresentationDetent
  var onFocus: (TripPlan.FocusedStep) -> Void
  var onClose: () -> Void

  var body: some View {
    SheetContents(title: "Steps", onClose: onClose, currentDetent: $currentDetent) {
      MultiModalTripDetails(trip: trip, onFocus: onFocus)
    }
  }
}

#Preview("Bus Trip Details") {
  let trip = FixtureData.transitTrips[0]
  return Text("").sheet(isPresented: .constant(true)) {
    MultiModalTripDetailsSheetContents(
      trip: trip, currentDetent: .constant(initialDetentHeight), onFocus: { _ in }, onClose: {})
  }
}
