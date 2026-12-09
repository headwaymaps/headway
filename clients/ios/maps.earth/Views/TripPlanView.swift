//
//  TripPlanner.swift
//  maps.earth
//
//  Created by Michael Kirk on 2/15/24.
//

import CoreLocation
import Foundation
import MapboxDirections
import SwiftUI

/// Picks how to travel from a segmented control.
struct ModePicker: View {
  @Binding var selectedMode: TravelMode
  @Namespace private var thumb

  private let options: [(mode: TravelMode, title: String)] = [
    (.transit, "Transit"),
    (.car, "Drive"),
    (.bike, "Bike"),
    (.walk, "Walk"),
  ]

  var body: some View {
    if #available(iOS 26.0, *) {
      Picker("Travel mode", selection: $selectedMode) {
        ForEach(options, id: \.mode) { option in
          Image(systemName: option.mode.systemImage)
            .font(.title2)
            .accessibilityLabel(option.title)
            .tag(option.mode)
        }
      }
      .pickerStyle(.segmented)
      .controlSize(.extraLarge)
      .frame(height: 52)
    } else {
      ViewThatFits(in: .horizontal) {
        segments(stacked: false)
        segments(stacked: true)
      }
      .padding(2)
      .background(Color.hw_searchFieldBackground, in: RoundedRectangle(cornerRadius: 9))
    }
  }

  private func segments(stacked: Bool) -> some View {
    let layout =
      stacked ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: Space.xs))
    return HStack(spacing: 0) {
      ForEach(options, id: \.mode) { option in
        let isSelected = option.mode == selectedMode
        Button {
          withAnimation(.snappy(duration: 0.25)) { selectedMode = option.mode }
        } label: {
          let label = layout {
            Image(systemName: option.mode.systemImage)
            Text(option.title)
          }
          // Sized as if selected, so the segments don't shift when the selection moves.
          label
            .font(.subheadline.weight(.semibold))
            .hidden()
            .overlay {
              label
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.primary : .hw_fieldLabel)
            }
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, Space.s)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.vertical, 7)
            .background {
              if isSelected {
                RoundedRectangle(cornerRadius: 7)
                  .fill(.white)
                  .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                  .matchedGeometryEffect(id: "thumb", in: thumb)
              }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
      }
    }
    // Every segment as tall as the tallest icon, so the thumb is the same height on each.
    .fixedSize(horizontal: false, vertical: true)
  }
}

/// The trip's stops, from start to end: each a field to pick its place, with a handle to drag it
/// into a new order.
struct StopFieldSet: View {
  @ObservedObject var tripPlan: TripPlan
  @ScaledMetric private var rowHeight: CGFloat = 40
  @Environment(\.displayScale) private var displayScale
  /// Where a stop being searched for will go.
  @State private var insertingAt: Int?
  /// The stop "Add stop" was dragged above, or nil when it's after the last. Stops added there
  /// go above that stop too, so "Add stop" stays where it was put.
  @State private var newStopBefore: TripStop.ID?
  /// The row being dragged by its handle to a new place in the list.
  @State private var reorder: Reorder?
  /// The stop whose place is being searched for anew.
  @State private var changingStop: TripStop.ID?

  private enum Row: Hashable {
    case stop(TripStop.ID)
    /// "Add stop", which can be dragged to where the new stop should go.
    case newStop
    /// The stops between the first and last, folded away.
    case collapsedStops
  }

  private struct Reorder {
    var row: Row
    var from: Int
    var dy: CGFloat
  }

  private let railWidth: CGFloat = 36
  /// Like the route on the map.
  private let railColor = Color.hw_activeRoute

  /// Folding saves room only with two or more stops in between.
  private var isCollapsed: Bool {
    tripPlan.collapsesStops && tripPlan.stops.count >= 4
  }

  private var rows: [Row] {
    let stops = tripPlan.stops
    var rows =
      isCollapsed
      ? [.stop(stops.first!.id), .collapsedStops, .stop(stops.last!.id)]
      : stops.map { Row.stop($0.id) }
    if tripPlan.navigateFrom != nil && tripPlan.navigateTo != nil {
      let slot = newStopBefore.flatMap { rows.firstIndex(of: .stop($0)) }
      rows.insert(.newStop, at: slot ?? rows.count)
    }
    return rows
  }

