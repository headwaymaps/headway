//
//  MapContents.swift
//  maps.earth
//
//  Created by Michael Kirk on 4/11/24.
//

import Foundation
import MapLibre
import SwiftUI
import Turf

/// Everything drawn on the map. Anything new to draw goes in here, and `Coordinator.reconcile` draws
/// it. Don't add another `update` call to `updateUIView`.
enum MapContents {
  case trips(selected: MapTrip, unselected: [MapTrip])
  case place(Place)
  case kind(PlaceKind)
  case pins(selected: PlaceMarker?, unselected: [PlaceMarker])
  case empty

  struct Diff {
    let adds: [MapRenderable]
    let removes: [MapRenderable]
  }

  private var renderables: [MapRenderable] {
    switch self {
    case .trips(let selected, let unselected):
      // The selected route must be last so it is drawn on top of alternates.
      return unselected.map(MapRenderable.trip) + [.trip(selected)]
    case .place, .pins(selected: .some, _):
      return selectedPin.map { [.marker($0)] } ?? []
    case .pins(selected: nil, let unselected):
      return unselected.map(MapRenderable.marker)
    case .kind, .empty:
      return []
    }
  }

  var selectedPin: PlaceMarker? {
    switch self {
    case .place(let place): PlaceMarker(place: place.intoMarkerLocation, style: .pin)
    case .pins(let selected, _): selected
    case .trips, .kind, .empty: nil
    }
  }

  var badge: SelectedBadge? {
    if case .place(let place) = self { SelectedBadge(place: place) } else { nil }
  }

  var searchedKind: PlaceKind? {
    if case .kind(let kind) = self { kind } else { nil }
  }

  func diff(newContents: MapContents) -> Diff {
    let oldRenderables = renderables
    let newRenderables = newContents.renderables
    let oldSet = Set(oldRenderables)
    let newSet = Set(newRenderables)
    return Diff(
      adds: newRenderables.filter { !oldSet.contains($0) },
      removes: oldRenderables.filter { !newSet.contains($0) })
  }
}

enum MapRenderable: Hashable {
  case trip(MapTrip)
  case marker(PlaceMarker)

  func add(to mapView: MLNMapView) {
    switch self {
    case .trip(let trip): trip.add(to: mapView)
    case .marker(let marker): marker.add(to: mapView)
    }
  }

  func remove(from mapView: MLNMapView) {
    switch self {
    case .trip(let trip): trip.remove(from: mapView)
    case .marker(let marker): marker.remove(from: mapView)
    }
  }
}

protocol MapContent: Equatable, Hashable {
  func add(to mapView: MLNMapView)
  func remove(from mapView: MLNMapView)
}
struct TripLegId: Equatable {
  let tripId: UUID
  let legIdx: Int
  let isSelected: Bool
  var asString: String {
    "trip-route-\(tripId)-leg-\(legIdx)-\(isSelected ? "selected" : "unselected")"
  }
  static let pattern =
    "trip-route-([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})-leg-(\\d+)-(selected|unselected)"
  static let regex = try! NSRegularExpression(pattern: Self.pattern)
  struct ParseError: Error {}
}

extension TripLegId {
  init(string: String) throws {
    guard
      let match = Self.regex.firstMatch(
        in: string, range: NSRange(string.startIndex..., in: string))
    else {
      throw Self.ParseError()
    }

    guard let tripId = UUID(uuidString: (string as NSString).substring(with: match.range(at: 1)))
    else {
      throw Self.ParseError()
    }
    self.tripId = tripId

    guard let legIdx = Int((string as NSString).substring(with: match.range(at: 2))) else {
      throw Self.ParseError()
    }
    self.legIdx = legIdx

    switch (string as NSString).substring(with: match.range(at: 3)) {
    case "selected":
      self.isSelected = true
    case "unselected":
      self.isSelected = false
    default:
      throw Self.ParseError()
    }
  }
}

struct MapTrip: MapContent {
  let trip: Trip
  let isSelected: Bool

  struct TripLayers {
    struct LegLayer {
      let source: MLNShapeSource
      let styleLayer: MLNStyleLayer
    }
    let trip: Trip
    let isSelected: Bool
    let legLayers: [LegLayer]
    let markers: [PlaceMarker]
    /// Where the selected trip's steepest climbs begin.
    let climbAnnotations: [SteepClimbAnnotation]
    /// Where to leave the bike, for the selected bike trip.
    let bikeParking: BikeParkingLayer?

