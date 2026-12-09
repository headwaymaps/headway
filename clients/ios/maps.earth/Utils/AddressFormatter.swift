//
//  AddressFormatter.swift
//  maps.earth
//
//  Created by Michael Kirk on 2/5/24.
//

import Contacts
import Foundation

struct AddressFormatter {
  /// Laid out the way addresses are in the place's country.
  func format(place: Place, includeCountry: Bool = false) -> String? {
    let address = CNMutablePostalAddress()

    if let houseNumber = place.housenumber {
      address.street = houseNumber
    }
    if let street = place.street {
      if address.street.isEmpty {
        address.street = street
      } else {
        address.street += " " + street
      }
    }
    if let locality = place.locality {
      address.city = locality
    }
    if let region = place.regionA ?? place.region {
      address.state = region
    }
    if let postalCode = place.postalcode {
      address.postalCode = postalCode
    }
    if let countryCode = place.countryCode {
      address.isoCountryCode = countryCode.lowercased()
    }
    if includeCountry, let country = place.country {
      address.country = country
    }
    let formatted =
      address.isoCountryCode == "us"
      ? Self.usFormat(address)
      : CNPostalAddressFormatter.string(from: address, style: .mailingAddress)
    return formatted.isEmpty ? nil : formatted
  }

  /// Like the system's, but "Seattle, WA 98122" rather than its mailing style's "Seattle WA 98122".
  private static func usFormat(_ address: CNPostalAddress) -> String {
    let regionLine = [address.state, address.postalCode].filter { !$0.isEmpty }
      .joined(separator: " ")
    let cityLine = [address.city, regionLine].filter { !$0.isEmpty }.joined(separator: ", ")
    return [address.street, cityLine, address.country].filter { !$0.isEmpty }
      .joined(separator: "\n")
  }
}