  /// The stops the rows stand for, in order.
  private func stopIds(_ rows: some Sequence<Row>) -> [TripStop.ID] {
    rows.flatMap { row -> [TripStop.ID] in
      switch row {
      case .stop(let id): [id]
      case .collapsedStops: tripPlan.stops.dropFirst().dropLast().map(\.id)
      case .newStop: []
      }
    }
  }

  var body: some View {
    // Read now: closing the sheet clears it before the picked place arrives.
    let insertingAt = insertingAt
    VStack(spacing: 0) {
      ForEach(Array(rows.enumerated()), id: \.element) { position, row in
        VStack(spacing: 0) {
          if position > 0 {
            // Clear of the rail, so its line runs unbroken from row to row.
            Divider().padding(.leading, railWidth)
          }
          switch row {
          case .stop(let id):
            stopRow(index: tripPlan.stops.firstIndex { $0.id == id }!, position: position)
          case .newStop:
            addStopRow(position: position)
          case .collapsedStops:
            collapsedStopsRow
          }
        }
        .background { rowBackground }
        .reorderable(
          isDragged: reorder?.row == row, offset: reorderOffset(of: position),
          railWidth: railWidth
        )
        .animation(.easeOut(duration: 0.15), value: reorderTarget)
      }
    }
    // One line behind every row, so it has no seams between them.
    .background(alignment: .topLeading) {
      railLine.animation(.easeOut(duration: 0.15), value: reorderTarget)
    }
    .background(Color.hw_contentArea)
    .clipShape(RoundedRectangle(cornerRadius: Color.hw_contentAreaCornerRadius))
    .sheet(isPresented: isSearchingForNewStop) {
      PlaceSearchSheet(title: "Add a Stop", placeholder: "Stop", isPresented: isSearchingForNewStop)
      {
        place in
        guard let insertingAt else { return }
        withAnimation(.easeOut(duration: 0.15)) {
          tripPlan.insertStop(place, at: insertingAt)
        }
      }
    }
  }

  private var isSearchingForNewStop: Binding<Bool> {
    Binding {
      insertingAt != nil
    } set: { isPresented in
      if !isPresented {
        insertingAt = nil
      }
    }
  }

  private func stopRow(index: Int, position: Int) -> some View {
    let stop = tripPlan.stops[index]
    let canRemove = tripPlan.stops.count > 2
    return HStack(spacing: 0) {
      // A tap on the marker shows the stop on the map; anywhere else changes it.
      holdToReorder(
        .stop(stop.id), from: position,
        onTap: { x in
          guard x < railWidth else {
            changingStop = stop.id
            return
          }
          guard let place = stop.place else { return }
          tripPlan.focusedStep = TripPlan.FocusedStep(
            location: place.location, label: .text(place.name))
        }
      ) {
        HStack(spacing: 0) {
          railMarker(.stop(stop.id)) {
            StopDot(index: index, count: tripPlan.stops.count, isSet: stop.place != nil)
          }
          PlaceField(
            label: label(index), place: place(of: stop),
            searchIsPresented: isChanging(stop)
          )
          .accessibilityIdentifier("stop")
        }
      }
      Button {
        remove(stop)
      } label: {
        Image(systemName: "xmark.circle")
          .font(.body.weight(.light))
          .foregroundStyle(Color.hw_fieldLabel)
          .frame(width: 36)
          .frame(maxHeight: .infinity)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .opacity(canRemove ? 1 : 0)
      .disabled(!canRemove)
      .accessibilityLabel("Remove stop")
    }
    .padding(.trailing, Space.xs)
    .background { rowBackground }
    .frame(height: rowHeight)
  }

  private func isChanging(_ stop: TripStop) -> Binding<Bool> {
    Binding(
      get: { changingStop == stop.id },
      set: { changingStop = $0 ? stop.id : nil })
  }

  /// The rail beside the rows: a line from the first stop's marker to the last's, as they'd sit
  /// if a row being dragged were dropped now.
  private var railLine: some View {
    // Each row below a divider, a pixel high.
    let center = { (position: Int) in
      CGFloat(position) * (rowHeight + 1 / displayScale) + rowHeight / 2
    }
    let centers = rows.indices.filter { rows[$0] != .newStop }.map { position in
      if let reorder, let target = reorderTarget, position == reorder.from {
        return center(target)
      }
      return center(position) + reorderOffset(of: position)
    }
    let (top, bottom) = (centers.min()!, centers.max()!)
    return Rectangle().fill(railColor)
      .frame(width: 4, height: bottom - top)
      .frame(width: railWidth)
      .offset(y: top)
  }

  /// A row's background, leaving the rail beside it to show through, even while it's lifted.
  @ViewBuilder
  private var rowBackground: some View {
    if #available(iOS 26.0, *) {
      // The see-through content area is behind every row already.
      Color.clear
    } else {
      Color.white.padding(.leading, railWidth)
    }
  }