    init(trip: Trip, isSelected: Bool) {
      self.trip = trip
      self.isSelected = isSelected
      let lines = { (leg: TripLeg) in
        isSelected ? leg.selectedGeometry : MultiLineString([leg.geometry.coordinates])
      }
      // Under every leg's line, so one leg's casing never cuts across the next leg's line.
      let casings = trip.legs.enumerated().compactMap { idx, leg in
        leg.casingLayer(
          identifier:
            "\(TripLegId(tripId: trip.id, legIdx: idx, isSelected: isSelected).asString)-casing",
          lines: lines(leg), isSelected: isSelected)
      }
      self.legLayers =
        casings
        + trip.legs.enumerated().flatMap { idx, leg -> [LegLayer] in
          let identifier = TripLegId(tripId: trip.id, legIdx: idx, isSelected: isSelected)
          let lines = lines(leg)
          let polyline = lines.multiPolylineFeature(identifier: identifier.asString)

          // We want to style each leg independently, so we can style the dashed line for walking.
          // It's also sufficient for styling routeColor (once we support that)
          // But it ends up being a lot of source/layers. Rather than a source/layer for *each* leg of the trip,
          // maybe we can put in the whole trip (or all the trips?!) and use a runtime MGLVectorStyleeLayer.predicate
          // to filter out the subset of features we want to style as dashed.
          // Or maybe we can figure out why MGL doesn't support "data properties" for dynamic line type styling.
          let source = MLNShapeSource(
            identifier: identifier.asString, features: [polyline], options: nil)

          let styleLayer = lineStyleLayer(
            source: source, identifier: identifier.asString, leg: leg, isSelected: isSelected)
          let legLayer = LegLayer(source: source, styleLayer: styleLayer)

          guard isSelected else {
            return [legLayer]
          }
          let prefix = "trip-route-\(trip.id)-leg-\(idx)"
          // In draw order: the rest of the route under the ridden portion, steep stretches over the
          // line, the stops over all of it.
          let lineLayers: [LegLayer] =
            [contextLayer(tripId: trip.id, legIdx: idx, leg: leg)].compactMap { $0 } + [legLayer]
          return lineLayers
            + leg.steepLayers(identifierPrefix: "\(prefix)-steep")
            + [
              leg.contextStopsLayer(identifier: "\(prefix)-context-stops"),
              leg.riddenStopsLayer(identifier: "\(prefix)-ridden-stops"),
              leg.onOffStopsLayer(identifier: "\(prefix)-on-off-stops"),
            ].compactMap { $0 }
        }
      self.climbAnnotations =
        isSelected
        ? trip.legs.flatMap { leg in
          leg.elevation.map { elevation in
            elevation.annotatedClimbs.map { SteepClimbAnnotation(climb: $0, elevation: elevation) }
          } ?? []
        } : []
      var markers = trip.transferPlaces.map { transfer in
        let style =
          isSelected
          ? PlaceMarker.MarkerStyle.selectedTripTransfer
          : PlaceMarker.MarkerStyle.unselectedTripTransfer
        return PlaceMarker(place: transfer.intoMarkerLocation, style: style)
      }
      // Every alternate shares the plan's endpoints, so only the selected trip draws them.
      if isSelected {
        markers.append(PlaceMarker(place: trip.to.intoMarkerLocation, style: .pin))
        markers.append(PlaceMarker(place: trip.from.intoMarkerLocation, style: .start))
      }
      self.markers = markers
      self.bikeParking =
        isSelected && trip.raw.mode == .bike
        ? BikeParkingLayer(
          identifier: "bike-parking-\(trip.id)",
          stops: (trip.vias + [trip.to]).map(\.location.asCoordinate))
        : nil
    }
  }

  static var allTripLayers: [MapTrip: TripLayers] = [:]
  var tripLayers: TripLayers {
    AssertMainThread()
    if let annotation = Self.allTripLayers[self] {
      return annotation
    } else {
      let annotation = TripLayers(trip: trip, isSelected: isSelected)
      Self.allTripLayers[self] = annotation
      return annotation
    }
  }

