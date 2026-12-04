import CoreLocation
import MapLibre
import SwiftUI
import Turf

/// Where a trip's label goes on the map.
struct TripLabelPlacement {
  let point: CLLocationCoordinate2D
  /// Which way the label sits from its point, clockwise from north.
  let bearing: CLLocationDirection

  /// One point per group of departures, which share a line.
  static func placements(for trips: [Trip]) -> [UUID: TripLabelPlacement] {
    let groups = TripGroup.group(trips)
    let lines = groups.map(\.first)
    var placed: [CLLocationCoordinate2D] = []
    var placements: [UUID: TripLabelPlacement] = [:]
    for (idx, group) in groups.enumerated() {
      var others = lines
      others.remove(at: idx)
      guard let placement = TripLabelPlacement(trip: lines[idx], others: others, placed: placed)
      else {
        continue
      }
      placed.append(placement.point)
      for trip in group.trips {
        placements[trip.id] = placement
      }
    }
    return placements
  }

  /// Where to label the trip on the map: towards its middle, clear of the other trips' lines and
  /// of the labels already placed, leaning off the line to whichever side is emptiest.
  /// None for a trip that goes nowhere, with no line to label.
  private init?(trip: Trip, others: [Trip], placed: [CLLocationCoordinate2D]) {
    struct Sample {
      let point: CLLocationCoordinate2D
      let fraction: Double
      let separation: Double
      let isClearOfLabels: Bool
    }
    let line = trip.geometry
    guard let meters = line.distance(), meters > 0 else {
      return nil
    }
    let otherLines = others.map(\.geometry)
    let lineClearance = max(25, meters * 0.02)
    let labelClearance = meters * 0.1
    let sampleCount = 40
    let samples = (0..<sampleCount).map { idx in
      // Off the ends, where the trips meet and the pins stand.
      let fraction = 0.1 + 0.8 * (Double(idx) + 0.5) / Double(sampleCount)
      let point = line.coordinateFromStart(distance: fraction * meters) ?? line.coordinates[0]
      let separation =
        otherLines.compactMap { $0.closestCoordinate(to: point)?.coordinate.distance(to: point) }
        .min() ?? .infinity
      return Sample(
        point: point, fraction: fraction, separation: separation,
        isClearOfLabels: placed.allSatisfy { $0.distance(to: point) > labelClearance })
    }
    let unlabeled = samples.filter(\.isClearOfLabels)
    let candidates = unlabeled.isEmpty ? samples : unlabeled
    let clear = candidates.filter { $0.separation > lineClearance }
    let best =
      clear.min { abs($0.fraction - 0.5) < abs($1.fraction - 0.5) }
      ?? candidates.max { $0.separation < $1.separation }!
    point = best.point
    bearing = Self.clearestDiagonal(
      from: best.point, lines: [line] + otherLines, labels: placed, within: labelClearance)
  }

  /// Of the four diagonals from `point`, the one least crowded by lines and labels nearby,
  /// preferring above the line to below it.
  private static func clearestDiagonal(
    from point: CLLocationCoordinate2D, lines: [LineString], labels: [CLLocationCoordinate2D],
    within radius: Double
  ) -> CLLocationDirection {
    let linePoints = lines.flatMap { line in
      stride(from: 0, through: line.distance() ?? 0, by: radius / 8).compactMap {
        line.coordinateFromStart(distance: $0)
      }
    }
    let crowding = { (bearing: CLLocationDirection) -> Double in
      let weighed = { (obstacle: CLLocationCoordinate2D, weight: Double) -> Double in
        let distance = point.distance(to: obstacle)
        guard distance > radius * 0.05, distance < radius,
          abs(Self.angle(from: point.direction(to: obstacle), to: bearing)) < 45
        else { return 0 }
        return weight * (1 - distance / radius)
      }
      return linePoints.reduce(0) { $0 + weighed($1, 1) } + labels.reduce(0) { $0 + weighed($1, 4) }
    }
    let northEast: CLLocationDirection = 45
    return [northEast, 315, 135, 225].min { crowding($0) < crowding($1) } ?? northEast
  }

  /// The signed difference between two bearings, from -180 to 180.
  private static func angle(from a: CLLocationDirection, to b: CLLocationDirection) -> Double {
    (b - a + 540).truncatingRemainder(dividingBy: 360) - 180
  }
}

extension Trip {
  /// The whole route, from start to end.
  var geometry: LineString {
    LineString(legs.flatMap(\.geometry.coordinates))
  }
}

/// How long a trip on the map takes, on its line.
class TripDurationAnnotation: MLNPointAnnotation {
  let trip: Trip
  let isSelected: Bool
  /// Which way the label sits from its point on the line, clockwise from north.
  let bearing: CLLocationDirection

