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
WWW_ASSETS = Path(__file__).parent.parent / "frontend" / "www-app" / "src" / "assets"
# The medallions grown, which www raises to point at the place being looked at.
WWW_SELECTED = WWW_ASSETS / "selected"
SELECTED_GROWTH = 1.875
# Medallions without their rings, for menus, which are white already.
WWW_MENU = WWW_ASSETS / "menu"
# Leaves room around a grown medallion for its tail.
SELECTED_REACH = 16
# How far below its center the tail ends.
TAIL_TIP = 14.2
# The places that can be searched for by kind.
WWW_PLACES = [
    "atm",
    "bicycle_parking",
    "charging_station",
    "dog_park",
    "drinking_water",
    "parking",
    "picnic_site",
    "playground",
    "post",
    "recycling",
    "toilets",
    "waste_basket",
]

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
        "fast_food": "restaurant",
        "burger": "burger_and_soda",
        "noodles": "noodles",
        "pizza": "pizza",
        "sandwich": "sandwich",
        "asian": "takeout",
        "chicken": "chicken",
        "tea": "teapot",
        "bubble_tea": "boba_cup",
        "sushi": "sushi",
        "taco": "taco",
        "bar": "bar",
        "beer": "beer",
        "bakery": "bakery",
        "ice_cream": "ice_cream",
        "butcher": "butcher",
        "alcohol_shop": "alcohol_shop",
    },
    "shopping": {
        "shop": "shopping_bag",
        "grocery": "grocery",
        "clothing_store": "clothing_store",
        "gift": "gift",
        "bicycle": "bicycle",
        "books": "open_book",
        "music": "music",
        "hairdresser": "hairdresser",
        "convenience": "storefront",
        "beauty": "lipstick",
        "cosmetics": "lipstick",
        "hardware": "hammer",
        "doityourself": "hammer_and_wrench",
        "stationery": "notebook_and_pen",
        "copyshop": "notebook_and_pen",
        "mobile_phone": "phone",
        "electronics": "laptop",
        "computer": "laptop",
        "furniture": "sofa",
        "bed": "sofa",
        "shoes": "low_shoe",
        "optician": "glasses",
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
        "sports_centre": "runner",
        "yoga": "lotus",
        "swimming": "swimming",
        "swimming_pool": "swimming",
        "tennis": "tennis",
        "basketball": "basketball",
        "baseball": "baseball",
        "soccer": "soccer",
        "american_football": "america_football",
        "shelter": "shelter",
        "recycling": "recycling",
    },
    "culture": {
        "museum": "museum",
        "art_gallery": "art_gallery",
        "artwork": "palette",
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
        "library": "open_book",
        "town_hall": "town_hall",
        "police": "police",
        "prison": "prison",
        "post": "envelope",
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
        "waste_basket": "waste_basket",
        "car": "car",
        "car_repair": "car_repair",
        "harbor": "harbor",
    },
    "transit": {
        "bus": "bus",
        "railway": "railway",
        "ferry_terminal": "ferry",
        "entrance": "entrance",
        "bicycle_rental": "bicycle_rental",
    },
    "driving": {
        "parking": "parking",
        "fuel": "fuel",
        "bicycle_parking": "bicycle",
        "charging_station": "bolt",
    },
}
# Squares are for getting around, circles for places to go.
SQUARE = {"transit", "driving"}

# Oversized to stay sharp on 3x screens. The style scales them back down by the same factor.
OVERSAMPLING = 1.6
MAP_SIZE = 32.5
CENTER = 13
RADIUS = 11.2
FACE = 9.6
GLYPH_SIZE = 12.6
# Maki's glyphs fill a 15 pixel box.
GLYPH_SCALE = GLYPH_SIZE / 15
# How far to move Maki's off-center glyphs, in its pixels.
NUDGES = {"butcher": (0.6, -2)}


def hole(x, y, radius):
    return f"M{x - radius:.2f} {y}a{radius} {radius} 0 1 0 {2 * radius:.2f} 0a{radius} {radius} 0 1 0 {-2 * radius:.2f} 0z"


def dot(x, y, radius):
    return ellipse(x, y, radius, radius)


def filled(path):
    return f'<path d="{path}"/>'


def pierced(path):
    """Filled, but for the shapes within it."""
    return f'<path fill-rule="evenodd" d="{path}"/>'


def line(width, path):
    return (
        f'<path d="{path}" fill="none" stroke="#fff" stroke-width="{width}" '
        'stroke-linecap="round" stroke-linejoin="round"/>'
    )


def athlete(head, torso, limbs):
    return filled(dot(*head, 1.5)) + line(2.6, torso) + line(1.45, limbs)


def ellipse(x, y, rx, ry):
    return f"M{x - rx:.2f} {y}a{rx} {ry} 0 1 1 {2 * rx:.2f} 0a{rx} {ry} 0 1 1 {-2 * rx:.2f} 0z"


def rounded_box(x, y, width, height, radius):
    across, down, corner = width - 2 * radius, height - 2 * radius, f"a{radius} {radius} 0 0 1"
    return (
        f"M{x + radius:.2f} {y}h{across:.2f}{corner} {radius} {radius}v{down:.2f}{corner} {-radius} {radius}"
        f"h{-across:.2f}{corner} {-radius} {-radius}v{-down:.2f}{corner} {radius} {-radius}z"
    )


def star(x, y, outer, inner):
    points = []
    for i in range(10):
        radius, angle = (inner if i % 2 else outer), i * math.pi / 5
        points.append(f"{x + radius * math.sin(angle):.2f} {y - radius * math.cos(angle):.2f}")
    return "M" + "L".join(points) + "z"


