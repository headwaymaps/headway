//! Places, picked by how they rank among their neighbors.

use super::ITALIC;
use crate::*;

/// How much larger than life the medallions are in the sprite sheet, to stay sharp on 3x screens.
const MEDALLION_OVERSAMPLING: f64 = 1.6;

/// How much bigger medallions are from zoom 17 on. Clients grow the ones they draw to match.
const CLOSE_UP_GROWTH: f64 = 1.25;

/// How much bigger than the rest, and how many pixels higher, clients draw the medallion of the place being looked at.
const SELECTED_GROWTH: f64 = 1.875;
const SELECTED_RISE: f64 = 33.3;

/// The label color of each kind of place, and the classes and subclasses with a medallion of their own.
/// The medallions come from generate-medallions.py.
fn categories() -> [(Color, &'static [&'static str]); 10] {
    [
        (
            hex!(0xb01224),
            &[
                "hospital",
                "clinic",
                "doctors",
                "dentist",
                "pharmacy",
                "veterinary",
                "fire_station",
            ],
        ),
        (
            hex!(0xb54a00),
            &[
                "restaurant",
                "cafe",
                "fast_food",
                "bar",
                "beer",
                "bakery",
                "ice_cream",
                "butcher",
                "alcohol_shop",
            ],
        ),
        (
            hex!(0xa81762),
            &[
                "shop",
                "grocery",
                "clothing_store",
                "gift",
                "bicycle",
                "books",
                "music",
                "hairdresser",
                "convenience",
                "beauty",
                "cosmetics",
                "hardware",
                "doityourself",
                "stationery",
                "copyshop",
                "mobile_phone",
                "electronics",
                "computer",
                "furniture",
                "bed",
                "shoes",
                "optician",
            ],
        ),
        (
            hex!(0x1f7019),
            &[
                "park",
                "garden",
                "campsite",
                "picnic_site",
                "playground",
                "dog_park",
                "golf",
                "pitch",
                "sports_centre",
                "yoga",
                "swimming",
                "swimming_pool",
                "tennis",
                "basketball",
                "baseball",
                "soccer",
                "american_football",
                "shelter",
                "recycling",
            ],
        ),
        (
            hex!(0x6a2ba6),
            &[
                "museum",
                "art_gallery",
                "artwork",
                "theatre",
                "cinema",
                "attraction",
                "aquarium",
                "zoo",
                "theme_park",
                "stadium",
                "castle",
                "monument",
            ],
        ),
        (
            hex!(0x7a4a12),
            &[
                "school",
                "college",
                "library",
                "town_hall",
                "police",
                "prison",
                "post",
                "cemetery",
                "place_of_worship",
                "christian",
                "jewish",
                "muslim",
            ],
        ),
        (hex!(0x05666b), &["lodging"]),
        (
            hex!(0x3f5f75),
            &[
                "bank",
                "atm",
                "laundry",
                "toilets",
                "drinking_water",
                "waste_basket",
                "car",
                "car_repair",
                "harbor",
            ],
        ),
        (
            hex!(0x0a56b8),
            &[
                "bus",
                "railway",
                "ferry_terminal",
                "entrance",
                "bicycle_rental",
            ],
        ),
        (
            hex!(0x35479f),
            &["parking", "fuel", "bicycle_parking", "charging_station"],
        ),
    ]
}

/// The cuisines with a medallion of their own, by medallion.
const CUISINES: [(&str, &[&str]); 11] = [
    (
        "asian",
        &[
            "asian",
            "chinese",
            "cantonese",
            "dim_sum",
            "sichuan",
            "taiwanese",
        ],
    ),
    ("bubble_tea", &["bubble_tea"]),
    ("burger", &["burger"]),
    ("chicken", &["chicken", "fried_chicken", "wings"]),
    ("ice_cream", &["ice_cream", "gelato", "frozen_yogurt"]),
    ("noodles", &["noodle", "pho", "ramen", "vietnamese"]),
    ("pizza", &["pizza"]),
    ("sandwich", &["sandwich"]),
    ("sushi", &["sushi"]),
    ("taco", &["mexican", "taco", "tex-mex"]),
    ("tea", &["tea"]),
];

/// Adds the places, the most important last so that they claim their space first.
pub(super) fn add_layers(style: &mut Style, pois: &SourceLayer) {
    let mut place = labels(style);
    place
        .symbol(pois, "poi_stop")
        .minzoom(16.0)
        .filter(Filter::any([
            Filter::eq("subclass", "bus_stop"),
            Filter::eq("subclass", "tram_stop"),
        ]));
    place
        .symbol(pois, "poi_ranked")
        .minzoom(14.0)
        .filter(Filter::expression(expr!([
            "all",
            ["<=", ["get", "rank"], (max_rank())],
            [">=", ["zoom"], (min_zoom())]
        ])));
    place
        .symbol(pois, "poi_transit")
        .minzoom(12.0)
        .filter(
            Filter::point()
                .and(Filter::ne("subclass", "tram_stop"))
                .and(Filter::any([
                    Filter::class_in(["railway", "ferry_terminal"]),
                    Filter::eq("subclass", "bus_station"),
                ])),
        )
        .text_optional(true);
    // Clients filter it to what was searched for, and show it.
    place
        .symbol(pois, "searched_poi")
        .minzoom(14.0)
        .filter(Filter::point())
        .icon_size(
            zoom![14.0 => 0.6, 16.0 => 1.0, 16.5 => 1.0, 17.0 => CLOSE_UP_GROWTH]
                .map(|size| size / MEDALLION_OVERSAMPLING),
        )
        .icon_allow_overlap(true)
        .icon_ignore_placement(true)
        .text_optional(true)
        .hidden();
}