  /// Takes over `old`'s layers when it's another departure of the same trip, redrawing its lines in
  /// place: removing them and adding new ones leaves a frame with no line at all.
  func adoptLayers(of old: MapTrip) -> Bool {
    guard isSelected, old.isSelected, let tripKey = trip.raw.tripKey,
      tripKey == old.trip.raw.tripKey
    else {
      return false
    }
    let oldLayers = old.tripLayers
    let newLayers = TripLayers(trip: trip, isSelected: true)
    guard oldLayers.legLayers.count == newLayers.legLayers.count else {
      return false
    }
    for (oldLayer, newLayer) in zip(oldLayers.legLayers, newLayers.legLayers) {
      oldLayer.source.shape = newLayer.source.shape
    }
    Self.allTripLayers[old] = nil
    Self.allTripLayers[self] = oldLayers
    return true
  }

  func add(to mapView: MLNMapView) {
    //    print("adding to map: \(self)")
    let tripLayers = self.tripLayers

    guard let style = mapView.style else {
      print("mapView.style was unexpectedly nil")
      return
    }

    // Insert the route line behind the symbol layer to keep the routes below the "end" markers and street labels
    let firstSymbolLayer = style.firstSymbolLayer

    for legLayer in tripLayers.legLayers {
      style.addSource(legLayer.source)
      if let firstSymbolLayer {
        style.insertLayer(legLayer.styleLayer, below: firstSymbolLayer)
      } else {
        assertionFailure("couldn't find firstSymbolLayer layer. Did maplibre change their API?")
        style.addLayer(legLayer.styleLayer)
      }
    }
    tripLayers.bikeParking?.add(to: style)
    for marker in tripLayers.markers {
      marker.add(to: mapView)
    }
    mapView.addAnnotations(tripLayers.climbAnnotations)
  }

  func remove(from mapView: MLNMapView) {
    //    print("removing from map: \(self)")
    let tripLayers = self.tripLayers
    guard let style = mapView.style else {
      print("mapView.style was unexpectedly nil")
      return
    }
    for legLayer in tripLayers.legLayers {
      style.removeLayer(legLayer.styleLayer)
      // this errors in the canvas preview
      try! style.removeSource(legLayer.source, error: ())
    }
    tripLayers.bikeParking?.remove(from: style)
    for marker in tripLayers.markers {
      marker.remove(from: mapView)
    }
    mapView.removeAnnotations(tripLayers.climbAnnotations)
  }
}

/// The bicycle parking within a short walk of where a bike trip stops, drawn only up close.
struct BikeParkingLayer {
  let identifier: String
  /// Each stop after the start: the vias, then the destination.
  let stops: [CLLocationCoordinate2D]

  static let walkingDistanceMeters = 50
  static let minimumZoomLevel: Float = 15
  static let imageName = "Badges/poi_bicycle_parking"
  static let sourceIdentifier = "openmaptiles"

  func add(to style: MLNStyle) {
    guard let source = style.source(withIdentifier: Self.sourceIdentifier) else {
      assertionFailure("the style has no openmaptiles source")
      return
    }
    if style.image(forName: Self.imageName) == nil {
      style.setImage(UIImage(named: Self.imageName)!, forName: Self.imageName)
    }
    let layer = MLNSymbolStyleLayer(identifier: identifier, source: source)
    layer.sourceLayerIdentifier = "poi"
    layer.minimumZoomLevel = Self.minimumZoomLevel
    layer.predicate = predicate
    layer.iconImageName = NSExpression(forConstantValue: Self.imageName)
    layer.iconScale = Medallion.scale
    layer.iconAllowsOverlap = NSExpression(forConstantValue: true)
    style.addLayer(layer)
  }

  var predicate: NSPredicate {
    NSPredicate(mglJSONObject: [
      "all",
      ["==", ["get", "class"], "bicycle_parking"],
      [
        "<=",
        [
          "distance",
          ["type": "MultiPoint", "coordinates": stops.map { [$0.longitude, $0.latitude] }],
        ],
        Self.walkingDistanceMeters,
      ],
    ])
  }

  func remove(from style: MLNStyle) {
    if let layer = style.layer(withIdentifier: identifier) {
      style.removeLayer(layer)
    }
  }
}

/// How much bigger than usual the map style draws medallions up close.
enum Medallion {
  private static let zoomLevels = 16.5...17.0
  private static let closeUpGrowth = 1.25