def rounded(path):
    """Filled, with its corners rounded off."""
    return f'<path d="{path}" stroke="#fff" stroke-width=".9" stroke-linejoin="round"/>'


def coffee_cup():
    cup = (
        "M1.9 3.4H11.1C10.8 5.9 10 8.9 9.1 10.3Q8.4 11.1 7.4 11.1"
        "H5.6Q4.6 11.1 3.9 10.3C3 8.9 2.2 5.9 1.9 3.4z"
    )
    handle = line(0.65, "M10.6 4.6C12.35 3.7 13.75 5.4 12.65 6.9C11.92 7.9 10.2 8.1 8.75 10.1")
    saucer = line(0.85, "M2.47 11.9H11.63")
    return filled(cup) + handle + saucer


def open_book():
    left = "M7.1 3.2C5.6 2.1 3.9 1.8 2.1 1.9V10.9C4 10.8 5.7 11.1 7.1 12z"
    right = "M7.9 3.2C9.4 2.1 11.1 1.8 12.9 1.9V10.9C11 10.8 9.3 11.1 7.9 12z"
    cover = line(1, "M.8 3.6V12.3C3.4 12 5.6 12.2 7.5 13.5C9.4 12.2 11.6 12 14.2 12.3V3.6")
    return filled(left + right) + cover


def burger_and_soda():
    seeds = dot(3, 4.5, 0.4) + dot(5, 3.6, 0.4) + dot(7, 4.5, 0.4)
    top_bun = pierced("M.4 6C.4 3.6 2.4 2.2 5 2.2S9.6 3.6 9.6 6z" + seeds)
    lettuce = filled(
        "M.3 7H9.7Q9.6 8 8.5 7.9Q7.8 7.8 7.3 7.4Q6.3 8.3 5 7.4Q3.7 8.3 2.7 7.4Q2.2 7.8 1.5 7.9Q.4 8 .3 7z"
    )
    patty = filled(rounded_box(0.3, 8.3, 9.4, 2, 0.9))
    bottom_bun = filled("M.5 11H9.5V11.6A1.7 1.7 0 0 1 7.8 13.3H2.2A1.7 1.7 0 0 1 .5 11.6z")
    burger = f'<g transform="translate(0 2.1) scale(.85)">{top_bun}{lettuce}{patty}{bottom_bun}</g>'
    cup = filled("M9.4 5.5H14.6L14 12.5A.9 .9 0 0 1 13.1 13.4H10.9A.9 .9 0 0 1 10 12.5z")
    lid = line(0.95, "M9.5 4.3H14.5")
    straw = line(0.85, "M12.4 4V2L10.7 1.3")
    return burger + cup + lid + straw


def teapot():
    body = "M4.2 5.4H10.4C11.5 6.4 12 7.7 12 9.1C12 10.8 11.2 12.2 10 13H4.6C3.4 12.2 2.6 10.8 2.6 9.1C2.6 7.7 3.1 6.4 4.2 5.4z"
    spout = "M3.4 11.4C1.9 10.8 1.7 9.4 1.5 8.1Q1.4 7.1 .2 6.6L1.5 5.4C2.8 5.9 3 7 3.4 8.2z"
    lid = "M4.3 4.85A3.1 2.3 0 0 1 10.3 4.85z" + dot(7.3, 2.15, 0.95)
    return filled(body) + filled(spout) + filled(lid) + line(1.2, "M11.2 6.7C13.2 5.8 14.4 6.8 14.2 8.3C14 9.9 12.7 10.9 11.3 11.2")


def boba_cup():
    cup = "M3.2 5.6H11.8L10.8 13.4A1.1 1.1 0 0 1 9.7 14.4H5.3A1.1 1.1 0 0 1 4.2 13.4z"
    pearls = [(6.3, 12.8), (8.7, 12.8), (5.2, 10.7), (7.5, 10.7), (9.8, 10.7), (8.6, 8.6)]
    lid = line(1.2, "M3.2 4.2H11.8")
    straw = line(1.5, "M8 4L9.1 .7")
    return pierced(cup + "".join(dot(x, y, 0.9) for x, y in pearls)) + lid + straw


def cyclist():
    wheels = line(1.2, dot(3.1, 10.8, 2.5) + dot(11.9, 10.8, 2.5))
    return filled(dot(10, 2, 1.5)) + wheels + line(1.6, "M8 4.4L5.2 7L7.6 8.6V11.6M8 4.4L9.6 6.3H11.7")


TEMPLE_ROOF = "M7.5 1.4L13.4 4.6H1.6z"


def museum():
    letter = "M4 11.4V6.9H5.8L7.5 9.2L9.2 6.9H11V11.4H9.5V9.2L7.5 11.7L5.5 9.2V11.4z"
    return rounded(TEMPLE_ROOF) + pierced(rounded_box(2.4, 5.9, 10.2, 6.3, 0.4) + letter) + line(1.4, "M1.8 13.5H13.2")


def town_hall():
    columns = "".join(rounded_box(x, 6.4, 2, 5.2, 0.4) for x in (2.4, 6.5, 10.6))
    return rounded(TEMPLE_ROOF) + filled(columns) + line(1.5, "M1.8 13.4H13.2")


def obelisk():
    return rounded("M7.5 .9L8.7 2.7L9.3 9.8H5.7L6.3 2.7z") + line(1.5, "M4.6 11.8H10.4M2.6 13.6H12.4")


