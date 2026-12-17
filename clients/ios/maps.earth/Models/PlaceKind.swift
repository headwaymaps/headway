import Foundation

/// A kind of place that can be searched for by what it is, e.g. every trash can in view.
enum PlaceKind: String, CaseIterable {
  case trash
  case drinkingWater = "drinking-water"
  case bathroom
  case atm
  case recycling
  case postBox = "post-box"
  case parking
  case bikeParking = "bike-parking"
  case evCharging = "ev-charging"
  case playground
  case picnicArea = "picnic-area"
  case dogPark = "dog-park"

  /// The map tiles' name for it.
  var subclass: String {
    switch self {
    case .trash: "waste_basket"
    case .drinkingWater: "drinking_water"
    case .bathroom: "toilets"
    case .atm: "atm"
    case .recycling: "recycling"
    case .postBox: "post_box"
    case .parking: "parking"
    case .bikeParking: "bicycle_parking"
    case .evCharging: "charging_station"
    case .playground: "playground"
    case .picnicArea: "picnic_site"
    case .dogPark: "dog_park"
    }
  }

  /// What one of them is called.
  var name: String {
    switch self {
    case .trash: "Trash can"
    case .drinkingWater: "Water fountain"
    case .bathroom: "Bathroom"
    case .atm: "ATM"
    case .recycling: "Recycling"
    case .postBox: "Post box"
    case .parking: "Parking"
    case .bikeParking: "Bike parking"
    case .evCharging: "EV charging"
    case .playground: "Playground"
    case .picnicArea: "Picnic area"
    case .dogPark: "Dog park"
    }
  }

  var pluralName: String {
    switch self {
    case .trash: "Trash cans"
    case .drinkingWater: "Water fountains"
    case .bathroom: "Bathrooms"
    case .atm: "ATMs"
    case .recycling: "Recycling"
    case .postBox: "Post boxes"
    case .parking: "Parking"
    case .bikeParking: "Bike parking"
    case .evCharging: "EV charging"
    case .playground: "Playgrounds"
    case .picnicArea: "Picnic areas"
    case .dogPark: "Dog parks"
    }
  }

  /// What people call it, in English and Spanish, without accents.
  var terms: [String] {
    switch self {
    case .trash:
      [
        "trash",
        "trash can",
        "trash bin",
        "garbage",
        "garbage can",
        "garbage bin",
        "rubbish",
        "rubbish bin",
        "litter bin",
        "waste basket",
        "wastebasket",
        "bin",
        "basura",
        "bote de basura",
        "cubo de basura",
        "papelera",
      ]
    case .drinkingWater:
      [
        "water fountain",
        "drinking water",
        "drinking fountain",
        "fountain",
        "bubbler",
        "fuente",
        "fuente de agua",
        "agua potable",
        "bebedero",
      ]
    case .bathroom:
      [
        "bathroom",
        "restroom",
        "toilet",
        "public toilet",
        "public restroom",
        "washroom",
        "lavatory",
        "loo",
        "wc",
        "bano",
        "bano publico",
        "aseo",
      ]
    case .atm:
      [
        "atm",
        "cash machine",
        "cashpoint",
        "cajero",
        "cajero automatico",
      ]
    case .recycling:
      [
        "recycling",
        "recycling bin",
        "recycle",
        "recycle bin",
        "reciclaje",
      ]
    case .postBox:
      [
        "post box",
        "postbox",
        "mailbox",
        "mail box",
        "letter box",
        "letterbox",
        "buzon",
        "buzon de correos",
      ]
    case .parking:
      [
        "parking",
        "parking lot",
        "parking garage",
        "car park",
        "estacionamiento",
        "aparcamiento",
      ]
    case .bikeParking:
      [
        "bike parking",
        "bicycle parking",
        "bike rack",
        "bicycle rack",
        "aparcabicicletas",
        "estacionamiento de bicicletas",
      ]
    case .evCharging:
      [
        "ev charging",
        "ev charger",
        "ev charging station",
        "charging station",
        "car charger",
        "electric vehicle charging",
        "punto de carga",
        "estacion de carga",
        "cargador",
      ]
    case .playground:
      [
        "playground",
        "play area",
        "parque infantil",
        "juegos infantiles",
      ]
    case .picnicArea:
      [
        "picnic area",
        "picnic site",
        "picnic",
        "picnic table",
        "zona de picnic",
        "area de picnic",
        "merendero",
      ]
    case .dogPark:
      [
        "dog park",
        "dog run",
        "off leash",
        "off leash area",
        "parque para perros",
        "parque canino",
      ]
    }
  }

  var menuImageName: String { "MenuBadges/poi_\(self == .postBox ? "post" : subclass)" }

  private static let minimumPrefixLength = 3

  /// The kind that `text` names, or has started to.
  static func suggested(for text: String) -> PlaceKind? {
    let typed = normalize(text)
    return allCases.first { kind in
      kind.searchNames.contains {
        $0 == typed || (typed.count >= minimumPrefixLength && $0.hasPrefix(typed))
      }
    }
  }

  func isNamed(_ text: String) -> Bool {
    searchNames.contains(Self.normalize(text))
  }

  var searchNames: [String] {
    terms.flatMap { [$0, "\($0)s"] }
  }

  private static func normalize(_ text: String) -> String {
    text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}
