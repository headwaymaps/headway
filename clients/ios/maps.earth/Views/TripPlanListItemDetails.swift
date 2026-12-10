//
//  TripPlanListItemDetails.swift
//  maps.earth
//
//  Created by Michael Kirk on 4/5/24.
//

import SwiftUI

struct NonTransitPlanItem: View {
  var trip: Trip
  var onGo: (() -> Void)

  var body: some View {
    TripRowLayout(spacing: Space.xs) {
      VStack(alignment: .leading, spacing: 2) {
        TripRowFigures(trip: trip)
        if let elevation = trip.elevation {
          HStack(spacing: Space.xs) {
            // Only a glance here: its steps are where the chart can be scrubbed.
            ElevationChart(
              elevation: elevation, stopMeters: trip.stopMeters, scrubFraction: .constant(nil),
              isInteractive: false
            ).frame(height: 40)
            ElevationTotals(trip: trip, elevation: elevation, isStacked: true)
              .hwText(.caption).fontWeight(.medium)
          }
          // The climbs' labels stand above the chart.
          .padding(.top, Space.m)
          .padding(.bottom, Space.xs)
        }
      }
      GoButton(action: onGo).scenePadding(.trailing)
      if let substantialRoadNames = trip.substantialStreetNames {
        Text(substantialRoadNames).hwText(.secondary).scenePadding(.trailing)
      }
    }.padding(.bottom, Space.s)
  }
}

/// A trip row's figures beside its button, and a footer across both: the figures sink to the
/// button's bottom when it's taller, so the footer sits snug under each.
struct TripRowLayout: Layout {
  var spacing: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.replacingUnspecifiedDimensions().width
    return CGSize(width: width, height: placements(width: width, subviews: subviews).height)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    for (subview, frame) in zip(
      subviews, placements(width: bounds.width, subviews: subviews).frames)
    {
      subview.place(
        at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
        proposal: ProposedViewSize(frame.size))
    }
  }

  /// Figures, button, then footer if there is one.
  private func placements(width: CGFloat, subviews: Subviews) -> (frames: [CGRect], height: CGFloat)
  {
    let button = subviews[1].sizeThatFits(.unspecified)
    let figuresWidth = max(width - button.width - spacing, 0)
    let figures = subviews[0].sizeThatFits(ProposedViewSize(width: figuresWidth, height: nil))
    let top = max(figures.height, button.height)
    var frames = [
      CGRect(x: 0, y: top - figures.height, width: figuresWidth, height: figures.height),
      CGRect(x: width - button.width, y: 0, width: button.width, height: button.height),
    ]
    var height = top
    if subviews.count > 2 {
      let footer = subviews[2].sizeThatFits(ProposedViewSize(width: width, height: nil))
      frames.append(CGRect(x: 0, y: top + 2, width: width, height: footer.height))
      height = top + 2 + footer.height
    }
    return (frames, height)
  }
}

/// The top of a trip row: how long it takes, then when it arrives.
struct TripRowFigures<Departure: View>: View {
  var trip: Trip
  /// When and where a transit trip sets off, between the two.
  @ViewBuilder var departure: Departure

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      // The badges go under the duration when they won't fit beside it.
      ViewThatFits(in: .horizontal) {
        HStack(spacing: Space.xs) { durationAndBadges }
        VStack(alignment: .leading, spacing: Space.xs) { durationAndBadges }
      }
      departure
      Text(trip.summaryFormatted).hwText(.secondary)
    }
  }
}

extension TripRowFigures {
  @ViewBuilder
  private var durationAndBadges: some View {
    Text(trip.durationFormatted).hwText(.figure)
    if !trip.routePreferences.isEmpty {
      RoutePreferenceBadges(preferences: trip.routePreferences).fixedSize()
    }
  }
}

extension TripRowFigures where Departure == EmptyView {
  init(trip: Trip) {
    self.init(trip: trip) { EmptyView() }
  }
}

/// Says which cycling objectives a route is the best answer to - it may well be the best at several.
struct RoutePreferenceBadges: View {
  var preferences: [BikeRoutePreference]

  var body: some View {
    HStack(spacing: Space.xs) {
      ForEach(preferences, id: \.self) { preference in
        HStack(spacing: 3) {
          Text(preference.emoji)
          Text(preference.label)
        }
        .foregroundStyle(preference.ink).hwText(.label)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(preference.tint, in: Capsule())
      }
    }
  }
}

extension BikeRoutePreference {
  var label: String {
    switch self {
    case .quieter: "Comfier"
    case .faster: "Faster"
    }
  }

  var emoji: String {
    switch self {
    case .quieter: "🦦"
    case .faster: "⚡"
    }
  }

  var tint: Color {
    switch self {
    case .quieter: .hw_teal100
    case .faster: .hw_amber100
    }
  }