def anchor():
    return line(1.5, dot(7.5, 2.7, 1.5) + "M7.5 4.2V13M4.9 6.6H10.1M1.8 9.2C2.2 11.8 4.6 13.2 7.5 13.2S12.8 11.8 13.2 9.2")


def t_shirt():
    return rounded("M5 1.9Q7.5 4.4 10 1.9L11.9 2.5L14.3 5.7L12.5 7.2L11.2 6.1V13.2H3.8V6.1L2.5 7.2L.7 5.7L3.1 2.5z")


def fish():
    body = (
        "M.9 8.2C1.8 5.2 4.2 3.8 6.6 3.8C8.6 3.8 10 4.9 11 6.4C11.8 5 12.8 4.2 13.8 4.1C14.5 4.1 14.5 4.8 14.2 5.4"
        "C13.4 7.2 13.4 9.2 14.2 11C14.5 11.6 14.5 12.3 13.8 12.3C12.8 12.2 11.8 11.4 11 10"
        "C10 11.5 8.6 12.6 6.6 12.6C4.2 12.6 1.8 11.2 .9 8.2z"
    )
    bubbles = dot(2.2, 3, 0.8) + dot(4, 1.5, 1)
    return pierced(body + dot(4, 7.2, 0.85)) + filled(bubbles)


def pencil():
    eraser = "M-2.7 -6.7V-7.3A1.4 1.4 0 0 1 -1.3 -8.7H1.3A1.4 1.4 0 0 1 2.7 -7.3V-6.7z"
    facets = (
        "M-2.7 -5.9H-1.25V2.9Q-1.95 3.9 -2.7 2.9zM-.75 -5.9H.75V2.9Q0 3.9 -.75 2.9z"
        "M1.25 -5.9H2.7V2.9Q1.95 3.9 1.25 2.9z"
    )
    point = "M-2.6 4.1Q-1.8 4.8 -1 4.1Q0 4.8 1 4.1Q1.8 4.8 2.6 4.1L.5 8.3Q0 9 -.5 8.3z"
    return f'<g transform="translate(7.5 7.5) rotate(45)">{filled(eraser + facets + point)}</g>'


def shopping_bag():
    bag = "M2.3 4.7H12.7L12.94 11.2H2.06z"
    bottom = "M2.04 11.75H12.96L13 13.1A.8 .8 0 0 1 12.2 13.9H2.8A.8 .8 0 0 1 2 13.1z"
    return filled(bag + bottom) + line(1.3, "M5 4.9V3.7A2.5 2.5 0 0 1 10 3.7V4.9")


def envelope():
    flap = "M1.9 3.4H13.1Q14.1 3.4 13.5 4L8.2 7.88Q7.5 8.48 6.8 7.88L1.5 4Q.9 3.4 1.9 3.4z"
    body = "M1 5L6.7 8.99Q7.5 9.59 8.3 8.99L14 5V10.6Q14 11.6 13 11.6H2Q1 11.6 1 10.6z"
    return filled(flap + body)


def storefront():
    awning = (
        "M2.7 1.4H12.3L14.2 5.2A1.68 1.6 0 0 1 10.85 5.2A1.68 1.6 0 0 1 7.5 5.2"
        "A1.68 1.6 0 0 1 4.15 5.2A1.68 1.6 0 0 1 .8 5.2z"
    )
    window = "M3.6 9H7.2V11.5H3.6z"
    door = "M8.8 9H11.3V13.7H8.8z"
    return filled(awning) + pierced("M2.1 7.7H12.9V13.7H2.1z" + window + door)


def lipstick():
    color = "M5.8 4.9V2.9Q5.8 2.2 6.4 1.8L8.4 .6Q9.2 .2 9.2 1.1V4.9z"
    return filled(color + "M5 5.8H10V7.6H5z" + rounded_box(4.2, 8.5, 6.6, 5.8, 0.8))


def palette():
    board = (
        "M7.5 1.3C3.6 1.3 .7 4 .7 7.5S3.5 13.7 7 13.7C8.4 13.7 9 12.8 8.7 11.8C8.4 10.6 9.1 9.8 10.4 9.8"
        "H12C13.5 9.8 14.3 8.7 14.3 7.3C14.3 3.8 11.4 1.3 7.5 1.3z"
    )
    return pierced(board + dot(3.8, 8.1, 1.1) + dot(5.1, 4.8, 1.1) + dot(8.7, 3.8, 1.1) + dot(11.6, 6.3, 1.1))


def hammer():
    head = "M11.4 .9H9.2V1.5H5.6C3.4 1.5 1.9 2.7 1.1 4.9C2.6 4.2 3.8 4.1 5.2 4.6H9.2V5.2H11.4z"
    return f'<g transform="rotate(45 7.5 7.5)">{filled(head)}{line(2.1, "M6.9 4V14.6")}</g>'


def hammer_and_wrench():
    jaws = "M6.2 -.4V1.8L7.5 2.6L8.8 1.8V-.4A2.75 2.75 0 0 1 8.6 4.5V6.9H6.4V4.5A2.75 2.75 0 0 1 6.2 -.4z"
    handle = "M6.4 10.1H8.6V13.9A1.1 1.1 0 0 1 6.4 13.9z"
    wrench = f'<g transform="translate(-1.2) rotate(-45 7.5 7.5)">{filled(jaws + handle)}</g>'
    return f'<g transform="translate(.8 1) scale(.88)"><g transform="translate(1.1)">{hammer()}</g>{wrench}</g>'


