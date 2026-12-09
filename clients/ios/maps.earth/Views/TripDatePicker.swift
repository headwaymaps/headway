//
//  TripDatePicker.swift
//  maps.earth
//
//  Created by Michael Kirk on 4/24/24.
//

import SwiftUI

struct TripDatePicker: View {

  @State
  var date: Date
  @State
  var oldDate: Date

  @Binding
  var mode: TripDateMode
  @State
  var oldMode: TripDateMode

  init(mode: Binding<TripDateMode>) {
    self._mode = mode
    self.oldMode = mode.wrappedValue
    switch mode.wrappedValue {
    case .departNow:
      let now = Date.now
      self.date = now
      self.oldDate = now
    case .departAt(let date):
      self.date = date
      self.oldDate = date
    case .arriveBy(let date):
      self.date = date
      self.oldDate = date
    }
  }

  var body: some View {
    VStack {
      Picker("When", selection: Binding(get: { mode.kind }, set: { mode = $0.mode(at: date) })) {
        Text("Leave Now").tag(TripDateMode.Kind.departNow)
        Text("Leave At").tag(TripDateMode.Kind.departAt)
        Text("Arrive By").tag(TripDateMode.Kind.arriveBy)
      }
      .pickerStyle(.segmented)
      .padding(.horizontal)
      .padding(.bottom, -16)
      Spacer()
      DatePicker(
        "",
        selection: $date,
        displayedComponents: [.hourAndMinute, .date]
      )
      .datePickerStyle(.wheel)
      .onChange(of: mode) { newValue in
        // Avoid unnecessary UI churn
        guard !oldMode.sameMode(newValue) else {
          return
        }

        print("mode changed")
        oldMode = newValue
        let now = Date.now
        if case .departNow = newValue, now.minutesSince1970 != date.minutesSince1970 {
          date = now
          oldDate = now
        }
      }
      .onChange(of: date) { newValue in
        print("date changed")
        switch mode {
        case .departNow:
          // Avoid Unneccessary UI churn
          guard oldDate.minutesSince1970 != newValue.minutesSince1970 else {
            return
          }
          mode = .departAt(newValue)
        case .departAt(_):
          mode = .departAt(newValue)
        case .arriveBy(_):
          mode = .arriveBy(newValue)
        }
        oldDate = newValue
      }
      Spacer()
    }
  }
}

enum TripDateMode: Equatable {
  case departNow
  case departAt(Date)
  case arriveBy(Date)

  enum Kind {
    case departNow
    case departAt
    case arriveBy

    /// The mode of this kind, leaving or arriving at `date`.
    func mode(at date: Date) -> TripDateMode {
      switch self {
      case .departNow: .departNow
      case .departAt: .departAt(date)
      case .arriveBy: .arriveBy(date)
      }
    }
  }

  var kind: Kind {
    switch self {
    case .departNow: .departNow
    case .departAt: .departAt
    case .arriveBy: .arriveBy
    }
  }

  func sameMode(_ other: Self) -> Bool {
    kind == other.kind
  }
}

extension Date {
  var minutesSince1970: Int {
    Int(self.timeIntervalSince1970 / 60)
  }
}

#Preview("Depart Now") {
  TripDatePicker(mode: .constant(.departNow))
}

#Preview("Depart At") {
  TripDatePicker(mode: .constant(.departAt(Date.now)))
}

#Preview("Arrive By") {
  TripDatePicker(mode: .constant(.arriveBy(Date.now)))
}
