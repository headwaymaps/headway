//
//  SheetContent.swift
//  maps.earth
//
//  Created by Michael Kirk on 3/15/24.
//

import SwiftUI

struct SheetContents<Content, NavigationAccessoryContent>: View
where Content: View, NavigationAccessoryContent: View {
  var title: String
  var onClose: () -> Void
  /// Between full height and minimized: where the map can still be used.
  var middleDetent: PresentationDetent = .medium
  @Binding var currentDetent: PresentationDetent

  @ViewBuilder
  var content: () -> Content

  @ViewBuilder
  var navigationAccessoryContent: () -> NavigationAccessoryContent

  init(
    title: String,
    onClose: @escaping () -> Void,
    middleDetent: PresentationDetent = .medium,
    currentDetent: Binding<PresentationDetent>,
    @ViewBuilder navigationAccessoryContent: @escaping () -> NavigationAccessoryContent = {
      EmptyView()
    },
    @ViewBuilder _ content: @escaping () -> Content
  ) {
    self.title = title
    self.onClose = onClose
    self.middleDetent = middleDetent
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
      // When the sheet is too short for its content, keep the title in place and clip the bottom.
      .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
      .sheetBackground()
      .presentationDetents([.large, middleDetent, minDetentHeight], selection: $currentDetent)
      .tappableDragIndicator($currentDetent, middle: middleDetent)
      .tracksSheetTop()
      .presentationBackgroundInteraction(
        .enabled(upThrough: middleDetent)
      )
  }
}

extension SheetContents {
  /// On glass, the header is a toolbar the content scrolls on beneath.
  @ViewBuilder
  var headedContent: some View {
    if #available(iOS 26.0, *) {
      NavigationStack {
        content()
          .containerBackground(.clear, for: .navigation)
          .navigationTitle(title)
          .toolbarTitleDisplayMode(.inlineLarge)
          .toolbar {
            if NavigationAccessoryContent.self != EmptyView.self {
              // Before the title, like Apple Maps' share button.
              ToolbarItem(placement: .largeTitle) {
                HStack(spacing: Space.m) {
                  // The same size as the close button, across the sheet's top.
                  navigationAccessoryContent()
                    .font(.system(size: 17, weight: .medium))
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                  Text(title).font(.largeTitle.bold()).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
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
        content()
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
    .tracksSheetTop()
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