def notebook_and_pen():
    writing = "M3 4.2H7.8V5.2H3zM3 7H7.8V8H3zM3 9.8H6V10.8H3z"
    pen = "M11 2.4A1.3 1.3 0 0 1 13.6 2.4V3.4H11zM11 4.3H13.6V10.4L12.3 13.7L11 10.4z"
    return pierced(rounded_box(1.2, 1.2, 8.4, 12.6, 1.2) + writing) + filled(pen)


def phone():
    return pierced(rounded_box(3.7, 0.4, 7.6, 14.2, 1.6) + "M5 2.4H10V11.2H5z" + dot(7.5, 12.9, 0.7))


def laptop():
    screen = rounded_box(2, 2.2, 11, 8, 1) + "M3.3 3.5H11.7V8.9H3.3z"
    return pierced(screen) + filled("M.5 11.1H14.5V11.5A1.5 1.5 0 0 1 13 13H2A1.5 1.5 0 0 1 .5 11.5z")


def sofa():
    back = (
        "M2.8 5.5V4.2A1.8 1.8 0 0 1 4.6 2.4H10.4A1.8 1.8 0 0 1 12.2 4.2V5.5A2.3 2.3 0 0 0 10.8 7.6V8.2"
        "H4.2V7.6A2.3 2.3 0 0 0 2.8 5.5z"
    )
    seat = (
        "M.7 7.6A1.25 1.25 0 0 1 3.2 7.6V9.2H11.8V7.6A1.25 1.25 0 0 1 14.3 7.6V11.2A.9 .9 0 0 1 13.4 12.1"
        "H1.6A.9 .9 0 0 1 .7 11.2z"
    )
    return filled(back + seat) + line(1.3, "M2.8 12.4V13.3M12.2 12.4V13.3")


def low_shoe():
    lace = "l-.68 1.22a.25 .25 0 0 0 .44 .24l.68-1.22"
    upper = (
        "M.5 5.7Q.4 4.9 1.2 5C2.4 5.2 3 6 4 5.8Q4.8 5.6 5.4 4.8Q5.9 4.2 6.6 4.6"
        f"l.39 .22{lace}l.65 .37{lace}l.65 .37{lace}L10 6.5Q10.9 7 11.9 7.2C13.8 7.6 14.6 8.3 14.6 9.6H.5z"
    )
    sole = "M.3 10.1H14.8A1.1 1.1 0 0 1 13.7 11.2H1.4A1.1 1.1 0 0 1 .3 10.1z"
    return filled(upper + sole)


def takeout():
    box = "M1.9 5.9H13.1L11.6 13.3A1 1 0 0 1 10.6 14.1H4.4A1 1 0 0 1 3.4 13.3z"
    flaps = "M2.9 6.8L7.5 10.1L12.1 6.8L12 7.9L7.5 11.1L3 7.9z"
    return pierced(box + flaps) + line(1.1, "M6 6.2L8.6 .8M8.4 6.2L12.2 1.4")


def drumstick():
    meat = "M7.5 -.4C10.4 -.4 12 1.9 12 4.6C12 7.4 10.2 9.2 8.8 10.2H6.2C4.8 9.2 3 7.4 3 4.6C3 1.9 4.6 -.4 7.5 -.4z"
    shine = "M4.6 4.9C4.5 3 5.4 1.5 6.9 1.1L7.1 2C6 2.4 5.4 3.5 5.5 4.9z"
    bone = "M6.4 11H8.6V13.4H6.4z"
    knobs = dot(6.1, 14.1, 1.45) + dot(8.9, 14.1, 1.45)
    return f'<g transform="rotate(45 7.5 7.5)">{pierced(meat + shine)}{filled(bone)}{filled(knobs)}</g>'


def eyeglasses():
    lenses = dot(3.9, 8.6, 2.6) + dot(11.1, 8.6, 2.6)
    frame = "M6.5 8Q7.5 7.1 8.5 8M1.4 7.8L2.2 4.6Q2.4 3.9 3.2 3.9M13.6 7.8L12.8 4.6Q12.6 3.9 11.8 3.9"
    return line(1.35, lenses + frame)


def car_repair():
    body = (
        "M1 9.6A1.5 1.5 0 0 1 2.15 8.14L3.56 4.88A.5 .5 0 0 1 4 4.6H11A.5 .5 0 0 1 11.46 4.91L12.85 8.15"
        "A1.5 1.5 0 0 1 14 9.6V13.1H13V13.4A1 1 0 0 1 11 13.4V13.1H4V13.4A1 1 0 0 1 2 13.4V13.1H1z"
    )
    windshield = "M4.3 5.6H10.7L11.75 8.1H3.25z"
    headlights = dot(3, 10.6, 1) + dot(12, 10.6, 1)
    wrench = (
        "M1.3 .35A2.35 2.35 0 0 1 5.61 .6H9.39A2.35 2.35 0 0 1 13.7 .35H11.6L11 1.4L11.6 2.45H13.7"
        "A2.35 2.35 0 0 1 9.39 2.2H5.61A2.35 2.35 0 0 1 1.3 2.45H3.4L4 1.4L3.4 .35z"
    )
    car = f'<g transform="translate(.67 1.3) scale(.91)">{pierced(body + windshield + headlights)}</g>'
    return car + filled(wrench)


def headstone():
    stone = "M3.4 12.2V5.4A4.1 4.1 0 0 1 11.6 5.4V12.2z"
    inscription = "M5.4 5.2H9.6V6.3H5.4zM5.9 7.6H9.1V8.7H5.9z"
    grass = "M1.6 12.6L1.2 10.6M2.3 12.6V9.8M12.7 12.6V9.8M13.4 12.6L13.8 10.6"
    return pierced(stone + inscription) + line(1.4, "M1.6 13.5H13.4") + line(0.9, grass)