  var ink: Color {
    switch self {
    case .quieter: .hw_teal700
    case .faster: .hw_amber700
    }
  }
}

struct TransitPlanItem: View {
  var group: TripGroup
  /// Whichever of the group's departures is picked.
  var trip: Trip
  var onSelect: ((Trip) -> Void)
  /// The rider tapped a leg's pill, or a stop between two.
  var onFocus: ((TripPlan.FocusedStep) -> Void)
  var onShowNavigation: (() -> Void)

  var body: some View {
    VStack(alignment: .leading, spacing: Space.s) {
      HStack(alignment: .top, spacing: Space.xs) {
        TripRowFigures(trip: trip) {
          // Kept current, so "in 3 min" stays true and moves on as departures leave.
          TimelineView(.periodic(from: .now, by: 30)) { context in
            if let departureText = departureText(group: group, trip: trip, now: context.date) {
              Text(departureText).bold()
            }
          }
        }
        Spacer(minLength: 0)
        GoButton(kind: .steps, action: onShowNavigation)
      }
      // Below the button rather than beside it, so they have the row's whole width.
      LegPills(group: group, trip: trip, onFocus: onFocus)
      if group.trips.count > 1 {
        DepartureChips(group: group, selected: trip, onSelect: onSelect)
      }
    }.scenePadding(.trailing).padding(.bottom, Space.s)
  }
}

/// A pill for each leg worth one, in order.
struct LegPills: View {
  var group: TripGroup
  var trip: Trip
  var onFocus: ((TripPlan.FocusedStep) -> Void)

  var body: some View {
    // Room above for the badges hanging off a wrapped row's pills.
    FlowLayout(spacing: Space.s) {
      ForEach(Array(group.listedLegs.enumerated()), id: \.element.legIdx) { listedIdx, listed in
        HStack(spacing: 0) {
          if listedIdx > 0 {
            Group {
              if let stopLegIdx = stopLegIdx(before: listedIdx) {
                Button {
                  onFocus(trip.focusedStop(departingLeg: trip.legs[stopLegIdx]))
                } label: {
                  ViaDot().scaleEffect(0.8)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(trip.stopName(departingLeg: trip.legs[stopLegIdx]))
              } else {
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                  .foregroundStyle(.secondary)
              }
            }
            // Midway between the pills, clear of the badges hanging off the previous one's corner.
            .padding(.leading, 4)
            .padding(.trailing, Space.s + 4)
          }
          Button {
            onFocus(trip.legs[listed.legIdx].focusedStep)
          } label: {
            RoutePill(badge: listed.badge, realTime: trip.legs[listed.legIdx].isRealTime)
          }
          // Its own target, rather than the row's.
          .buttonStyle(.borderless)
        }
      }
    }.padding(.top, 4)
  }

  /// The leg setting off from a stop on the way between the pill at `listedIdx` and the one
  /// before it, if there is one.
  private func stopLegIdx(before listedIdx: Int) -> Int? {
    let listed = group.listedLegs
    let (from, to) = (listed[listedIdx - 1].legIdx, listed[listedIdx].legIdx)
    return trip.stopLegIndices.first { from < $0 && $0 <= to }
  }
}

/// A leg of a trip at a glance: the routes it rides, each in its own colors, then the kind of
/// vehicle - or how long the walker or cyclist takes getting themselves there.
struct RoutePill: View {
  var badge: LegBadge
  /// Whether the leg's times come from live data.
  var realTime = false

  private static let height: CGFloat = 24
  private static let shape = RoundedRectangle(cornerRadius: 6)