  /// Holding a row lifts it, to drag it elsewhere. A quick drag scrolls instead, which is what's
  /// more often meant. `onTap` gets how far in from the row's leading edge it landed.
  private func holdToReorder<Content: View>(
    _ row: Row, from position: Int, onTap: @escaping (CGFloat) -> Void,
    @ViewBuilder content: () -> Content
  ) -> some View {
    content()
      .overlay(
        HoldToDrag(
          onTap: onTap,
          onLift: {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            withAnimation(.easeOut(duration: 0.15)) {
              reorder = Reorder(row: row, from: position, dy: 0)
            }
          },
          onDrag: { reorder?.dy = $0 },
          onDrop: drop)
      )
  }

  /// What sits on the rail at the head of a row.
  private func railMarker<Marker: View>(_ row: Row, @ViewBuilder marker: () -> Marker)
    -> some View
  {
    marker()
      .frame(width: railWidth)
      .frame(maxHeight: .infinity)
      .accessibilityLabel("Reorder")
      .accessibilityIdentifier(row == .newStop ? "reorder-new-stop" : "reorder-stop")
  }

  private var collapsedStopsRow: some View {
    Button {
      withAnimation(.easeOut(duration: 0.15)) { tripPlan.collapsesStops = false }
    } label: {
      HStack(spacing: 0) {
        Image(systemName: "chevron.right.circle.fill")
          .font(.body)
          .foregroundStyle(Color.hw_fieldLabel)
          .background(Circle().fill(Color.white))
          .frame(width: railWidth)
        Text("\(tripPlan.stops.count - 2) more stops").foregroundColor(.black)
          .padding(.leading, Space.xs)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(height: rowHeight)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  private func addStopRow(position: Int) -> some View {
    HStack(spacing: 0) {
      holdToReorder(
        .newStop, from: position,
        onTap: { _ in insertingAt = stopIds(rows[..<position]).count }
      ) {
        HStack(spacing: 0) {
          railMarker(.newStop) {
            Image(systemName: "plus.circle.fill")
              .font(.body)
              .foregroundStyle(Color.hw_fieldLabel)
              .background(Circle().fill(Color.white))
          }
          Button {
            insertingAt = stopIds(rows[..<position]).count
          } label: {
            Text("Add stop").foregroundColor(.black)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.leading, Space.xs)
              .frame(maxHeight: .infinity)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
      }
    }
    .padding(.trailing, Space.xs)
    .frame(height: rowHeight)
    .background { rowBackground }
  }

  // MARK: Reordering

  /// Where the dragged row would land if let go now.
  private var reorderTarget: Int? {
    guard let reorder else { return nil }
    let moved = reorder.from + Int((reorder.dy / rowHeight).rounded())
    return min(max(moved, 0), rows.count - 1)
  }

  /// The dragged row follows the finger; the others make room where it would land.
  private func reorderOffset(of position: Int) -> CGFloat {
    guard let reorder, let target = reorderTarget else { return 0 }
    let from = reorder.from
    if position == from { return reorder.dy }
    if from < position && position <= target { return -rowHeight }
    if target <= position && position < from { return rowHeight }
    return 0
  }

  private func drop() {
    guard let reorder, let target = reorderTarget else { return }
    var newRows = rows
    newRows.move(fromOffsets: [reorder.from], toOffset: target > reorder.from ? target + 1 : target)
    let newStopIds = stopIds(newRows)
    withAnimation(.easeOut(duration: 0.15)) {
      self.reorder = nil
      // "Add stop" is only listed once both ends are set.
      if let slot = newRows.firstIndex(of: .newStop) {
        newStopBefore = stopIds(newRows[slot...]).first
      }
      if case .stop(let id) = reorder.row {
        let from = tripPlan.stops.firstIndex { $0.id == id }!
        let to = newStopIds.firstIndex(of: id)!
        if from != to {
          tripPlan.moveStops(fromOffsets: [from], toOffset: to > from ? to + 1 : to)
        }
      }
    }
  }

  private func remove(_ stop: TripStop) {
    withAnimation(.snappy) {
      tripPlan.removeStop(id: stop.id)
    }
  }

  private func label(_ index: Int) -> String? {
    if index == 0 { return "From" }
    if index == tripPlan.stops.count - 1 { return "To" }
    return nil
  }

  private func place(of stop: TripStop) -> Binding<Place?> {
    Binding(
      get: { stop.place },
      set: { tripPlan.setPlace($0, of: stop.id) })
  }
}

/// A tap, or a hold that then drags. UIKit's long press leaves a quick drag to the scroll view
/// around it, where a SwiftUI gesture takes it.
private struct HoldToDrag: UIViewRepresentable {
  var onTap: (CGFloat) -> Void
  var onLift: () -> Void
  /// How far the finger has moved down since the hold began.
  var onDrag: (CGFloat) -> Void
  var onDrop: () -> Void

  func makeUIView(context: Context) -> UIView {
    let view = UIView()
    let hold = UILongPressGestureRecognizer(
      target: context.coordinator, action: #selector(Coordinator.held))
    hold.minimumPressDuration = 0.3
    view.addGestureRecognizer(hold)
    view.addGestureRecognizer(
      UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped)))
    return view
  }

  func updateUIView(_ view: UIView, context: Context) {
    context.coordinator.parent = self
  }

  func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

  final class Coordinator: NSObject {
    var parent: HoldToDrag
    private var startY: CGFloat = 0

    init(parent: HoldToDrag) { self.parent = parent }

    @objc func tapped(_ tap: UITapGestureRecognizer) { parent.onTap(tap.location(in: tap.view).x) }

    @objc func held(_ hold: UILongPressGestureRecognizer) {
      // In the window's space, which doesn't move with the row.
      let y = hold.location(in: nil).y
      switch hold.state {
      case .began:
        startY = y
        parent.onLift()
      case .changed: parent.onDrag(y - startY)
      default: parent.onDrop()
      }
    }
  }
}

extension View {
  /// A row of the stop list, lifted while dragged and moved to make room for one that is.
  fileprivate func reorderable(isDragged: Bool, offset: CGFloat, railWidth: CGFloat) -> some View {
    self
      .background {
        if #available(iOS 26.0, *) {
          if isDragged {
            Rectangle().fill(.regularMaterial).padding(.leading, railWidth)
          }
        }
      }
      .shadow(color: .black.opacity(isDragged ? 0.2 : 0), radius: 4, y: 2)
      .offset(y: offset)
      .zIndex(isDragged ? 1 : 0)
  }
}

struct TransitFilters: View {
  @State var showTimePicker: Bool = false
  @Binding var tripDate: TripDateMode
  @Binding var transitWithBike: Bool

  var body: some View {
    HStack(spacing: 16) {
      Button(action: { showTimePicker = true }) {
        switch tripDate {
        case .departNow:
          Text("Leave now")
        case .departAt(let date):
          Text("Leave at \(formatRelativeDate(date))")
        case .arriveBy(let date):
          Text("Arrive by \(formatRelativeDate(date))")
        }
        Image(systemName: "chevron.down").imageScale(.small)
          .padding(.top, 3)
      }
      .foregroundColor(.black)
      .padding(.horizontal, 8)
      .padding(.vertical, 4)
      .roundedBorder(.black, cornerRadius: 8)
      .sheet(isPresented: $showTimePicker) {
        SheetContentsWithoutTitle(currentDetent: .constant(.medium)) {
          VStack {
            TripDatePicker(mode: $tripDate)
            HStack(spacing: 60) {
              Button(
                "Cancel",
                action: {
                  // maybe we should restore to previous value rather than always reset to now
                  tripDate = .departNow
                  showTimePicker = false
                }
              ).foregroundColor(.black)
              Button("Done", action: { showTimePicker = false })
            }.font(.title3)
          }.padding()
        }
      }

      LabeledCheckbox(isChecked: $transitWithBike) {
        HStack(spacing: 2) {
          Text("🚲").padding(.top, -6)  // bike baseline is super low for some reason
          Text("Bring a bike")
        }
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 4)
      .roundedBorder(.black, cornerRadius: 8)
    }
  }
}

/// Shown in place of trips when transit directions aren't available for the trip's area.
struct TransitUnsupportedView: View {
  @ObservedObject var tripPlan: TripPlan
  var error: TripPlanError

  /// The area people would want transit added for: an end of the trip that has none.
  var area: String? {
    error.uncoveredPlaces.lazy.compactMap { end in
      switch end {
      case .from: tripPlan.navigateFrom?.area
      case .to: tripPlan.navigateTo?.area
      }
    }.first
  }

  var notifyURL: URL {
    let subject = area.map { "Transit directions in \($0)" } ?? "Transit directions in my area"
    var components = URLComponents(string: "mailto:info@maps.earth")!
    components.queryItems = [URLQueryItem(name: "subject", value: subject)]
    return components.url!
  }

  var body: some View {
    VStack(spacing: Space.s) {
      Image(systemName: "tram.fill")
        .font(.system(size: 36))
        .foregroundStyle(.secondary)
      Text("No transit directions here yet").font(.headline)
      if !error.transitAreas.isEmpty {
        let areas = ListFormatter.localizedString(byJoining: error.transitAreas.map(\.name))
        Text("Transit directions are currently available in \(areas).")
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }

      Divider().padding(.vertical, Space.s)

      Text(
        area.map { "Want transit directions in \($0)?" } ?? "Want transit directions in your area?"
      )
      Link(destination: notifyURL) {
        Label("Let us know", systemImage: "envelope.fill")
      }
      .buttonStyle(.borderedProminent)
      .buttonBorderShape(.capsule)
    }
    .multilineTextAlignment(.center)
    .frame(maxWidth: .infinity)
    .padding(.top, Space.m)
  }
}

@MainActor let searcher = TripSearchManager()

struct TripPlanView: View {
  @ObservedObject var tripPlan: TripPlan

  @State var tripDate: TripDateMode = .departNow
  @EnvironmentObject var preferences: Preferences
  var didCompleteTrip: () -> Void
  /// Lays the trips out side by side, for a sheet with room for one.
  var showsTripsAsCarousel = false

  var body: some View {
    let showRouteSheet = Binding(
      get: {
        if case .success(_) = $tripPlan.selectedRoute.wrappedValue {
          return true
        } else {
          return false
        }
      },
      set: { newValue in
        print("new value for showRouteSheet: \(newValue)")
      }
    )

    return VStack(alignment: .leading) {
      ModePicker(selectedMode: $tripPlan.mode).onChange(of: tripPlan.mode) { newValue in
        // clear trips for previous mode
        tripPlan.selectedTrip = nil
        tripPlan.trips = .success([])
        Task { await preferences.setPreferredTravelMode(newValue) }
      }

      StopFieldSet(tripPlan: tripPlan)

      if tripPlan.mode == .transit {
        TransitFilters(tripDate: $tripDate, transitWithBike: $tripPlan.transitWithBike)
      }

      if tripPlan.isLoadingTrips {
        ProgressView().frame(maxWidth: .infinity).padding(.top, 24)
      } else {
        tripResults
      }
    }
    .frame(maxHeight: .infinity, alignment: .top)
    .onAppear {
      // don't blow away mocked values in Preview
      if !Env.current.isMock {
        queryIfReady()
      }
    }.onChange(of: tripPlan.stops.map(\.place)) { _ in
      queryIfReady()
    }.onChange(of: tripDate) { newValue in
      queryIfReady()
    }.onChange(of: tripPlan.mode) { newValue in
      queryIfReady()
    }.onChange(of: tripPlan.transitWithBike) { newValue in
      queryIfReady()
    }.onDisappear {
      self.tripPlan.selectedTrip = nil
    }.fullScreenCover(isPresented: showRouteSheet, onDismiss: { tripPlan.selectedRoute = nil }) {
      if case .success(let route) = self.tripPlan.selectedRoute {
        MENavigationView(
          route: route,
          travelMode: tripPlan.mode,
          measurementSystem: searcher.measurementSystem,
          stopNavigation: { didComplete in
            tripPlan.selectedRoute = nil
            if didComplete {
              self.tripPlan.clear()
              self.didCompleteTrip()
            }
          }
        )
      } else {
        let _ = assertionFailure("showing route sheet without a successful route.")
      }
    }
  }

  @ViewBuilder
  private var tripResults: some View {
    switch tripPlan.trips {
    case .failure(let error):
      switch error {
      case let tripPlanError as TripPlanError
      where tripPlanError.errorCode == .transitUnsupportedArea:
        TransitUnsupportedView(tripPlan: tripPlan, error: tripPlanError)
      case let tripPlanError as TripPlanError:
        Text(tripPlanError.localizedDescription)
      case let decodingError as DecodingError:
        let _ = print("Decoding error while fetching trip plan: \(decodingError)")
        Text("Unable to get directions - there was a problem with the servers response.")
      default:
        Text("Unable to get directions — \(error.localizedDescription)")
      }
    case .success(let trips):
      TripList(tripPlan: tripPlan, trips: .constant(trips), isCarousel: showsTripsAsCarousel)
    }
  }

  func queryIfReady() {
    guard let from = tripPlan.navigateFrom else {
      return
    }
    guard let to = tripPlan.navigateTo else {
      return
    }

    // TODO: track request_id, discard stale results
    let keepsMapView = tripPlan.takeKeepsMapView()
    tripPlan.pendingTripQueries += 1
    Task {
      defer { tripPlan.pendingTripQueries -= 1 }
      do {
        let trips = try await searcher.query(
          from: from, vias: tripPlan.vias, to: to, mode: tripPlan.mode,
          tripDate: tripDate,
          transitWithBike: tripPlan.bringsBike)

        await MainActor.run {
          self.tripPlan.trips = trips.mapError { $0 as any Error }
          if case .success(let trips) = trips {
            self.tripPlan.tripKeepingMapView = keepsMapView ? trips.first : nil
            self.tripPlan.selectedTrip = trips.first
          }
        }
      } catch {
        await MainActor.run {
          print("error in query: \(error)")
          self.tripPlan.trips = .failure(error)
          self.tripPlan.selectedTrip = nil
        }
      }
    }
  }
}

typealias QueryID = UInt64
@MainActor
final class TripSearchManager {

  var tripPlanClient: TripPlanClient {
    Env.current.tripPlanClient
  }

  var measurementSystem: MapboxDirections.MeasurementSystem {
    // This matches the logic in MapboxDirections.DirectionsOptions.distanceMeasurementSystem
    if Locale.autoupdatingCurrent.measurementSystem == .metric {
      .metric
    } else {
      .imperial
    }
  }

  var mostRecentlyCompletedQuery: (id: QueryID, trips: [Trip])? = nil
  var nextQueryID: QueryID = 1

  func query(
    from: Place, vias: [Place], to: Place, mode: TravelMode, tripDate: TripDateMode,
    transitWithBike: Bool
  ) async throws
    -> Result<[Trip], TripPlanError>
  {
    var modes = [mode]
    if transitWithBike {
      modes.append(.bike)
    }
    let queryID = nextQueryID
    nextQueryID += 1
    let result = try await tripPlanClient.query(
      from: from, vias: vias, to: to, modes: modes, measurementSystem: measurementSystem,
      tripDate: tripDate)

    guard case .success(let trips) = result else {
      return result
    }

    guard mostRecentlyCompletedQuery?.id ?? 0 < queryID else {
      // slower request just now finished, return more recent results instead
      print("slower request just now finished, return more recent results instead")
      return .success(mostRecentlyCompletedQuery!.trips)
    }

    guard [TravelMode.bike, TravelMode.walk].contains(mode) else {
      return result
    }

    let client = tripPlanClient
    let withElevation = await withTaskGroup(of: (Int, ElevationProfile?).self) { group in
      // OTP sends a leg's elevation along with it; the rest are looked up.
      for (idx, trip) in trips.enumerated() where trip.elevation == nil {
        let polyline = trip.raw.legs[0].geometry
        group.addTask {
          (idx, try? await client.elevation(polyline: polyline).get())
        }
      }

      var trips = trips
      for await (idx, elevation) in group {
        guard let elevation else { continue }
        trips[idx].setElevationProfile(elevation)
      }
      return trips
    }

    self.mostRecentlyCompletedQuery = (id: queryID, trips: withElevation)
    return .success(withElevation)
  }
}

struct TripPlanSheetContents: View {
  @ObservedObject var tripPlan: TripPlan
  var didCompleteTrip: () -> Void
  @State private var detent: PresentationDetent = Self.tripsDetent
  /// Where the trip carousel ends, from the top of the scrolling content, once measured.
  @State private var carouselBottom: CGFloat?
  /// How far the content is inset under the sheet's header, once measured. Readings of none are
  /// passed over: the sheet reports them at some heights, which would undo the height it's
  /// measured for.
  @State private var headerHeight: CGFloat?

  static let contentSpace = "tripPlanContent"

  /// Just tall enough for the trips. One detent whose height follows them, as swapping in a new
  /// detent for each height drops the sheet to its smallest on the way.
  private static let tripsDetent = PresentationDetent.custom(TripsDetent.self)

  private var tripsHeight: CGFloat? {
    guard let carouselBottom, let headerHeight, !hasNoTrips else {
      return nil
    }
    return (headerHeight + carouselBottom).rounded()
  }

  /// Done looking, with nothing to show: the last trips' height no longer fits.
  private var hasNoTrips: Bool {
    guard !tripPlan.isLoadingTrips else {
      return false
    }
    return switch tripPlan.trips {
    case .success(let trips): trips.isEmpty
    case .failure: true
    }
  }

  var body: some View {
    SheetContents(
      title: "Directions", onClose: { tripPlan.clear() },
      middleDetent: Self.tripsDetent, currentDetent: $detent
    ) {
      ScrollView {
        TripPlanView(
          tripPlan: tripPlan, didCompleteTrip: didCompleteTrip,
          showsTripsAsCarousel: detent != .large
        )
        .padding(.horizontal, 16)
        .coordinateSpace(name: Self.contentSpace)
        .environment(\.reportCarouselBottom) { carouselBottom = $0 }
        // Back down to the carousel, showing the picked trip over the map.
        .environment(\.didPickTripFromList) {
          if detent == .large {
            detent = Self.tripsDetent
          }
        }
      }
      .measuringHeaderHeight($headerHeight)
    }
    .background(TripsDetent.Updater(height: tripsHeight))
    .sheet(item: $tripPlan.stopCandidate) { place in
      StopCandidateSheet(place: place, tripPlan: tripPlan)
    }
    // Pulled to full height, the sheet is short of room for the trips.
    .onChange(of: detent) { detent in
      if detent == .large {
        withAnimation(.easeOut(duration: 0.15)) { tripPlan.collapsesStops = true }
      }
    }
    .onChange(of: tripPlan.isShowingSteps) { isShowingSteps in
      if isShowingSteps && detent == .large {
        detent = Self.tripsDetent
      }
    }
    // The map moves to show a tapped step, which is no use behind a full-height sheet.
    .onChange(of: tripPlan.focusedStep) { focusedStep in
      if focusedStep != nil && detent == .large {
        detent = Self.tripsDetent
      }
    }
  }
}

/// As tall as the trips need, or medium until they're measured.
private struct TripsDetent: CustomPresentationDetent {
  /// Set by `Updater`: the sheet asks for a detent's height without the view's state at hand.
  nonisolated(unsafe) private static var measuredHeight: CGFloat?

  static func height(in context: Context) -> CGFloat? {
    measuredHeight ?? context.maxDetentValue / 2
  }

  /// Resizes the sheet it's in to `height`, which the sheet otherwise wouldn't notice.
  struct Updater: UIViewRepresentable {
    let height: CGFloat?

    /// The height the sheet was last told of.
    final class Coordinator {
      var appliedHeight: CGFloat??
    }

    func makeCoordinator() -> Coordinator {
      Coordinator()
    }

    func makeUIView(context: Context) -> UIView {
      UIView()
    }

    func updateUIView(_ view: UIView, context: Context) {
      let coordinator = context.coordinator
      guard coordinator.appliedHeight != .some(height) else {
        return
      }
      // Once the view is in the sheet, on first appearance.
      DispatchQueue.main.async {
        guard let sheet = view.sheetPresentationController else {
          return
        }
        // The sheet adds room for the home indicator below a detent, which the trips don't need
        // all of.
        let homeIndicatorRoom = (view.window?.safeAreaInsets.bottom ?? 0) - Space.l
        TripsDetent.measuredHeight = height.map { $0 - max(homeIndicatorRoom, 0) }
        coordinator.appliedHeight = .some(height)
        sheet.animateChanges { sheet.invalidateDetents() }
      }
    }
  }
}

extension UIView {
  /// The sheet this view is presented in, if any.
  fileprivate var sheetPresentationController: UISheetPresentationController? {
    var responder: UIResponder? = self
    while let next = responder?.next {
      if let controller = next as? UIViewController, controller.presentingViewController != nil {
        return controller.sheetPresentationController
      }
      responder = next
    }
    return nil
  }
}

extension View {
  /// How far the scroll view's content is inset under the sheet's glass header. Unmeasured
  /// without one.
  @ViewBuilder
  fileprivate func measuringHeaderHeight(_ height: Binding<CGFloat?>) -> some View {
    if #available(iOS 26.0, *) {
      self.onScrollGeometryChange(for: CGFloat.self) {
        $0.contentInsets.top
      } action: { _, inset in
        if inset > 0 {
          height.wrappedValue = inset
        }
      }
    } else {
      self
    }
  }

}

#Preview("Walk Trips") {
  let tripPlan = FixtureData.walkTripPlan
  return Text("").sheet(isPresented: .constant(true)) {
    TripPlanSheetContents(tripPlan: tripPlan, didCompleteTrip: {})
  }
  .environmentObject(Preferences.forTesting())
}