  static func growth(zoomLevel: Double) -> Double {
    let progress =
      (zoomLevel - zoomLevels.lowerBound) / (zoomLevels.upperBound - zoomLevels.lowerBound)
    return 1 + (closeUpGrowth - 1) * min(max(progress, 0), 1)
  }

  static let scale = NSExpression(mglJSONObject: [
    "interpolate", ["linear"], ["zoom"], zoomLevels.lowerBound, 1, zoomLevels.upperBound,
    closeUpGrowth,
  ])
}

/// The badge of the place being looked at, raised to point at it. A pin stands in until the map has it.
struct SelectedBadge: Equatable {
  let place: Place

  static let layerIdentifier = "selected_poi"
  static let sourceIdentifier = "openmaptiles"
  static let sourceLayerIdentifier = "poi"
  static let sameSpotMeters = 1

  /// Hides the place's own badge and returns the one to raise. Nil when the map doesn't have it.
  func raise(in style: MLNStyle) -> RaisedBadgeAnnotation? {
    guard let predicate, let source = Self.source(of: style), let layer = Self.layer(of: style),
      let feature = feature(in: source),
      let featureID = feature.identifier,
      let icon = layer.iconImageName?.mgl_jsonExpressionObject,
      let name = StyleExpression.evaluate(icon, attributes: feature.attributes) as? String,
      let image = UIImage(named: "SelectedBadges/\(name)")
    else { return nil }
    layer.predicate = predicate
    layer.isVisible = true
    let annotation = RaisedBadgeAnnotation(image: image, featureID: "\(featureID)")
    annotation.coordinate = feature.coordinate
    source.setFeatureState(
      sourceLayerID: Self.sourceLayerIdentifier, featureID: annotation.featureID,
      state: ["selected": true])
    return annotation
  }

  /// MapLibre can't look features up by distance, so that's checked here.
  private func feature(in source: MLNVectorTileSource) -> (any MLNFeature)? {
    let identity: [Any]? =
      if let featureID = place.tileFeatureID {
        ["==", ["id"], featureID]
      } else if case .kind(let kind, _) = place.id {
        ["==", ["get", "subclass"], kind.subclass]
      } else {
        nil
      }
    let features = source.features(
      sourceLayerIdentifiers: [Self.sourceLayerIdentifier],
      predicate: identity.map { NSPredicate(mglJSONObject: $0) })
    if place.tileFeatureID != nil { return features.first }
    return features.first {
      LngLat(coord: $0.coordinate).distance(to: place.location) <= Double(Self.sameSpotMeters)
    }
  }

  static func lower(_ annotation: RaisedBadgeAnnotation, in style: MLNStyle) {
    layer(of: style)?.isVisible = false
    source(of: style)?.removeFeatureState(
      sourceLayerID: sourceLayerIdentifier, featureID: annotation.featureID, stateKey: "selected")
  }

  private static func source(of style: MLNStyle) -> MLNVectorTileSource? {
    style.source(withIdentifier: sourceIdentifier) as? MLNVectorTileSource
  }

  private static func layer(of style: MLNStyle) -> MLNSymbolStyleLayer? {
    style.layer(withIdentifier: layerIdentifier) as? MLNSymbolStyleLayer
  }

  private var predicate: NSPredicate? {
    filter.map { NSPredicate(mglJSONObject: $0) }
  }

  /// Picks the place out of the tiles. Nil for what isn't from OpenStreetMap, like an address.
  var filter: [Any]? {
    if let featureID = place.tileFeatureID {
      return ["==", ["id"], featureID]
    }
    let isHere: [Any] = [
      "<=",
      ["distance", ["type": "Point", "coordinates": [place.lng, place.lat]]],
      Self.sameSpotMeters,
    ]
    if case .kind(let kind, _) = place.id {
      return ["all", ["==", ["get", "subclass"], kind.subclass], isHere]
    }
    return place.gid == gidString(lngLat: place.location) ? isHere : nil
  }
}

/// Draws every place of one kind, and dims the rest.
struct PlaceKindLayer {
  static let layerIdentifier = "searched_poi"
  /// The tiles carry no places when zoomed out further than this.
  static let minimumZoomLevel = 14.0
  static let arrivalZoomLevel = 15.0
  private static let otherPlacesOpacity = 0.3

  private struct Opacities {
    let icon: NSExpression?
    let text: NSExpression?
  }
  /// The style's own opacities of what's dimmed, by layer.
  private let undimmed: [String: Opacities]

