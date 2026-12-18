//
//  CloseButton.swift
//  maps.earth
//
//  Created by Michael Kirk on 3/11/24.
//

import SwiftUI

struct SheetButton: View {
  var action: () -> Void
  /// The bare glyph, like "xmark".
  var systemName: String

  var body: some View {
    Button(action: action) {
      SheetButtonLabel(systemName: systemName)
    }
  }
}

/// The face of a button in a sheet's header.
struct SheetButtonLabel: View {
  /// The bare glyph, like "xmark".
  var systemName: String

  var body: some View {
    if #available(iOS 26.0, *) {
      // The sheet's toolbar puts it on glass.
      Image(systemName: systemName)
    } else {
      // Copied from ShareLink
      let width: CGFloat = 32
      ZStack {
        Circle().frame(width: width - 2)
        Image(systemName: "\(systemName).circle.fill")
          .resizable()
          .aspectRatio(contentMode: .fill)
          .frame(width: width, height: width)
          .tint(.hw_sheetCloseBackground)
      }.tint(Color.hw_sheetCloseForeground)
    }
  }
}

struct CloseButton: View {
  var action: () -> Void

  var body: some View {
    SheetButton(action: action, systemName: "xmark")
  }
}
