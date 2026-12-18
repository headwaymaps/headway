//
//  StartMarkerView.swift
//  maps.earth
//
//  Created by Michael Kirk on 3/8/24.
//

import Foundation
import MapLibre
import SwiftUI
import UIKit

class StartMarkerView: UIView {
  init() {
    let frame = CGRect(x: 0, y: 0, width: 16, height: 16)
    super.init(frame: frame)
    self.backgroundColor = .white
    self.layer.borderColor = UIColor.black.cgColor
    self.layer.borderWidth = 2
    self.layer.cornerRadius = frame.width / 2
    self.layer.shadowRadius = 2
    self.layer.shadowOpacity = 0.7
    self.layer.shadowOffset = .zero
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }
}

class TransferMarkerView: UIView {
  init(isSelected: Bool) {
    let frame = CGRect(x: 0, y: 0, width: 10, height: 10)
    super.init(frame: frame)
    self.backgroundColor = isSelected ? Color.white.uiColor : Color(gray: 0.7).uiColor
    self.layer.borderColor =
      isSelected ? Color.hw_darkGray.cgColor : Color(gray: 0.7).uiColor.cgColor
    self.layer.borderWidth = 2
    self.layer.cornerRadius = frame.width / 2
    // It feels too noisy to show this for unselected routes.
    // I'm leaving the logic to render them in and making them invisible while I try it out for a while.
    self.isHidden = !isSelected
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }
}

/// Labels a step the rider picked, where it happens.
class StepCalloutAnnotation: MLNPointAnnotation {
  let label: TripPlan.FocusedStep.Label

  init(step: TripPlan.FocusedStep) {
    self.label = step.label
    super.init()
    self.coordinate = step.location.asCoordinate
    // VoiceOver reads this.
    self.title = step.label.description
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }
}

/// Hosts `StepCallout`, its point on the step.
class StepCalloutView: MLNAnnotationView {
  private let host: UIHostingController<StepCallout>

  init(label: TripPlan.FocusedStep.Label) {
    self.host = UIHostingController(rootView: StepCallout(label: label))
    super.init(reuseIdentifier: nil)
    host.sizingOptions = .intrinsicContentSize
    host.view.backgroundColor = .clear
    let size = host.view.intrinsicContentSize
    self.frame = CGRect(origin: .zero, size: size)
    host.view.frame = self.bounds
    addSubview(host.view)
    self.centerOffset = CGVector(dx: 0, dy: -size.height / 2)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }
}

/// e.g. "Board the [D Line] at 3rd Ave & Pine St" in a bubble pointing down at where it happens.
struct StepCallout: View {
  let label: TripPlan.FocusedStep.Label
  @Environment(\.displayScale) private var displayScale
  private static let pointerSize: CGFloat = 8

  @MainActor
  private var text: Text {
    switch label {
    case .text(let text):
      return Text(text)
    case .board(let route, let emoji, let stop):
      let renderer = ImageRenderer(content: RoutePill(badge: .ride(emoji: emoji, routes: [route])))
      renderer.scale = displayScale
      // Centered on the line, rather than sitting on its baseline.
      let pill = Text(Image(uiImage: renderer.uiImage ?? UIImage())).baselineOffset(-7)
      guard let stop else {
        return Text("Board the \(pill)")
      }
      return Text("Board the \(pill) at \(stop)")
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      text
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.black)
        .multilineTextAlignment(.center)
        .frame(maxWidth: 220)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.white, in: RoundedRectangle(cornerRadius: 8))
      CalloutPointer().fill(.white)
        .frame(width: Self.pointerSize * 2, height: Self.pointerSize)
    }
    .compositingGroup()
    .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
  }
}

/// The point under a callout, down at what it labels.
private struct CalloutPointer: Shape {
  func path(in rect: CGRect) -> Path {
    Path { path in
      path.move(to: CGPoint(x: rect.minX, y: rect.minY))
      path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
      path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
      path.closeSubpath()
    }
  }
}

/// A stop the trip passes through on its way.
class ViaAnnotation: MLNPointAnnotation {
  init(location: LngLat) {
    super.init()
    self.coordinate = location.asCoordinate
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }
}

/// A stop along the way, as drawn on the map.
struct ViaDot: View {
  static let size: CGFloat = 14

  var body: some View {
    Circle()
      .strokeBorder(Color.hw_activeRoute, lineWidth: 3)
      .background(Circle().fill(.white))
      .frame(width: Self.size, height: Self.size)
  }
}

/// A via's dot.
class ViaMarkerView: MLNAnnotationView {
  init() {
    super.init(reuseIdentifier: nil)
    self.frame = CGRect(x: 0, y: 0, width: ViaDot.size, height: ViaDot.size)
    let dot = UIHostingController(rootView: ViaDot()).view!
    dot.backgroundColor = .clear
    dot.frame = bounds
    addSubview(dot)
    isUserInteractionEnabled = false
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }
}

extension UIImage {
  /// The pin MapLibre draws a place with.
  static let mapPin = UIImage(
    named: "default_marker", in: Bundle(for: MLNMapView.self), compatibleWith: nil)!

  /// How far down `mapPin` its tip is, as a fraction of its height. Its shadow hangs below.
  static let mapPinTip: CGFloat = 27.5 / 56
}