  /// Nil when the style can't draw them.
  init?(kind: PlaceKind, in style: MLNStyle) {
    guard let layer = style.layer(withIdentifier: Self.layerIdentifier) as? MLNSymbolStyleLayer
    else { return nil }
    layer.predicate = NSPredicate(mglJSONObject: ["==", ["get", "subclass"], kind.subclass])
    layer.isVisible = true

    let dimmed = NSExpression(forConstantValue: Self.otherPlacesOpacity)
    var undimmed: [String: Opacities] = [:]
    for case let layer as MLNSymbolStyleLayer in style.layers
    where layer.identifier.hasPrefix("poi_") {
      undimmed[layer.identifier] = Opacities(icon: layer.iconOpacity, text: layer.textOpacity)
      layer.iconOpacity = dimmed
      layer.textOpacity = dimmed
    }
    self.undimmed = undimmed
  }

  func remove(from style: MLNStyle) {
    style.layer(withIdentifier: Self.layerIdentifier)?.isVisible = false
    for (identifier, opacities) in undimmed {
      let layer = style.layer(withIdentifier: identifier) as? MLNSymbolStyleLayer
      layer?.iconOpacity = opacities.icon
      layer?.textOpacity = opacities.text
    }
  }
}

class RaisedBadgeAnnotation: MLNPointAnnotation {
  let image: UIImage
  let featureID: String

  init(image: UIImage, featureID: String) {
    self.image = image
    self.featureID = featureID
    super.init()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }
}

/// A badge on its way back to being a plain icon on the map.
class DepartingBadge {
  enum Icon {
    case hidden
    case restoring
    case drawn
  }

  let annotation: RaisedBadgeAnnotation
  var icon = Icon.hidden
  var hasLanded = false

  init(annotation: RaisedBadgeAnnotation) {
    self.annotation = annotation
  }

  var isReplaced: Bool { hasLanded && icon == .drawn }
}

/// Evaluates the few style operators that pick a place's icon, which MapLibre only does while drawing.
enum StyleExpression {
  static func evaluate(_ expression: Any, attributes: [String: Any]) -> Any? {
    guard let call = expression as? [Any] else { return expression }
    let operands = call.dropFirst()
    switch call.first as? String {
    case "get":
      return (operands.first as? String).flatMap { attributes[$0] }
    case "image":
      return operands.first.flatMap { evaluate($0, attributes: attributes) }
    case "concat":
      return operands.map { evaluate($0, attributes: attributes).map { "\($0)" } ?? "" }.joined()
    case "match":
      guard let input = operands.first, let otherwise = operands.last else { return nil }
      let value = evaluate(input, attributes: attributes) as? String
      let branches = Array(operands.dropFirst().dropLast())
      for index in stride(from: 0, to: branches.count - 1, by: 2) {
        let labels = branches[index] as? [String] ?? [branches[index] as? String].compactMap { $0 }
        if let value, labels.contains(value) {
          return evaluate(branches[index + 1], attributes: attributes)
        }
      }
      return evaluate(otherwise, attributes: attributes)
    default:
      return nil
    }
  }
}

struct PlaceMarker: MapContent {
  let place: MarkerLocation
  let style: MarkerStyle

  enum MarkerStyle {
    case start
    case pin
    case selectedTripTransfer
    case unselectedTripTransfer
  }

  static var annotations: [PlaceMarker: MLNPointAnnotation] = [:]
  static var markerLookup: [MLNPointAnnotation: PlaceMarker] = [:]

  var annotation: MLNPointAnnotation {
    AssertMainThread()
    if let annotation = PlaceMarker.annotations[self] {
      return annotation
    } else {
      let annotation = MLNPointAnnotation()
      annotation.coordinate = self.place.location.asCoordinate
      PlaceMarker.annotations[self] = annotation
      return annotation
    }
  }

  func add(to mapView: MLNMapView) {
    //    print("Adding to map: \(self)")
    AssertMainThread()
    Self.markerLookup[self.annotation] = self
    mapView.addAnnotation(self.annotation)
  }

  func remove(from mapView: MLNMapView) {
    //    print("Removing from map: \(self)")
    mapView.removeAnnotation(self.annotation)
    AssertMainThread()
    Self.markerLookup[self.annotation] = nil
    Self.annotations[self] = nil
  }
}