  init(trip: Trip, isSelected: Bool, placement: TripLabelPlacement) {
    self.trip = trip
    self.isSelected = isSelected
    self.bearing = placement.bearing
    super.init()
    self.coordinate = placement.point
    // VoiceOver reads this.
    self.title = trip.durationFormatted
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }
}

/// Hosts `TripDurationCallout`, its tail on the trip's line.
class TripDurationView: MLNAnnotationView {
  init(duration: String, isSelected: Bool, tail: CalloutTail) {
    super.init(reuseIdentifier: nil)
    let host = UIHostingController(
      rootView: TripDurationCallout(duration: duration, isSelected: isSelected, tail: tail))
    host.sizingOptions = .intrinsicContentSize
    host.view.backgroundColor = .clear
    let size = host.view.intrinsicContentSize
    self.frame = CGRect(origin: .zero, size: size)
    host.view.frame = self.bounds
    addSubview(host.view)
    self.centerOffset = CGVector(
      dx: tail.isLeading ? size.width / 2 : -size.width / 2,
      dy: tail.isBottom ? -size.height / 2 : size.height / 2)
    // Over the alternates' labels where they overlap.
    self.layer.zPosition = isSelected ? 1 : 0
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }
}

/// e.g. "11 min", beside the trip's line: blue for the selected trip, white for the others.
struct TripDurationCallout: View {
  let duration: String
  let isSelected: Bool
  let tail: CalloutTail
  /// A shade under the route line, to read as its label rather than part of it.
  private static let blue = Color.hw_activeRoute.darkened(by: 0.15)

  var body: some View {
    Text(duration)
      .font(.system(size: 14, weight: .semibold))
      .foregroundStyle(isSelected ? .white : Self.blue)
      .fixedSize()
      .padding(.horizontal, 9).padding(.vertical, 4)
      .padding(tail.isLeading ? .leading : .trailing, TailedBubble.tailSize)
      .padding(tail.isBottom ? .bottom : .top, TailedBubble.tailSize)
      .background(TailedBubble(tail: tail).fill(isSelected ? Self.blue : .white))
      .compositingGroup()
      .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
  }
}

/// The corner of a label its tail comes out of, pointing back at what it labels.
enum CalloutTail {
  case bottomLeading, bottomTrailing, topLeading, topTrailing

  /// For a label sitting `labelAngle` degrees clockwise from straight up on screen.
  init(labelAngle: Double) {
    switch (labelAngle.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(
      dividingBy: 360)
    {
    case ..<90: self = .bottomLeading
    case ..<180: self = .topLeading
    case ..<270: self = .topTrailing
    default: self = .bottomTrailing
    }
  }

  var isLeading: Bool { self == .bottomLeading || self == .topLeading }
  var isBottom: Bool { self == .bottomLeading || self == .bottomTrailing }
}

/// A rounded box with a tail out of one corner, its tip at that corner of the frame.
private struct TailedBubble: Shape {
  static let tailSize: CGFloat = 7
  let tail: CalloutTail

  func path(in rect: CGRect) -> Path {
    // Drawn with the tail at the bottom leading corner, then mirrored into place.
    let size = Self.tailSize
    let (left, right, top, bottom) = (size, rect.width, 0.0, rect.height - size)
    let radius: CGFloat = 8
    let outline = Path { path in
      path.move(to: CGPoint(x: left + radius, y: top))
      path.addArc(
        tangent1End: CGPoint(x: right, y: top), tangent2End: CGPoint(x: right, y: bottom),
        radius: radius)
      path.addArc(
        tangent1End: CGPoint(x: right, y: bottom), tangent2End: CGPoint(x: left, y: bottom),
        radius: radius)
      let tip = CGPoint(x: 0, y: rect.height)
      let tailBottom = CGPoint(x: left + size * 1.6, y: bottom)
      let tailSide = CGPoint(x: left, y: bottom - size * 1.6)
      path.addArc(tangent1End: tailBottom, tangent2End: tip, radius: 4)
      path.addArc(tangent1End: tip, tangent2End: tailSide, radius: 3)
      path.addArc(tangent1End: tailSide, tangent2End: CGPoint(x: left, y: top), radius: 4)
      path.addArc(
        tangent1End: CGPoint(x: left, y: top), tangent2End: CGPoint(x: right, y: top),
        radius: radius)
      path.closeSubpath()
    }
    let mirror = CGAffineTransform(
      a: tail.isLeading ? 1 : -1, b: 0, c: 0, d: tail.isBottom ? 1 : -1,
      tx: tail.isLeading ? 0 : rect.width, ty: tail.isBottom ? 0 : rect.height)
    return outline.applying(mirror).offsetBy(dx: rect.minX, dy: rect.minY)
  }
}