/// A place's pin, which can drop in with a flourish.
class PinMarkerView: MLNAnnotationView {
  private let imageView = UIImageView(image: .mapPin)

  init() {
    super.init(reuseIdentifier: nil)
    frame = CGRect(origin: .zero, size: UIImage.mapPin.size)
    // Its tip, rather than its middle, on the place.
    centerOffset = CGVector(dx: 0, dy: frame.height * (0.5 - UIImage.mapPinTip))
    // Grows and wiggles about its tip.
    imageView.layer.anchorPoint = CGPoint(x: 0.5, y: UIImage.mapPinTip)
    imageView.frame = bounds
    addSubview(imageView)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  /// Hidden away until `drop` grows it, so it isn't seen at full size first.
  func prepareToDrop() {
    imageView.transform = CGAffineTransform(scaleX: 0.01, y: 0.01)
  }

  /// Grows from nothing to a little too big, wiggles, and settles.
  func drop() {
    let pose = { (scale: CGFloat, degrees: CGFloat) in
      CGAffineTransform(scaleX: scale, y: scale).rotated(by: degrees * .pi / 180)
    }
    UIView.animateKeyframes(withDuration: 0.7, delay: 0, options: [.calculationModeCubic]) {
      UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.3) {
        self.imageView.transform = pose(1.6, 0)
      }
      UIView.addKeyframe(withRelativeStartTime: 0.3, relativeDuration: 0.2) {
        self.imageView.transform = pose(1.4, -10)
      }
      UIView.addKeyframe(withRelativeStartTime: 0.5, relativeDuration: 0.2) {
        self.imageView.transform = pose(1.2, 7)
      }
      UIView.addKeyframe(withRelativeStartTime: 0.7, relativeDuration: 0.3) {
        self.imageView.transform = .identity
      }
    }
  }
}

/// A place's badge, which rises off the map to point at it.
class RaisedBadgeView: MLNAnnotationView {
  /// How far above its tail's tip its center is, as headway's generate-medallions.py draws it.
  private static let rise: CGFloat = 33.3
  private static let growth: CGFloat = 1.875
  private static let tailLength: CGFloat = 10

  private let imageView: UIImageView
  private let tailMask = UIView()
  private var isRaised = false
  private var isLowering = false
  var closeUpGrowth: CGFloat {
    didSet { if isRaised { imageView.transform = raisedTransform } }
  }

  init(image: UIImage, closeUpGrowth: CGFloat) {
    self.closeUpGrowth = closeUpGrowth
    imageView = UIImageView(image: image)
    super.init(reuseIdentifier: nil)
    frame = CGRect(origin: .zero, size: image.size)
    centerOffset = CGVector(dx: 0, dy: -Self.rise)
    isUserInteractionEnabled = false
    tailMask.backgroundColor = .black
    imageView.mask = tailMask
    // Grows about its tail's tip.
    imageView.layer.anchorPoint = CGPoint(x: 0.5, y: 0.5 + Self.rise / image.size.height)
    imageView.frame = bounds
    addSubview(imageView)
    lower()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private var raisedTransform: CGAffineTransform {
    CGAffineTransform(scaleX: closeUpGrowth, y: closeUpGrowth)
  }

  /// A pose between the map icon and the raised badge, turning about the tail's tip.
  private func pose(_ progress: CGFloat, degrees: CGFloat = 0) -> CGAffineTransform {
    let scale = 1 / Self.growth + (1 - 1 / Self.growth) * progress
    return raisedTransform.translatedBy(x: 0, y: Self.rise / Self.growth * (1 - progress))
      .scaledBy(x: scale, y: scale)
      .rotated(by: degrees * .pi / 180)
  }

  /// Where, and how big, it sits among the other places, with its tail tucked in.
  private func lower() {
    imageView.transform = pose(0)
    tailMask.frame = imageView.bounds.inset(
      by: UIEdgeInsets(top: 0, left: 0, bottom: Self.tailLength, right: 0))
  }

  func rise() {
    guard !isLowering else { return }
    isRaised = true
    animate(raising: true)
  }

  func lower(completion: @escaping () -> Void) {
    isLowering = true
    isRaised = false
    animate(raising: false, completion: completion)
  }

  /// The same little sway in both directions, ending with the tail tucked in on the map.
  private func animate(raising: Bool, completion: (() -> Void)? = nil) {
    let poses: [(CGFloat, CGFloat)] =
      raising
      ? [(0.35, 5), (0.65, -3), (0.85, 1), (1, 0)]
      : [(0.85, 1), (0.65, -3), (0.35, 5), (0, 0)]
    UIView.animateKeyframes(
      withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.4, delay: 0,
      options: [.beginFromCurrentState, .calculationModeCubic]
    ) {
      for (index, pose) in poses.enumerated() {
        UIView.addKeyframe(withRelativeStartTime: Double(index) / 4, relativeDuration: 0.25) {
          self.imageView.transform = self.pose(pose.0, degrees: pose.1)
          self.tailMask.frame = self.imageView.bounds.inset(
            by: UIEdgeInsets(top: 0, left: 0, bottom: Self.tailLength * (1 - pose.0), right: 0))
        }
      }
    } completion: { _ in
      completion?()
    }
  }
}