  var body: some View {
    pill.overlay(alignment: .topTrailing) {
      if realTime {
        LiveBadge().offset(x: 7, y: -6)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(accessibilityText)
  }

  /// e.g. "🚍 10 / 12", "🚶‍♀️ 4 min"
  private var accessibilityText: String {
    switch badge {
    case .ride(let emoji, let routes):
      "\(emoji) \(routes.map(\.label).joined(separator: " / "))"
    case .selfPowered(let emoji, let minutes):
      "\(emoji) \(minutes) min"
    }
  }

  @ViewBuilder
  private var pill: some View {
    switch badge {
    case .ride(let emoji, let routes):
      HStack(spacing: 0) {
        ForEach(routes.indices, id: \.self) { idx in
          if idx > 0 {
            slash(between: routes[idx - 1], and: routes[idx])
          }
          Text(routes[idx].label)
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(routes[idx].textColor.color)
            .padding(.leading, idx == 0 ? 6 : 3)
            .padding(.trailing, idx == routes.count - 1 ? 6 : 3)
            .frame(maxHeight: .infinity)
            .background(routes[idx].color.color)
        }
        // Behind the vehicle, continuing the route beside it.
        vehicleDisc(emoji).frame(maxHeight: .infinity)
          .background((routes.last?.color ?? .activeRoute).color)
      }
      .frame(height: Self.height)
      .clipShape(Self.shape)
      .overlay(
        Self.shape.strokeBorder((routes.first?.color ?? .activeRoute).color, lineWidth: 1.5))
    case .selfPowered(let emoji, let minutes):
      let colors = Self.selfPoweredColors
      HStack(spacing: 0) {
        Text("\(minutes)").font(.system(size: 13)).foregroundStyle(Color(uiColor: .label))
          .padding(.leading, 6).padding(.trailing, 4)
        vehicleDisc(emoji, fill: colors.disc)
      }
      .frame(height: Self.height)
      .background(colors.pill, in: Self.shape)
    }
  }

  /// The "/" between merged routes, straddling the seam between their colors.
  private func slash(between left: RouteBadge, and right: RouteBadge) -> some View {
    Text("/")
      .font(.system(size: 15))
      .foregroundStyle(left.textColor.color.opacity(0.85))
      .frame(maxHeight: .infinity)
      .background(
        LinearGradient(
          stops: [
            .init(color: left.color.color, location: 0.5),
            .init(color: right.color.color, location: 0.5),
          ], startPoint: .leading, endPoint: .trailing))
  }

  /// Walking and cycling legs: a gray pill, darker where the card behind it is see-through.
  private static var selfPoweredColors: (pill: Color, disc: Color) {
    if #available(iOS 26.0, *) {
      (Color(uiColor: .systemGray3), Color(uiColor: .systemBackground))
    } else {
      (Color(uiColor: .systemGray5), Color(uiColor: .systemBackground))
    }
  }

  /// Like the vehicle markers on the map - a white disc, ringed by the pill's color - but flat.
  private func vehicleDisc(_ emoji: String, fill: Color = .white) -> some View {
    Text(emoji).font(.system(size: 11))
      // The bike sits low in its glyph.
      .offset(y: emoji == TravelMode.bike.emoji ? -1 : 0)
      .frame(width: 18, height: 18)
      .background(fill, in: Circle())
      .padding(.leading, 1).padding(.trailing, 3)
  }
}

/// Marks a leg whose times come from live data, tucked onto its pill's corner.
struct LiveBadge: View {
  var body: some View {
    Image(systemName: "dot.radiowaves.up.forward")
      .font(.system(size: 9.5, weight: .semibold))
      .foregroundStyle(Color.hw_darkGray)
      // The glyph's weight sits in its lower left corner, so centered in a disc it looks low and
      // left.
      .offset(x: 0.5, y: -0.5)
      .frame(width: 14, height: 14)
      .background(.white, in: Circle())
      .overlay(Circle().strokeBorder(.black.opacity(0.35), lineWidth: 1))
  }
}

/// Each departure of a trip, to pick between.
struct DepartureChips: View {
  var group: TripGroup
  var selected: Trip
  var onSelect: ((Trip) -> Void)

  var body: some View {
    // Wrapped rather than scrolled: a scroll view would hide each chip from accessibility inside
    // the row's button.
    FlowLayout(spacing: Space.xs) {
      ForEach(group.trips) { trip in
        let isSelected = trip == selected
        Button(trip.departureTimeFormatted) { onSelect(trip) }
          .hwText(.label)
          // Like the trips' duration labels on the map.
          .foregroundColor(isSelected ? .white : .hw_tripPick)
          .padding(.horizontal, 10).padding(.vertical, 5)
          .background(isSelected ? Color.hw_tripPick : .white, in: Capsule())
          // Its own target, rather than the row's.
          .buttonStyle(.borderless)
          .accessibilityAddTraits(isSelected ? .isSelected : [])
      }
    }.padding(1)
  }
}

/// Lays its subviews out in rows, wrapping to a new row when one fills.
struct FlowLayout: Layout {
  var spacing: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let frames = frames(for: subviews, maxWidth: proposal.width ?? .infinity)
    return CGSize(
      width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    for (subview, frame) in zip(subviews, frames(for: subviews, maxWidth: bounds.width)) {
      subview.place(
        at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
        proposal: ProposedViewSize(frame.size))
    }
  }

  private func frames(for subviews: Subviews, maxWidth: CGFloat) -> [CGRect] {
    var frames: [CGRect] = []
    var origin = CGPoint.zero
    var rowHeight: CGFloat = 0
    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      if origin.x > 0 && origin.x + size.width > maxWidth {
        origin = CGPoint(x: 0, y: origin.y + rowHeight + spacing)
        rowHeight = 0
      }
      frames.append(CGRect(origin: origin, size: size))
      origin.x += size.width + spacing
      rowHeight = max(rowHeight, size.height)
    }
    return frames
  }
}

/// Starts navigation, shows a trip's steps, or ends a drive in the car. At least square, for a
/// bigger target than a button sized to its title.
struct GoButton: View {
  enum Kind {
    case go, steps, endDrive
  }