/// Adds the name of the place being looked at, over everything so that it claims its space first.
/// Clients filter it to the place, show it, and raise the place's medallion on a tail above it.
pub(super) fn add_selected_layer(style: &mut Style, pois: &SourceLayer) {
    labels(style)
        .symbol(pois, "selected_poi")
        .minzoom(14.0)
        .filter(Filter::point())
        // Unseen, it keeps other places out from under the raised medallion.
        .icon_opacity(0.0)
        .icon_size(
            zoom![16.5 => 1.0, 17.0 => CLOSE_UP_GROWTH]
                .map(|size| size * SELECTED_GROWTH / MEDALLION_OVERSAMPLING),
        )
        .icon_offset([
            0.0,
            -SELECTED_RISE * MEDALLION_OVERSAMPLING / SELECTED_GROWTH,
        ])
        .text_opacity(1.0)
        .icon_allow_overlap(true)
        .text_offset([0.0, 0.5])
        .text_translate([0.0, 0.0])
        .text_optional(true)
        .hidden();
}

fn labels(style: &mut Style) -> SymbolLayerFactory<'_> {
    style.symbol_factory(|label| {
        label
            .icon_image(icon())
            .icon_size(
                zoom![16.5 => 1.0, 17.0 => CLOSE_UP_GROWTH]
                    .map(|size| size / MEDALLION_OVERSAMPLING),
            )
            .text_font(ITALIC)
            .text_max_width(9.0)
            .text_size(12.0)
            .text_field("{name}")
            .text_anchor(Anchor::Top)
            .text_offset([0.0, 1.3])
            // Makes way for the medallion growing.
            .text_translate(zoom![16.5 => [0.0, 0.0], 17.0 => [0.0, 4.0]])
            .text_color(label_color())
            .text_halo(hex!(0xffffff), 1.0)
            .text_halo_blur(0.5)
            .symbol_sort_key(expr!(["get", "rank"]))
            .icon_opacity(unless_selected())
            .text_opacity(unless_selected());
    })
}

/// Clients set the `selected` state of the place whose medallion they raise, to hide the one left behind.
fn unless_selected() -> Expression {
    expr!(["case", ["==", ["feature-state", "selected"], true], 0, 1])
}

/// How many places to draw in a neighborhood, about 400 m across, at each zoom.
fn max_rank() -> Expression {
    expr!(["step", ["zoom"], 2, 15, 4, 16, 12, 17, 40, 18, 1000])
}

/// The zoom a place waits for, however well it ranks.
fn min_zoom() -> Expression {
    expr!([
        "match",
        ["get", "class"],
        "park",
        ["case", ["has", "major"], 15, 16],
        "parking",
        16,
        ["entrance", "toilets", "drinking_water"],
        17,
        // Drawn by layers of their own.
        ["bus", "railway", "ferry_terminal"],
        100,
        0
    ])
}

/// The medallion of what an eatery serves, or else of the place's subclass, or else its class.
fn icon() -> Expression {
    let medallion = |field: &str, otherwise: Expression| {
        let places = categories().into_iter().flat_map(|(_, places)| places);
        Expression::op(
            Operator::Match,
            [
                expr!(["get", field]),
                Expression::array(places.map(|place| Expression::from(*place))),
                expr!(["concat", "poi_", ["get", field]]),
                otherwise,
            ],
        )
    };
    let place = medallion("subclass", medallion("class", "poi_default".into()));
    let mut dishes = vec![expr!(["get", "cuisine"])];
    for (medallion, cuisines) in CUISINES {
        dishes.push(Expression::array(
            cuisines.iter().map(|cuisine| (*cuisine).into()),
        ));
        dishes.push(format!("poi_{medallion}").into());
    }
    dishes.push(place.clone());
    Expression::op(
        Operator::Match,
        [
            expr!(["get", "class"]),
            expr!(["restaurant", "fast_food", "cafe"]),
            Expression::op(Operator::Match, dishes),
            place,
        ],
    )
}

/// A shade of the place's medallion, dark enough to read.
fn label_color() -> Expression {
    let shade = |field: &str, otherwise: Expression| {
        let mut operands = vec![expr!(["get", field])];
        for (color, places) in categories() {
            operands.push(Expression::array(
                places.iter().map(|place| (*place).into()),
            ));
            operands.push(color.into());
        }
        operands.push(otherwise);
        Expression::op(Operator::Match, operands)
    };
    shade("subclass", shade("class", hex!(0x3f5f75).into()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::Path;

    #[test]
    fn every_place_has_a_medallion() {
        let sprites = Path::new(env!("CARGO_MANIFEST_DIR")).join("../assets/sprites");
        let places = categories().into_iter().flat_map(|(_, places)| places);
        let dishes = CUISINES.iter().map(|(medallion, _)| medallion);
        for place in places.chain(dishes).chain(&["default"]) {
            let sprite = sprites.join(format!("poi_{place}.svg"));
            assert!(sprite.exists(), "{} is missing", sprite.display());
        }
    }
}
