//
//  SheetContent.swift
//  maps.earth
//
//  Created by Michael Kirk on 3/15/24.
//

import SwiftUI

/// A titled sheet at its smallest: just its title row, with as much room below it as above.
let minTitledDetentHeight = PresentationDetent.height(75)

/// How a sheet's title sits above its content
enum SheetHeader {
  /// One compact row at every height
  case compact
  /// A compact row, with a large title under it once the sheet is full height
  case growing
  /// A large title beside close, on a sheet that's only ever full height
  case large
}

struct SheetContents<Content, NavigationAccessoryContent>: View
where Content: View, NavigationAccessoryContent: View {
  var title: String
  var onClose: () -> Void
  /// Between full height and minimized: where the map can still be used.
  var middleDetent: PresentationDetent = .medium
  var headerStyle: SheetHeader
  @Binding var currentDetent: PresentationDetent
  /// As the sheet is dragged, not just once it settles.
  @State private var height: CGFloat?

  @ViewBuilder
  var content: () -> Content

  @ViewBuilder
  var navigationAccessoryContent: () -> NavigationAccessoryContent

  init(
    title: String,
    onClose: @escaping () -> Void,
    middleDetent: PresentationDetent = .medium,
    headerStyle: SheetHeader = .compact,
    currentDetent: Binding<PresentationDetent>,
    @ViewBuilder navigationAccessoryContent: @escaping () -> NavigationAccessoryContent = {
      EmptyView()
    },
    @ViewBuilder _ content: @escaping () -> Content
  ) {
    self.title = title
    self.onClose = onClose
    self.middleDetent = middleDetent
    self.headerStyle = headerStyle
    self._currentDetent = currentDetent
    self.content = content
    self.navigationAccessoryContent = navigationAccessoryContent
  }

  var header: some View {
    HStack(alignment: .top) {
      Text(title).hwText(.title)
      Spacer()
      navigationAccessoryContent()
        .padding(.trailing)
      CloseButton {
        onClose()
      }
    }.padding(16)
  }

  var body: some View {
    headedContent
      .onGeometryChange(for: CGFloat.self) {
        $0.size.height
      } action: {
        height = $0
      }
      // When the sheet is too short for its content, keep the title in place and clip the bottom.
      .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
      .sheetBackground()
      .presentationDetents(detents, selection: $currentDetent)
      .tappableDragIndicator($currentDetent, middle: middleDetent)
      .tracksSheetFrame()
      .presentationBackgroundInteraction(
        .enabled(upThrough: middleDetent)
      )
  }
}

extension SheetContents {
  /// Hidden while the sheet is minimized, where only its title fits, and fading in as it's pulled
  /// up from there.
  var minimizableContent: some View {
    let visibility = height.map { min(max(($0 - 90) / 40, 0), 1) } ?? 1
    return content()
      .opacity(visibility)
      .allowsHitTesting(visibility > 0)
      .accessibilityHidden(visibility == 0)
  }

  var detents: Set<PresentationDetent> {
    headerStyle == .large ? [.large] : [.large, middleDetent, minTitledDetentHeight]
  }

  var hasLargeTitle: Bool {
    switch headerStyle {
    case .compact: false
    case .growing: currentDetent == .large
    case .large: true
    }
  }

  /// On glass, the header is a toolbar the content scrolls on beneath.
  @ViewBuilder
  var headedContent: some View {
    if #available(iOS 26.0, *) {
      NavigationStack {
        VStack(spacing: Space.s) {
          if headerStyle == .growing && hasLargeTitle {
            Text(title).font(.title.bold()).multilineTextAlignment(.center)
              .padding(.horizontal)
              .transition(.opacity)
          }
          minimizableContent
        }
        .animation(.easeInOut(duration: 0.15), value: hasLargeTitle)
        .containerBackground(.clear, for: .navigation)
        .navigationTitle(title)
        .toolbarTitleDisplayMode(headerStyle == .large ? .inlineLarge : .inline)
        .toolbar {
          if headerStyle != .large {
            // Make title bigger and bolder than the inline default.
            ToolbarItem(placement: .principal) {
              Text(title).font(.title3.bold()).lineLimit(1)
                .opacity(hasLargeTitle ? 0 : 1)
            }
          }
          if NavigationAccessoryContent.self != EmptyView.self {
            ToolbarItem(placement: .topBarLeading) {
              navigationAccessoryContent()
            }
          }
          ToolbarItem(placement: .topBarTrailing) {
            CloseButton {
              onClose()
            }
          }
        }
      }
    } else {
      VStack(spacing: 0) {
        header
        minimizableContent
      }
      .ignoresSafeArea()
    }
  }
}

extension View {
  /// Glass where the system provides it, otherwise our own opaque background.
  @ViewBuilder
  func sheetBackground() -> some View {
    if #available(iOS 26.0, *) {
      self
    } else {
      self.presentationBackground(Color.hw_sheetBackground)
    }
  }
}

struct SheetContentsWithoutTitle<Content>: View where Content: View {
  var presentationDetents: Set<PresentationDetent> = [.large, .medium, minDetentHeight]
  @Binding var currentDetent: PresentationDetent

  @ViewBuilder
  var content: () -> Content

  var body: some View {
    VStack(spacing: 0) {
      content()
    }
    .padding(16)
    .sheetBackground()
    .tracksSheetFrame()
    .presentationDetents(presentationDetents, selection: $currentDetent)
    .presentationBackgroundInteraction(
      .enabled(upThrough: .medium)
    )
  }
}

/// A drag indicator that can also be tapped to resize the sheet.
struct TappableDragIndicator: ViewModifier {
  @Binding var detent: PresentationDetent
  var middle: PresentationDetent

  func body(content: Content) -> some View {
    content
      .presentationDragIndicator(.hidden)
      .overlay(alignment: .top) {
        Capsule()
          .fill(Color(uiColor: .tertiaryLabel))
          .frame(width: 36, height: 5)
          .padding(.top, 5)
          .frame(width: 120, height: 24, alignment: .top)
          .contentShape(Rectangle())
          // Only a swipe minimizes the sheet.
          .onTapGesture { detent = detent == middle ? .large : middle }
          .accessibilityElement()
          .accessibilityLabel("Resize sheet")
          .accessibilityAddTraits(.isButton)
      }
  }
}

extension View {
  func tappableDragIndicator(
    _ detent: Binding<PresentationDetent>, middle: PresentationDetent = .medium
  ) -> some View {
    modifier(TappableDragIndicator(detent: detent, middle: middle))
  }
}
