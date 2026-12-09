//
//  PlaceSearch.swift
//  maps.earth
//
//  Created by Michael Kirk on 2/15/24.
//

import Foundation
import SwiftUI

private let logger = FileLogger()

struct PlaceField: View {
  /// "From" or "To" for the trip's ends, for VoiceOver; a stop along the way is unlabeled.
  var label: String?
  @Binding var place: Place?
  @Binding var searchIsPresented: Bool

  var body: some View {
    Button(action: { searchIsPresented = true }) {
      Text(place?.name ?? "None").foregroundColor(.black)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, Space.xs)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
    }
    .buttonStyle(.borderless)
    .accessibilityLabel(label.map { "\($0): \(place?.name ?? "None")" } ?? place?.name ?? "None")
    .sheet(isPresented: $searchIsPresented) {
      PlaceSearchSheet(
        title: "Change Stop", placeholder: label ?? "Stop", isPresented: $searchIsPresented
      ) {
        place = $0
      }
    }
  }
}

/// Searches for a place to put in a trip.
struct PlaceSearchSheet: View {
  var title: String
  var placeholder: String
  @Binding var isPresented: Bool
  @StateObject var searchQueue = SearchQueue()
  var didSelectPlace: (Place) -> Void
  @State private var queryText: String = ""

  var body: some View {
    SheetContents(
      title: title, onClose: { isPresented = false }, headerStyle: .large,
      currentDetent: .constant(.large)
    ) {
      ScrollView {
        PlaceSearch(
          placeholder: placeholder,
          hasPendingQuery: searchQueue.hasPendingQuery,
          places: $searchQueue.mostRecentResults,
          queryText: $queryText,
          canPickCurrentLocation: true,
          didDismissSearch: { isPresented = false },
          didSubmitSearch: { isPresented = false },
          didSelectPlace: { newPlace in
            isPresented = false
            didSelectPlace(newPlace)
          }
        )
      }
    }
    .onChange(of: queryText) { newValue in
      searchQueue.textDidChange(newValue: newValue)
    }
  }
}

#Preview("long name") {
  PlaceField(
    label: "From", place: .constant(FixtureData.places[.santaLucia]),
    searchIsPresented: .constant(false))
}
#Preview("short name") {
  PlaceField(
    label: "To", place: .constant(FixtureData.places[.zeitgeist]),
    searchIsPresented: .constant(false))
}

#Preview("empty place field") {
  PlaceField(label: "From", place: .constant(nil), searchIsPresented: .constant(false))
}

#Preview("searching") {
  PlaceSearchSheet(
    title: "Change Stop", placeholder: "From", isPresented: .constant(true),
    searchQueue: SearchQueue(mostRecentResults: FixtureData.places.all)
  ) { _ in }
}