extension PlaceMarker: CustomDebugStringConvertible {
  var debugDescription: String {
    "MapPlace(\(self.place.name ?? "nil")\", lngLat: (\(self.place.lng), \(self.place.lat)))"
  }
}

/// The dimmed line for the rest of the route, drawn under an active transit leg. Absent for a leg
/// the server gave no pattern shape for.
func contextLayer(tripId: UUID, legIdx: Int, leg: TripLeg) -> MapTrip.TripLayers.LegLayer? {
  guard let patternGeometry = leg.patternGeometry else {
    return nil
  }
  let identifier = "trip-route-\(tripId)-leg-\(legIdx)-context"
  let polyline = patternGeometry.polylineFeature(identifier: identifier)
  let source = MLNShapeSource(identifier: identifier, features: [polyline], options: nil)

  let styleLayer = MLNLineStyleLayer(identifier: identifier, source: source)
  styleLayer.lineJoin = NSExpression(forConstantValue: "round")
  styleLayer.lineWidth = NSExpression(forConstantValue: NSNumber(value: LineWidth.context))
  styleLayer.lineColor = NSExpression(forConstantValue: UIColor(leg.activeLineColor))
  styleLayer.lineOpacity = NSExpression(forConstantValue: NSNumber(value: contextOpacity))
  return MapTrip.TripLayers.LegLayer(source: source, styleLayer: styleLayer)
}

extension TripLeg {
  /// A dot at each ordinary stop on the ridden route, so the rider can count what is ahead.
  func riddenStopsLayer(identifier: String) -> MapTrip.TripLayers.LegLayer? {
    guard let riddenStops = self.riddenStops else {
      return nil
    }
    return self.circleLayer(
      identifier: identifier, at: riddenStops, radius: 3.5, strokeWidth: 2.5)
  }

  /// The stops beyond the ridden portion, faded like the line they sit on.
  func contextStopsLayer(identifier: String) -> MapTrip.TripLayers.LegLayer? {
    guard let contextStops = self.contextStops else {
      return nil
    }
    return self.circleLayer(
      identifier: identifier, at: contextStops, radius: 3.5, strokeWidth: 2.5,
      opacity: contextOpacity)
  }

  /// The stops where the rider boards and alights, drawn heavier than the ordinary route stops.
  func onOffStopsLayer(identifier: String) -> MapTrip.TripLayers.LegLayer? {
    guard let onOffStops = self.onOffStops else {
      return nil
    }
    return self.circleLayer(identifier: identifier, at: onOffStops, radius: 5, strokeWidth: 5)
  }

  private func circleLayer(
    identifier: String, at coordinates: [CLLocationCoordinate2D], radius: Float,
    strokeWidth: Float, opacity: Float = 1
  ) -> MapTrip.TripLayers.LegLayer {
    let features = coordinates.map { coordinate -> MLNPointFeature in
      let feature = MLNPointFeature()
      feature.coordinate = coordinate
      return feature
    }
    let source = MLNShapeSource(identifier: identifier, features: features, options: nil)

    let styleLayer = MLNCircleStyleLayer(identifier: identifier, source: source)
    styleLayer.circleRadius = NSExpression(forConstantValue: NSNumber(value: radius))
    styleLayer.circleColor = NSExpression(forConstantValue: UIColor.white)
    styleLayer.circleStrokeColor = NSExpression(forConstantValue: UIColor(self.activeLineColor))
    styleLayer.circleStrokeWidth = NSExpression(forConstantValue: NSNumber(value: strokeWidth))
    styleLayer.circleOpacity = NSExpression(forConstantValue: NSNumber(value: opacity))
    styleLayer.circleStrokeOpacity = NSExpression(forConstantValue: NSNumber(value: opacity))
    return MapTrip.TripLayers.LegLayer(source: source, styleLayer: styleLayer)
  }
}

/// How strongly the route beyond the ridden portion is drawn, lines and stops alike.
let contextOpacity: Float = 0.45

enum LineWidth {
  static let active: Float = 8
  static let inactive: Float = 6
  static let walking: Float = 6
  /// How far a line's darker casing shows on each side of it.
  static let casing: Float = 1.5
  /// Narrower than the active width, so the ridden portion drawn over it reads as the emphasized
  /// part of the same line.
  static let context: Float = 5
}