#Preview("Transit Trips") {
  let tripPlan = FixtureData.transitTripPlan
  return Text("").sheet(isPresented: .constant(true)) {
    TripPlanSheetContents(tripPlan: tripPlan, didCompleteTrip: {})
  }
  .environmentObject(Preferences.forTesting())
}

#Preview("TripPlan error") {
  Env.current = Env(offlineWithMockData: ())
  let tripPlan = FixtureData.tripPlan
  tripPlan.trips = .failure(FixtureData.bikeTripError)
  return Text("").sheet(isPresented: .constant(true)) {
    TripPlanSheetContents(tripPlan: tripPlan, didCompleteTrip: {})
  }
  .environmentObject(Preferences.forTesting())
}

#Preview("Transit unsupported") {
  Env.current = Env(offlineWithMockData: ())
  let tripPlan = FixtureData.tripPlan
  tripPlan.mode = .transit
  tripPlan.trips = .failure(FixtureData.transitUnsupportedError)
  return Text("").sheet(isPresented: .constant(true)) {
    TripPlanSheetContents(tripPlan: tripPlan, didCompleteTrip: {})
  }
  .environmentObject(Preferences.forTesting())
}

#Preview("Steps") {
  let tripPlan = FixtureData.tripPlan
  tripPlan.isShowingSteps = true
  return Text("").sheet(isPresented: .constant(true)) {
    TripPlanSheetContents(tripPlan: tripPlan, didCompleteTrip: {})
  }
  .environmentObject(Preferences.forTesting())
}