  var kind = Kind.go
  var action: (() -> Void)
  @ObservedObject private var carPlay = Env.current.carPlay

  private var title: String {
    switch kind {
    case .go: "GO"
    case .steps: "Steps"
    case .endDrive: "End"
    }
  }

  private var tint: Color {
    kind == .endDrive ? .red : .hw_go
  }

  /// Navigation shows in the car, while one is connected.
  private var label: some View {
    HStack(spacing: 6) {
      if carPlay.isConnected, kind != .steps {
        Image.carPlay
      }
      Text(title)
    }
  }

  var body: some View {
    if #available(iOS 26.0, *) {
      // A green glass capsule.
      Button(action: action) {
        label.font(.system(size: 18, weight: .bold)).frame(minWidth: 44, minHeight: 32)
      }
      .buttonStyle(.glassProminent)
      .buttonBorderShape(.capsule)
      .controlSize(.large)
      .tint(tint)
    } else {
      Button(action: action) {
        label.padding(.horizontal, 8).frame(minWidth: 56, minHeight: 56)
      }
      .font(.system(size: 20, weight: .bold))
      .foregroundColor(.white)
      .background(tint)
      .cornerRadius(8)
    }
  }
}

/// e.g. "Departs in 3 & 23 min": the group's next two departures, or how long ago `trip` left
/// once none are ahead.
func departureText(group: TripGroup, trip: Trip, now: Date) -> String? {
  guard let leg = trip.firstTransitLeg else {
    return nil
  }
  let upcoming = group.trips.compactMap { $0.firstTransitLeg?.startTime }
    .filter { $0 >= now }.prefix(2)

  return upcoming.isEmpty
    ? "Departed \(shortDuration(from: leg.startTime, to: now)) ago"
    : "Departs in \(departuresFormatted(Array(upcoming), now: now))"
}

/// "3 & 12 min", saying the unit once when both are in minutes, else e.g. "40 sec & 9 min".
func departuresFormatted(_ departures: [Date], now: Date) -> String {
  let minutes = departures.map { Int($0.timeIntervalSince(now) / 60) }
  if minutes.count == 2, minutes[0] >= 1, minutes[1] < 60 {
    return "\(minutes[0]) & \(minutes[1]) min"
  }
  return departures.map { shortDuration(from: now, to: $0) }.joined(separator: " & ")
}

/// e.g. "3 min", "1 hr 5 min", or "40 sec" under a minute rather than "0 min".
func shortDuration(from: Date, to: Date) -> String {
  let formatter = DateComponentsFormatter()
  formatter.unitsStyle = .short
  formatter.allowedUnits = to.timeIntervalSince(from) < 60 ? [.second] : [.hour, .minute]
  return formatter.string(from: from, to: to) ?? ""
}

#Preview("walking") {
  let tripPlan = FixtureData.walkTripPlan
  return NonTransitPlanItem(trip: tripPlan.selectedTrip!, onGo: {})
}

#Preview("biking, with grades") {
  let tripPlan = FixtureData.bikeGradeTripPlan
  return NonTransitPlanItem(trip: tripPlan.selectedTrip!, onGo: {})
}

#Preview("bicycle") {
  let tripPlan = FixtureData.bikeTripPlan
  return NonTransitPlanItem(trip: tripPlan.selectedTrip!, onGo: {})
}

#Preview("transit") {
  let trip = FixtureData.transitTripPlan.selectedTrip!
  let group = TripGroup.group(FixtureData.transitTrips)[0]
  return TransitPlanItem(group: group, trip: trip, onSelect: { _ in }, onFocus: { _ in }) {
    let _ = print("tapped")
  }
}

extension Image {
  /// A tintable lookalike of the CarPlay logo, which iOS keeps out of the public SF Symbols.
  static let carPlay: Image = {
    let image = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { context in
      UIColor.black.set()
      // A circle, open on the right like a C.
      let outline = UIBezierPath(
        arcCenter: CGPoint(x: 12, y: 12), radius: 10.3, startAngle: .pi / 5,
        endAngle: -.pi / 5, clockwise: true)
      outline.lineWidth = 2.4
      outline.lineCapStyle = .round
      outline.stroke()

      let play = UIBezierPath()
      play.move(to: CGPoint(x: 9.8, y: 8.3))
      play.addLine(to: CGPoint(x: 9.8, y: 15.7))
      play.addLine(to: CGPoint(x: 16, y: 12))
      play.close()
      play.lineJoinStyle = .round
      play.lineWidth = 1.6
      play.fill()
      play.stroke()
    }
    return Image(uiImage: image.withRenderingMode(.alwaysTemplate))
  }()
}
