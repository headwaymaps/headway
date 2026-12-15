#!/usr/bin/env python3
"""Draws the place medallions, assets/sprites/poi_*.svg, around Maki's glyphs.

The style draws the medallion of a place's subclass, or else its class, or else poi_default.
It lists them in maplibre-style/src/headway/pois.rs.
"""

import colorsys
import math
import re
from pathlib import Path

SPRITES = Path(__file__).parent / "assets" / "sprites"

# category: (hue, saturation, lightness of the enamel)
COLORS = {
    "health": (355, 0.85, 0.47),
    "food": (24, 1.00, 0.48),
    "shopping": (328, 0.80, 0.47),
    "outdoors": (118, 0.65, 0.34),
    "culture": (274, 0.64, 0.50),
    "civic": (32, 0.68, 0.36),
    "lodging": (184, 0.90, 0.32),
    "services": (205, 0.42, 0.42),
    "transit": (213, 0.92, 0.48),
    "driving": (228, 0.58, 0.47),
}

# category: {place: glyph, either Maki's or one of DRAWN}
PLACES = {
    "health": {
        "hospital": "cross",
        "clinic": "doctor",
        "doctors": "doctor",
        "dentist": "dentist",
        "pharmacy": "pharmacy",
        "veterinary": "veterinary",
        "fire_station": "fire-station",
    },
    "food": {
        "restaurant": "restaurant",
        "cafe": "cafe",
        "fast_food": "fast_food",
        "bar": "bar",
        "beer": "beer",
        "bakery": "bakery",
        "ice_cream": "ice_cream",
        "butcher": "butcher",
        "alcohol_shop": "alcohol_shop",
    },
    "shopping": {
        "shop": "shop",
        "grocery": "grocery",
        "clothing_store": "clothing_store",
        "gift": "gift",
        "bicycle": "bicycle",
        "books": "library",
        "music": "music",
        "hairdresser": "hairdresser",
    },
    "outdoors": {
        "park": "park",
        "garden": "garden",
        "campsite": "campsite",
        "picnic_site": "picnic_site",
        "playground": "playground",
        "dog_park": "dog_park",
        "golf": "golf",
        "pitch": "pitch",
        "sports_centre": "pitch",
        "yoga": "pitch",
        "swimming": "swimming",
        "swimming_pool": "swimming",
        "tennis": "tennis",
        "basketball": "basketball",
        "baseball": "baseball",
        "soccer": "soccer",
        "american_football": "america_football",
        "shelter": "shelter",
    },
    "culture": {
        "museum": "museum",
        "art_gallery": "art_gallery",
        "theatre": "theatre",
        "cinema": "cinema",
        "attraction": "attraction",
        "aquarium": "aquarium",
        "zoo": "zoo",
        "theme_park": "amusement_park",
        "stadium": "stadium",
        "castle": "castle",
        "monument": "monument",
    },
    "civic": {
        "school": "school",
        "college": "college",
        "library": "library",
        "town_hall": "town_hall",
        "police": "police",
        "prison": "prison",
        "post": "post",
        "cemetery": "cemetery",
        "place_of_worship": "place_of_worship",
        "christian": "religious_christian",
        "jewish": "religious_jewish",
        "muslim": "religious_muslim",
    },
    "lodging": {"lodging": "lodging"},
    "services": {
        "default": "dot",
        "bank": "bank",
        "atm": "bank",
        "laundry": "laundry",
        "toilets": "toilet",
        "drinking_water": "drinking_water",
    },
    "transit": {
        "bus": "bus",
        "railway": "railway",
        "ferry_terminal": "ferry",
        "harbor": "harbor",
        "entrance": "entrance",
        "bicycle_rental": "bicycle_rental",
    },
    "driving": {"parking": "parking", "fuel": "fuel", "car": "car"},
}
SQUARE = {"transit", "driving"}

# Oversized to stay sharp on 3x screens. The style scales them back down by the same factor.
OVERSAMPLING = 1.5
CENTER = 13
RADIUS = 11.2
FACE = 9.6
RAYS = 36
GLYPH_SIZE = 12.6
# Maki's glyphs fill a 15 pixel box.
GLYPH_SCALE = GLYPH_SIZE / 15
DRAWN = {
    "cross": "M5.2 1h4.6v4.2H14v4.6H9.8V14H5.2V9.8H1V5.2h4.2z",
    "dot": "M7.5 4.3a3.2 3.2 0 1 0 0 6.4a3.2 3.2 0 1 0 0-6.4z",
}