def washing_machine():
    controls = dot(4.3, 2.9, 0.7) + "M8 2.4H11.2V3.4H8z"
    water = "M4.6 8.6Q6 7.5 7.5 8.6T10.4 8.6A2.9 2.9 0 0 1 4.6 8.6z"
    bubbles = dot(7, 6.6, 0.6) + dot(8.8, 6.9, 0.45)
    return pierced(rounded_box(2, 0.8, 11, 13.4, 1.5) + controls + dot(7.5, 8.8, 3.9)) + filled(water + bubbles)


def playing_field():
    halfway = "M7.5 2.9V5.6M7.5 9.4V12.1" + dot(7.5, 7.5, 1.9)
    goals = "M.9 5.9H2.9V9.1H.9M14.1 5.9H12.1V9.1H14.1"
    return line(1.1, rounded_box(0.9, 2.9, 13.2, 9.2, 1.2) + halfway + goals)


def badge():
    shield = (
        "M7.5 .8C9 2.1 11 2.5 12.8 2.1C13.7 3.8 13.1 5 13.1 6.6C13.1 10.4 10.7 12.9 7.5 14.3"
        "C4.3 12.9 1.9 10.4 1.9 6.6C1.9 5 1.3 3.8 2.2 2.1C4 2.5 6 2.1 7.5 .8z"
    )
    return pierced(shield + star(7.5, 7.2, 3.4, 1.5))


def locked_bars():
    frame = "M2 1.5H13M2 13.5H13M2.6 1.5V13.5M12.4 1.5V13.5"
    bars = "M5.9 1.5V3.2M9.1 1.5V3.2M5.9 12.7V13.5M9.1 12.7V13.5"
    lock = pierced(rounded_box(4.9, 7.2, 5.2, 4.2, 0.9) + dot(7.5, 9.3, 0.75))
    shackle = line(1.1, "M6 7.2V6A1.5 1.5 0 0 1 9 6V7.2")
    return line(1.3, frame + bars) + lock + shackle


def tap():
    spout = line(2.4, "M13 4.8H6.2Q3.6 4.8 3.6 7.4")
    handle = line(1.4, "M9.2 4.4V1.6M7 1.4H11.4")
    drop = "M3.6 9.3C4.2 10.6 5.3 11.5 5.3 12.75A1.7 1.7 0 0 1 1.9 12.75C1.9 11.5 3 10.6 3.6 9.3z"
    return spout + handle + filled(drop)


def hoagie():
    top_bun = "M.4 6.6C.4 4.4 2 3.3 4.2 3.3H10.8C13 3.3 14.6 4.4 14.6 6.6z"
    scores = "".join(f"M{x} 5.6l1.1-1.5h1l-1.1 1.5z" for x in (3.6, 6.9, 10.2))
    lettuce = line(1.2, "M.9 8.1Q2 9.1 3.1 8.2T5.3 8.2T7.5 8.2T9.7 8.2T11.9 8.2T14.1 8.2")
    bottom_bun = filled("M.6 10H14.4C14.4 11.7 13.2 12.5 11.6 12.5H3.4C1.8 12.5 .6 11.7 .6 10z")
    return f'<g transform="rotate(-22 7.5 7.5)">{pierced(top_bun + scores)}{lettuce}{bottom_bun}</g>'


def leaping_dog():
    head = (
        "M9.2 2L10.4 3.4C11 3.4 11.5 3.6 11.9 4L13.5 4.4C13.9 4.5 14.1 4.8 14 5.2L13.7 6.4"
        "C13.6 6.8 13.2 6.9 12.8 6.8L11.6 6.7C11.1 7.1 10.9 7.6 10.9 8.2"
    )
    forelegs = "L13.2 8.9C14 9.2 13.8 10.3 13 10.2L10.6 10L12.1 11.6C12.6 12.3 11.7 13 11.1 12.5L8.7 10.7"
    belly = "C7.6 10.9 6.6 10.8 5.7 10.5"
    hind_legs = (
        "C5.4 11.2 4.9 11.8 4.2 12.2L2.6 13.1C1.8 13.5 1.2 12.6 1.8 12.1L3 11.1L1.3 11.4"
        "C.4 11.5 .3 10.4 1 10.2L2.6 9.7C2.6 8.6 2.9 7.7 3.6 7"
    )
    tail = "L2.5 4.6C2.2 3.8 3.2 3.4 3.6 4.1L4.9 6.2"
    back = "C6.2 6.3 7.4 6 8.3 5.2C8.4 4.1 8.6 3.1 9.2 2z"
    return filled(head + forelegs + belly + hind_legs + tail + back) + filled(dot(13.6, 1.9, 1.1))


def martini():
    glass = "M.6 2h13.8L8.2 8.8v3.8H11v1.1H4v-1.1h2.8V8.8zM2.8 3l4.7 5.1L12.2 3z"
    return glass + dot(8.7, 4.55, 1.3) + hole(8.7, 4.55, 0.5)


def beer_mug():
    foam = "M2.7 3H9.6V5.3H2.7z" + dot(2.7, 3.7, 1.6) + dot(4.8, 2.5, 1.8) + dot(7.5, 2.4, 1.9) + dot(9.6, 3.7, 1.6)
    spill = "M1.1 3.7H3.3V6.9A1.1 1.1 0 0 1 1.1 6.9z"
    mug = "M4.1 6.2H10.3V12.8A1.4 1.4 0 0 1 8.9 14.2H3.4A1.4 1.4 0 0 1 2 12.8V8.8A1.9 1.9 0 0 0 4.1 6.9z"
    handle = (
        "M10.2 7.2h1.6a2.2 2.2 0 0 1 2.2 2.2v1.2a2.2 2.2 0 0 1-2.2 2.2h-1.6"
        "v-1.4h1.4a1 1 0 0 0 1-1v-.8a1 1 0 0 0-1-1h-1.4z"
    )
    bubbles = hole(7.4, 8.2, 1) + hole(6.2, 10.6, 0.7) + hole(7.1, 12.5, 0.42)
    return foam + spill + mug + handle + bubbles


