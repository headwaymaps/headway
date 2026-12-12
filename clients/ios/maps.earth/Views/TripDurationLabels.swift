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
    let lines = placements(for: groups.map(\.first.geometry))
    var placements: [UUID: TripLabelPlacement] = [:]
    for (group, placement) in zip(groups, lines) {
      for trip in group.trips {
        placements[trip.id] = placement
      }
    }
    return placements
  }

  /// Where to label each trip on the map.
  static func placements(for lines: [LineString], on screen: LabelScreen? = nil)
    -> [TripLabelPlacement?]
  {
    var placed: [CLLocationCoordinate2D] = []
    var placedFrames: [CGRect] = []
    return lines.indices.map { idx in
      var others = lines
      others.remove(at: idx)
      let clearance = screen.map { screen in
        { (point: CLLocationCoordinate2D, bearing: CLLocationDirection) in
          screen.clearance(
            of: screen.labelFrame(of: idx, at: point, bearing: bearing), from: placedFrames)
        }
      }
      let placement = TripLabelPlacement(
        line: lines[idx], others: others, placed: placed, clearance: clearance)
      if let placement {
        placed.append(placement.point)
        if let screen {
          placedFrames.append(
            screen.labelFrame(of: idx, at: placement.point, bearing: placement.bearing))
        }
      }
      return placement
    }
  }

  /// Where to label the line on the map: towards its middle, clear of the other lines and
  /// of the labels already placed, leaning off the line to whichever side is emptiest.
  /// None for a line that goes nowhere.
  private init?(
    line: LineString, others otherLines: [LineString], placed: [CLLocationCoordinate2D],
    clearance: ((CLLocationCoordinate2D, CLLocationDirection) -> LabelScreen.Clearance)?
  ) {
    struct Sample {
      let point: CLLocationCoordinate2D
      let fraction: Double
      let separation: Double
      let isClearOfLabels: Bool
      /// The most clearance any direction has for a label.
      let clearance: LabelScreen.Clearance
      /// The directions with that much clearance.
      let diagonals: [CLLocationDirection]
    }
    let allDiagonals: [CLLocationDirection] = [45, 315, 135, 225]
    guard let meters = line.distance(), meters > 0 else {
      return nil
    }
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
      let clearances = allDiagonals.map { clearance?(point, $0) ?? .clear }
      let best = clearances.max()!
      return Sample(
        point: point, fraction: fraction, separation: separation,
        isClearOfLabels: placed.allSatisfy { $0.distance(to: point) > labelClearance },
        clearance: best,
        diagonals: zip(allDiagonals, clearances).filter { $0.1 == best }.map(\.0))
    }
    let candidates: [Sample]
    if clearance != nil {
      let best = samples.map(\.clearance).max()!
      candidates = samples.filter { $0.clearance == best }
    } else {
      let unlabeled = samples.filter(\.isClearOfLabels)
      candidates = unlabeled.isEmpty ? samples : unlabeled
    }
    let clear = candidates.filter { $0.separation > lineClearance }
    let best =
      clear.min { abs($0.fraction - 0.5) < abs($1.fraction - 0.5) }
      ?? candidates.max { $0.separation < $1.separation }!
    point = best.point
    bearing = Self.clearestDiagonal(
      from: best.point, lines: [line] + otherLines, labels: placed, within: labelClearance,
      among: best.diagonals)
  }

  /// Of the four diagonals from `point`, the one least crowded by lines and labels nearby,
  /// preferring above the line to below it.
  private static func clearestDiagonal(
    from point: CLLocationCoordinate2D, lines: [LineString], labels: [CLLocationCoordinate2D],
    within radius: Double, among diagonals: [CLLocationDirection]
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
    return diagonals.min { crowding($0) < crowding($1) }!
  }

  /// The signed difference between two bearings, from -180 to 180.
  private static func angle(from a: CLLocationDirection, to b: CLLocationDirection) -> Double {
    (b - a + 540).truncatingRemainder(dividingBy: 360) - 180
  }
}

/// A north-up map on screen that labels must fit on, clear of the UI drawn over it.
struct LabelScreen {
  let bounds: CGRect
  /// Covered by UI, so no place for a label.
  let obstacles: [CGRect]
  /// By line.
  let labelSizes: [CGSize]
  private let center: CGPoint
  private let fitted: CGPoint
  private let scale: Double

  /// For a map that fits `box` into `frame`, as MapLibre frames a bounding box.
  init(
    bounds: CGRect, obstacles: [CGRect], labelSizes: [CGSize], fitting box: MLNCoordinateBounds,
    into frame: CGRect
  ) {
    self.bounds = bounds
    self.obstacles = obstacles
    self.labelSizes = labelSizes
    let sw = Self.mercator(box.sw)
    let ne = Self.mercator(box.ne)
    center = CGPoint(x: (sw.x + ne.x) / 2, y: (sw.y + ne.y) / 2)
    fitted = CGPoint(x: frame.midX, y: frame.midY)
    scale = min(
      frame.width / max(ne.x - sw.x, .ulpOfOne), frame.height / max(sw.y - ne.y, .ulpOfOne))
  }

  func point(for coordinate: CLLocationCoordinate2D) -> CGPoint {
    let m = Self.mercator(coordinate)
    return CGPoint(x: fitted.x + (m.x - center.x) * scale, y: fitted.y + (m.y - center.y) * scale)
  }

  /// Where line `idx`'s label is drawn, its tail's corner on `coordinate`.
  func labelFrame(
    of idx: Int, at coordinate: CLLocationCoordinate2D, bearing: CLLocationDirection
  ) -> CGRect {
    let size = labelSizes[idx]
    let tip = point(for: coordinate)
    let tail = CalloutTail(labelAngle: bearing)
    return CGRect(
      origin: CGPoint(
        x: tail.isLeading ? tip.x : tip.x - size.width,
        y: tail.isBottom ? tip.y - size.height : tip.y),
      size: size)
  }

  /// How well a label fits, best last.
  enum Clearance: Comparable {
    /// Over another label.
    case overlapping
    /// Off the screen or under its UI, though clear of the other labels.
    case hidden
    case clear
  }

  func clearance(of frame: CGRect, from placed: [CGRect]) -> Clearance {
    if placed.contains(where: { $0.intersects(frame) }) { return .overlapping }
    if !bounds.contains(frame) || obstacles.contains(where: { $0.intersects(frame) }) {
      return .hidden
    }
    return .clear
  }

  /// In world widths, y growing south as on screen.
  private static func mercator(_ c: CLLocationCoordinate2D) -> CGPoint {
    CGPoint(
      x: (c.longitude + 180) / 360,
      y: (1 - asinh(tan(c.latitude * .pi / 180)) / .pi) / 2)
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
  var body: some View {
    Text(duration)
      .font(.system(size: 14, weight: .semibold))
      .foregroundStyle(isSelected ? .white : Color.hw_tripPick)
      .fixedSize()
      .padding(.horizontal, 9).padding(.vertical, 4)
      .padding(tail.isLeading ? .leading : .trailing, TailedBubble.tailSize)
      .padding(tail.isBottom ? .bottom : .top, TailedBubble.tailSize)
      .background(TailedBubble(tail: tail).fill(isSelected ? Color.hw_tripPick : .white))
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