def color(category, lighter=0.0, saturation=1.0):
    hue, sat, light = COLORS[category]
    rgb = colorsys.hls_to_rgb(hue / 360, min(max(light + lighter, 0), 1), min(sat * saturation, 1))
    return "#" + "".join(f"{round(c * 255):02x}" for c in rgb)


def glyph(name):
    if name in DRAWN:
        return [DRAWN[name]]
    svg = (SPRITES / f"{name}_15.svg").read_text()
    paths = re.findall(r'<path[^>]*?\sd="([^"]+)"', svg)
    if not paths:
        raise SystemExit(f"{name}_15.svg has no paths")
    return [re.sub(r"\s+", " ", path) for path in paths]


def disc(category, radius, dy=0.0, **attributes):
    rest = "".join(f' {key.replace("_", "-")}="{value}"' for key, value in attributes.items())
    if category in SQUARE:
        side, corner = 2 * radius * 0.95, radius * 0.42
        edge = CENTER - side / 2
        return f'<rect x="{edge:.2f}" y="{edge + dy:.2f}" width="{side:.2f}" height="{side:.2f}" rx="{corner:.2f}"{rest}/>'
    return f'<circle cx="{CENTER}" cy="{CENTER + dy:.2f}" r="{radius}"{rest}/>'


def rays():
    reach = RADIUS * 1.5
    wedges = []
    for i in range(RAYS):
        start, end = (2 * math.pi * (i + offset) / RAYS for offset in (0, 0.5))
        wedges.append(
            f"M{CENTER} {CENTER}"
            f"L{CENTER + reach * math.cos(start):.2f} {CENTER + reach * math.sin(start):.2f}"
            f"L{CENTER + reach * math.cos(end):.2f} {CENTER + reach * math.sin(end):.2f}z"
        )
    return "".join(wedges)


def medallion(category, paths):
    size = 2 * CENTER * OVERSAMPLING
    offset = CENTER - GLYPH_SIZE / 2
    shapes = "".join(f'<path d="{path}"/>' for path in paths)

    def raised(fill, dy, opacity):
        return (
            f'<g fill="{fill}" opacity="{opacity}" '
            f'transform="translate({offset:.2f} {offset + dy:.2f}) scale({GLYPH_SCALE:.3f})">{shapes}</g>'
        )

    return "\n".join([
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{size:g}" height="{size:g}" viewBox="0 0 26 26">',
        "<defs>",
        '<linearGradient id="rim" x1="0" y1="0" x2="0" y2="1">'
        '<stop offset="0" stop-color="#ffffff"/>'
        f'<stop offset="0.5" stop-color="{color(category, 0.40, 0.7)}"/>'
        f'<stop offset="1" stop-color="{color(category, 0.12, 0.8)}"/></linearGradient>',
        '<radialGradient id="enamel" cx="0.5" cy="0.28" r="0.8">'
        f'<stop offset="0" stop-color="{color(category, 0.13)}"/>'
        f'<stop offset="0.55" stop-color="{color(category)}"/>'
        f'<stop offset="1" stop-color="{color(category, -0.15)}"/></radialGradient>',
        '<linearGradient id="gloss" x1="0" y1="0" x2="0" y2="1">'
        '<stop offset="0" stop-color="#fff" stop-opacity="0.45"/>'
        '<stop offset="1" stop-color="#fff" stop-opacity="0.04"/></linearGradient>',
        f'<clipPath id="face">{disc(category, FACE)}</clipPath>',
        "</defs>",
        disc(category, RADIUS + 0.6, 0.9, fill="#000", opacity="0.10"),
        disc(category, RADIUS + 0.2, 0.6, fill="#000", opacity="0.18"),
        disc(category, RADIUS, fill=color(category, -0.18)),
        disc(category, RADIUS - 0.4, fill="url(#rim)"),
        disc(category, FACE + 0.2, fill=color(category, -0.20)),
        disc(category, FACE, fill="url(#enamel)"),
        '<g clip-path="url(#face)">',
        f'<path d="{rays()}" fill="#fff" opacity="0.13"/>',
        f'<ellipse cx="{CENTER}" cy="5.6" rx="10.5" ry="6" fill="url(#gloss)"/>',
        "</g>",
        raised(color(category, -0.26), 0.7, 0.75),
        raised("#fff", 0, 1),
        "</svg>",
        "",
    ])


def main():
    for old in SPRITES.glob("poi_*.svg"):
        old.unlink()
    for category, places in PLACES.items():
        for place, name in places.items():
            (SPRITES / f"poi_{place}.svg").write_text(medallion(category, glyph(name)))


if __name__ == "__main__":
    main()