def pizza():
    crust = "M1.5 4.2C1 3.3 1.3 2.5 2.2 2.1C5.6 .5 9.4 .5 12.8 2.1C13.7 2.5 14 3.3 13.5 4.2C9.7 2.3 5.3 2.3 1.5 4.2z"
    slice = "M2.2 5.1C5.6 3.5 9.4 3.5 12.8 5.1L7.5 14.7z"
    return crust + slice + hole(5.2, 6.8, 1.15) + hole(8.6, 8.4, 1.15)


def taco():
    x, y, leaves = 7.5, 12.2, 7
    lettuce = f"M{x - 7.1:.2f} {y}"
    for leaf in range(1, leaves + 1):
        angle = math.pi * (1 - leaf / leaves)
        lettuce += f"A1.75 1.75 0 0 1 {x + 7.1 * math.cos(angle):.2f} {y - 8.2 * math.sin(angle):.2f}"
    lettuce += f"H{x + 6.2:.2f}A6.2 7 0 0 0 {x - 6.2:.2f} {y}z"
    shell = f"M{x - 5.4:.2f} {y}A5.4 6.1 0 0 1 {x + 5.4:.2f} {y}z"
    return lettuce + shell + hole(5.6, 10.2, 0.6) + hole(7.8, 8.4, 0.6) + hole(9.6, 10.6, 0.6)


def noodles():
    chopsticks = "M1.2 3.2L14.2 .5V1.5L1.2 4.2zM1.2 5L14.2 3.6V4.6L1.2 6z"
    strands = "".join(f"M{x} 1.6h1.1V8h-1.1z" for x in (3.2, 5.2, 7.2))
    bowl = "M.8 8.7H14.2C14.2 11 12.6 12.8 10.4 13.6V14.4H4.6V13.6C2.4 12.8 .8 11 .8 8.7z"
    return chopsticks + strands + bowl


PATHS = {
    "bar": martini(),
    "beer": beer_mug(),
    "noodles": noodles(),
    "pizza": pizza(),
    "taco": taco(),
    "bolt": "M9 .6L2.9 8.6h4L5.8 14.4l6.4-8.4H8.1z",
    # The Möbius loop, from https://commons.wikimedia.org/wiki/File:Recycle001.svg (public domain).
    "recycling": "M5.46 5.72L2.72 4.13L4.15 1.63C4.54 0.93 6.01 0.91 6.51 1.52L7.21 2.68z"
    "M3.24 9.54L1.78 9.54C1.21 9.48 0.28 8.32 0.84 7.27L1.48 6.19L0.48 5.61L3.64 5.61L5.24 8.35L4.24 7.81z"
    "M7.02 9.93L7.02 13.15L3.51 13.15C3.30 13.17 3.15 12.96 3.04 12.79C1.38 9.86 1.40 9.88 1.33 9.78C1.42 9.86 1.52 9.93 1.80 9.93z"
    "M13.11 9.93C13.47 9.90 13.52 9.80 13.62 9.75L11.85 12.86C11.77 13.01 11.62 13.15 11.40 13.15L9.44 13.15L9.44 14.29L7.85 11.57L9.44 8.82L9.44 9.93z"
    "M9.95 6.53L12.71 4.95L14.16 7.42C14.69 8.43 13.79 9.41 13.18 9.52L11.70 9.52z"
    "M6.91 1.27C6.80 1.12 6.57 0.93 6.36 0.90L10.06 0.90C10.27 0.90 10.46 0.97 10.55 1.14L11.51 2.83L12.47 2.29L10.91 4.99L7.79 4.99L8.73 4.43z",
    "cross": "M5.2 1h4.6v4.2H14v4.6H9.8V14H5.2V9.8H1V5.2h4.2z",
    "ice_cream": "M3.2 5.1A4.3 4.3 0 0 1 11.8 5.1A1.3 1.3 0 0 1 11.2 7.6A1.5 1.5 0 0 1 8.9 7.6"
    "A1.6 1.6 0 0 1 6.1 7.6A1.5 1.5 0 0 1 3.8 7.6A1.3 1.3 0 0 1 3.2 5.1z"
    "M4.5 9Q7.5 10.2 10.5 9Q11.3 8.8 10.9 9.5L8.1 14.3Q7.5 15.2 6.9 14.3L4.1 9.5Q3.7 8.8 4.5 9z",
    "music": "M4.4 2.6L12.4 1.4V11.1H11.1V4.2L5.7 5V12.3H4.4z"
    "M1.9 12.3a1.9 1.6 0 1 1 3.8 0a1.9 1.6 0 1 1-3.8 0z"
    "M8.6 11.1a1.9 1.6 0 1 1 3.8 0a1.9 1.6 0 1 1-3.8 0z",
    "dentist": "M4.5 1C2.4 1 1.2 2.6 1.2 4.6C1.2 6.5 2.3 7.6 2.6 9.3C2.8 10.6 2.8 11.6 3.1 12.7"
    "C3.6 14.5 6 14.4 6.3 12.6C6.5 11.3 6.4 9.9 7.5 9.9C8.6 9.9 8.5 11.3 8.7 12.6"
    "C9 14.4 11.4 14.5 11.9 12.7C12.2 11.6 12.2 10.6 12.4 9.3C12.7 7.6 13.8 6.5 13.8 4.6"
    "C13.8 2.6 12.6 1 10.5 1C9.2 1 8.7 1.9 7.5 1.9C6.3 1.9 5.8 1 4.5 1z",
    "dot": "M7.5 4.3a3.2 3.2 0 1 0 0 6.4a3.2 3.2 0 1 0 0-6.4z",
}