func lineStyleLayer(
  source: MLNSource, identifier: String, leg: TripLeg, isSelected: Bool
)
  -> MLNLineStyleLayer
{
  let styleLayer = MLNLineStyleLayer(identifier: identifier, source: source)
  styleLayer.lineJoin = NSExpression(forConstantValue: "round")
  styleLayer.lineCap = NSExpression(forConstantValue: "round")
  styleLayer.lineColor = NSExpression(
    forConstantValue: UIColor(isSelected ? leg.activeLineColor : Color.hw_inactiveRoute))
  if leg.isGraded {
    styleLayer.lineWidth = NSExpression(
      forConstantValue: NSNumber(value: isSelected ? LineWidth.walking : LineWidth.inactive))
    styleGradedLine(styleLayer, leg: leg)
  } else {
    styleLayer.lineWidth = NSExpression(
      forConstantValue: NSNumber(value: isSelected ? LineWidth.active : LineWidth.inactive))
  }
  return styleLayer
}

extension TripLeg {
  /// A darker edge under the line, so it stands off the map. Dotted legs have none.
  func casingLayer(identifier: String, lines: MultiLineString, isSelected: Bool)
    -> MapTrip.TripLayers.LegLayer?
  {
    guard !isDotted else {
      return nil
    }
    let source = MLNShapeSource(
      identifier: identifier, features: [lines.multiPolylineFeature(identifier: identifier)],
      options: nil)
    let styleLayer = MLNLineStyleLayer(identifier: identifier, source: source)
    styleLayer.lineJoin = NSExpression(forConstantValue: "round")
    styleLayer.lineCap = NSExpression(forConstantValue: "round")
    let color = (isSelected ? activeLineColor : Color.hw_inactiveRoute).darkened(by: 0.3)
    styleLayer.lineColor = NSExpression(forConstantValue: UIColor(color))
    let width =
      !isSelected ? LineWidth.inactive : isGraded ? LineWidth.walking : LineWidth.active
    styleLayer.lineWidth = NSExpression(
      forConstantValue: NSNumber(value: width + 2 * LineWidth.casing))
    return MapTrip.TripLayers.LegLayer(source: source, styleLayer: styleLayer)
  }
}

/// Round-capped, and dotted when walking or cycling to and from transit.
func styleGradedLine(_ styleLayer: MLNLineStyleLayer, leg: TripLeg) {
  styleLayer.lineCap = NSExpression(forConstantValue: "round")
  if leg.isDotted {
    // A zero-length dash under a round cap is a dot, which reads as a path on foot where a run of
    // little rectangles reads as a road marking.
    styleLayer.lineDashPattern = NSExpression(forConstantValue: NSArray(array: [0, 1.5]))
  }
}

extension TripLeg {
  /// Steep stretches drawn over the selected leg, one layer per shade.
  func steepLayers(identifierPrefix: String) -> [MapTrip.TripLayers.LegLayer] {
    steepSectionsByShade.map { shade, lines in
      let identifier = "\(identifierPrefix)-\(shade.rawValue)"
      let source = MLNShapeSource(
        identifier: identifier,
        features: [lines.multiPolylineFeature(identifier: identifier)], options: nil)
      let styleLayer = MLNLineStyleLayer(identifier: identifier, source: source)
      styleLayer.lineJoin = NSExpression(forConstantValue: "round")
      styleLayer.lineColor = NSExpression(forConstantValue: UIColor(shade.color))
      styleLayer.lineWidth = NSExpression(forConstantValue: NSNumber(value: LineWidth.walking))
      styleGradedLine(styleLayer, leg: self)
      return MapTrip.TripLayers.LegLayer(source: source, styleLayer: styleLayer)
    }
  }
}

extension LineString {
  func polylineFeature(identifier: String) -> MLNPolylineFeature {
    let feature = MLNPolylineFeature(coordinates: coordinates, count: UInt(coordinates.count))
    feature.identifier = identifier
    return feature
  }
}

extension MultiLineString {
  func multiPolylineFeature(identifier: String) -> MLNMultiPolylineFeature {
    let polylines = coordinates.map { MLNPolyline(coordinates: $0, count: UInt($0.count)) }
    let feature = MLNMultiPolylineFeature(polylines: polylines)
    feature.identifier = identifier
    return feature
  }
}
