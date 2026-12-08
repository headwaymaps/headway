#!/bin/bash
# Test geosearch (OpenGeocode) endpoints via frontend proxy

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/_test-lib.sh"

SEARCH_TEXT_URI=$(jq -rn --arg text "$SEARCH_TEXT" '$text | @uri')

echo "Testing Geosearch..."
echo ""

# Test 1: Autocomplete search
run_jq_test "autocomplete search" \
    "$HEADWAY_PUBLIC_URL/opengeocode/autocomplete?q=$SEARCH_TEXT_URI&focus=$START_LNG,$START_LAT" \
    '.features' \
    '.features | length > 0' \
    '.features[0].properties.name' \
    ".features[0].properties.name | test(\"$SEARCH_RESULT\"; \"i\")" \
    '.features[0].geometry.coordinates'

# Test 2: Reverse geocoding
run_jq_test "reverse geocoding" \
    "$HEADWAY_PUBLIC_URL/opengeocode/reverse?lat=$START_LAT&lon=$START_LNG" \
    '.features' \
    '.features | length > 0' \
    '.features[0].geometry.coordinates' \
    '.features[0].properties.name'

run_jq_test "Pelias autocomplete" \
    "$HEADWAY_PUBLIC_URL/geocode/v1/autocomplete?text=$SEARCH_TEXT_URI" \
    '.features | length > 0' \
    '.features[0].properties.gid'

gid=$(curl -fsS "$HEADWAY_PUBLIC_URL/geocode/v1/autocomplete?text=$SEARCH_TEXT_URI" | jq -r '.features[0].properties.gid')
encoded_gid=$(jq -rn --arg gid "$gid" '$gid | @uri')
run_jq_test "Pelias place lookup" \
    "$HEADWAY_PUBLIC_URL/geocode/v1/place?ids=$encoded_gid" \
    ".features[0].properties.gid == \"$gid\""

redirect=$(curl -sS -D - -o /dev/null "$HEADWAY_PUBLIC_URL/pelias/v1/autocomplete?text=x" | tr -d '\r')
if ! grep -q '^HTTP/[^ ]* 307 ' <<< "$redirect" || ! grep -qi '^location: .*/geocode/v1/autocomplete?text=x$' <<< "$redirect"; then
    echo "Pelias redirect failed: $redirect" >&2
    exit 1
fi

print_test_summary "Geosearch"