DRAWN = {
    **{name: filled(path) for name, path in PATHS.items()},
    "aquarium": fish(),
    "envelope": envelope(),
    "bicycle_rental": cyclist(),
    "boba_cup": boba_cup(),
    "burger_and_soda": burger_and_soda(),
    "cafe": coffee_cup(),
    "car_repair": car_repair(),
    "clothing_store": t_shirt(),
    "cemetery": headstone(),
    "drinking_water": tap(),
    "harbor": anchor(),
    "laundry": washing_machine(),
    "chicken": drumstick(),
    "glasses": eyeglasses(),
    "hammer": hammer(),
    "hammer_and_wrench": hammer_and_wrench(),
    "laptop": laptop(),
    "notebook_and_pen": notebook_and_pen(),
    "palette": palette(),
    "phone": phone(),
    "lipstick": lipstick(),
    "shopping_bag": shopping_bag(),
    "low_shoe": low_shoe(),
    "sofa": sofa(),
    "storefront": storefront(),
    "takeout": takeout(),
    "teapot": teapot(),
    "picnic_site": line(1.9, "M3.2 4.4H11.8M1.2 7.9H13.8") + line(1.6, "M5.4 4.6L3.4 11.3M9.6 4.6L11.6 11.3"),
    "monument": obelisk(),
    "museum": museum(),
    "open_book": open_book(),
    "pitch": playing_field(),
    "police": badge(),
    "prison": locked_bars(),
    "sandwich": hoagie(),
    "school": pencil(),
    "town_hall": town_hall(),
    "dog_park": leaping_dog(),
    "runner": athlete(
        (5.2, 2.2),
        "M7.3 5.5L8.2 8.2",
        "M6.8 4.9L4.9 6.6H2.7M7.5 4.8Q8.9 4.4 9.9 5L11.8 5.8"
        "M7.9 8.5L6.2 9.8Q5.6 10.3 5.6 11.2V13.6M8.5 8.5L9.2 10Q9.5 10.7 10.3 10.7H12.7",
    ),
    "tennis": athlete(
        (6.4, 3.6),
        "M6.9 7.1L6.6 9.2",
        "M7.4 6.6H9.6Q10.4 6.6 10.9 6.1L12 5M6.3 6.6Q4.9 6.9 4.5 8.2L4.1 9.7M6.1 9.5L4.9 13.6M7.2 9.5L7.9 13.6",
    )
    + line(0.8, "M12 5L12.4 3.9M11.4 2.1a1.4 1.75 15 1 1 2.8 .5a1.4 1.75 15 1 1-2.8-.5z"),
    "basketball": athlete(
        (7.2, 3.6),
        "M7.2 7.1V8.8",
        "M7.7 6.5H8.6Q9.3 6.5 9.7 6L11.4 3.8M6.7 6.5H5.9Q5.2 6.5 4.8 7L3.4 8.9M6.7 9.3L3.8 13.5M7.7 9.3L10.6 13.5",
    )
    + filled(dot(12.8, 1.8, 1.25)),
    "baseball": athlete(
        (8.6, 3.4),
        "M8.8 6.9L9.4 8.9",
        "M8.5 6.4H5.8Q5 6.4 4.5 5.7M9 9.2L7.9 10.9L4.8 14M9.8 9.2L12.1 14",
    )
    + line(0.95, "M4.4 5.2L6.1 1.1"),
    "golf": athlete(
        (5.2, 4.6),
        "M7.7 7.5L8.2 9.4",
        "M7.6 6.9L10.2 5Q10.9 4.5 11 3.8M7.8 9.7L6.6 13.6M8.7 9.7L9.3 11.2V13.6",
    )
    + line(0.7, "M11 3.5L4.5 1.1L4 2"),
    "soccer": athlete(
        (8.2, 2.2),
        "M8.2 5.7L7.8 8",
        "M7.7 5.1H5.6Q4.9 5.1 4.5 5.7L3.5 7.2M8.8 5.1L10.6 6.4L12.6 5.9"
        "M7.4 8.5L6.2 10.3L3.9 11.5M8.4 8.5L9.6 10.4L9.9 13.7",
    )
    + filled(dot(2, 13, 1.3)),
    "lotus": athlete(
        (7.5, 2.6),
        "M7.5 6.3V9",
        "M6.8 5.8Q5.2 6 4.6 7.6L3 10.2M8.2 5.8Q9.8 6 10.4 7.6L12 10.2",
    )
    + line(1.7, "M6.8 10.2L2.4 12.4Q6 13.4 8.6 12.8M8.2 10.2L12.6 12.4Q11 13 9.8 13"),
    "swimming": filled(dot(12.2, 6.5, 1.7))
    + line(2.2, "M4.2 8.5C5.8 8.3 7.2 7.6 8.6 6.9")
    + line(1.6, "M8.9 6.9C7.9 5.4 6.9 4.5 7.9 4.1L10.4 3")
    + line(1.3, "M.9 12C2 11 3.1 10.9 4.2 11.7S6.4 12.6 7.5 11.7S9.7 10.9 10.8 11.7S13 12.6 14.1 11.6"),
}