#Preview("Only 'to' selected") {
  let tripPlan = TripPlan(to: FixtureData.places[.zeitgeist])
  Text("").sheet(isPresented: .constant(true)) {
    TripPlanSheetContents(tripPlan: tripPlan, didCompleteTrip: {})
  }
  .environmentObject(Preferences.forTesting())
}

#Preview("Only 'from' selected") {
  let tripPlan = TripPlan(from: FixtureData.places[.dubsea])
  Text("").sheet(isPresented: .constant(true)) {
    TripPlanSheetContents(tripPlan: tripPlan, didCompleteTrip: {})
  }
  .environmentObject(Preferences.forTesting())
}

/// A stop's place on the rail beside the trip's fields, drawn like its marker on the map.
struct StopDot: View {
  var index: Int
  var count: Int
  /// Whether the stop has a place yet.
  var isSet: Bool

  var body: some View {
    Group {
      if !isSet {
        Circle().strokeBorder(Color.hw_fieldLabel, lineWidth: 2)
          .background(Circle().fill(Color.white))
      } else if index == 0 {
        Circle().strokeBorder(.black, lineWidth: 3)
          .background(Circle().fill(.white))
      } else if index == count - 1 {
        Image(uiImage: .mapPin).resizable().scaledToFit()
          .frame(height: 50)
          // Its head where the line ends, as the other dots sit, rather than its whole height.
          .offset(y: 8)
      } else {
        ViaDot()
      }
    }
    .frame(width: ViaDot.size)
    .frame(height: ViaDot.size)
  }
}