def color(category, lighter=0.0, hue_shift=0):
    hue, sat, light = COLORS[category]
    rgb = colorsys.hls_to_rgb((hue + hue_shift) % 360 / 360, min(max(light + lighter, 0), 1), sat)
    return "#" + "".join(f"{round(c * 255):02x}" for c in rgb)


def glyph(name):
    """The glyph's SVG shapes."""
    if name in DRAWN:
        return DRAWN[name]
    svg = (SPRITES / f"{name}_15.svg").read_text()
    paths = re.findall(r'<path[^>]*?\sd="([^"]+)"', svg)
    if not paths:
        raise SystemExit(f"{name}_15.svg has no paths")
    shapes = "".join(filled(re.sub(r"\s+", " ", path)) for path in paths)
    if name in NUDGES:
        x, y = NUDGES[name]
        return f'<g transform="translate({x} {y})">{shapes}</g>'
    return shapes


def disc(category, radius, dy=0.0, **attributes):
    rest = "".join(f' {key.replace("_", "-")}="{value}"' for key, value in attributes.items())
    if category in SQUARE:
        side, corner = 2 * radius * 0.95, radius * 0.42
        edge = CENTER - side / 2
        return f'<rect x="{edge:.2f}" y="{edge + dy:.2f}" width="{side:.2f}" height="{side:.2f}" rx="{corner:.2f}"{rest}/>'
    return f'<circle cx="{CENTER}" cy="{CENTER + dy:.2f}" r="{radius}"{rest}/>'


def tail(category, dy=0.0, **attributes):
    """A small bump in the collar, running smoothly into it."""
    rest = "".join(f' {key}="{value}"' for key, value in attributes.items())
    if category in SQUARE:
        x, y, slope = 4.9, RADIUS * 0.95, 0
    else:
        angle = math.radians(25)
        x, y, slope = RADIUS * math.sin(angle), RADIUS * math.cos(angle), math.tan(angle)
    path = (
        f"M{-x:.2f} {y:.2f}C{-x + 2:.2f} {y + 2 * slope:.2f} -1.5 {TAIL_TIP - 2.1:.2f} -.6 {TAIL_TIP - 0.5:.2f}"
        f"Q0 {TAIL_TIP + 0.5:.2f} .6 {TAIL_TIP - 0.5:.2f}C1.5 {TAIL_TIP - 2.1:.2f} {x - 2:.2f} {y + 2 * slope:.2f} {x:.2f} {y:.2f}z"
    )
    return f'<path transform="translate({CENTER} {CENTER + dy:.2f})" d="{path}"{rest}/>'


def enamel(category):
    return (
        '<defs><linearGradient id="enamel" x1="0" y1="0" x2="0" y2="1">'
        f'<stop offset="0" stop-color="{color(category, 0.14, 14)}"/>'
        f'<stop offset="1" stop-color="{color(category, -0.12, -14)}"/></linearGradient></defs>'
    )


def face(category, shapes):
    offset = CENTER - GLYPH_SIZE / 2
    return "\n".join([
        disc(category, FACE, fill="url(#enamel)"),
        f'<g fill="#fff" transform="translate({offset:.2f} {offset:.2f}) scale({GLYPH_SCALE:.3f})">{shapes}</g>',
    ])


def menu_icon(category, shapes):
    """Just the face, grown to where its ring would have ended."""
    reach = CENTER * FACE / RADIUS
    corner = CENTER - reach
    return "\n".join([
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{2 * CENTER}" height="{2 * CENTER}" viewBox="{corner:.2f} {corner:.2f} {2 * reach:.2f} {2 * reach:.2f}">',
        enamel(category),
        face(category, shapes),
        "</svg>",
        "",
    ])


def medallion(category, shapes, is_selected=False):
    scale = MAP_SIZE / (2 * CENTER) * (SELECTED_GROWTH if is_selected else OVERSAMPLING)
    reach = SELECTED_REACH if is_selected else CENTER
    size, corner = 2 * reach * scale, CENTER - reach

    return "\n".join([
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{size:g}" height="{size:g}" viewBox="{corner} {corner} {2 * reach} {2 * reach}">',
        enamel(category),
        disc(category, RADIUS + 0.6, 0.9, fill="#000", opacity="0.10"),
        disc(category, RADIUS + 0.2, 0.6, fill="#000", opacity="0.18"),
        tail(category, 0.6, fill="#000", opacity="0.18") if is_selected else "",
        disc(category, RADIUS, fill="#fff"),
        tail(category, fill="#fff") if is_selected else "",
        face(category, shapes),
        "</svg>",
        "",
    ])


def main():
    WWW_SELECTED.mkdir(exist_ok=True)
    WWW_MENU.mkdir(exist_ok=True)
    for old in [*SPRITES.glob("poi_*.svg"), *WWW_SELECTED.glob("*.svg"), *WWW_MENU.glob("*.svg")]:
        old.unlink()
    for category, places in PLACES.items():
        for place, name in places.items():
            (SPRITES / f"poi_{place}.svg").write_text(medallion(category, glyph(name)))
            selected = medallion(category, glyph(name), is_selected=True)
            (WWW_SELECTED / f"poi_{place}.svg").write_text(selected)
            if place in WWW_PLACES:
                (WWW_MENU / f"poi_{place}.svg").write_text(menu_icon(category, glyph(name)))
    for place in WWW_PLACES:
        (WWW_ASSETS / f"poi_{place}.svg").write_text((SPRITES / f"poi_{place}.svg").read_text())


if __name__ == "__main__":
    main()
