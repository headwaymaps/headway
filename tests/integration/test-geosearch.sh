#!/bin/bash
# Test geosearch (Pelias or OpenGeocode) endpoints via frontend proxy

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/_test-lib.sh"

SEARCH_TEXT_URI=$(jq -rn --arg text "$SEARCH_TEXT" '$text | @uri')

echo "Testing Geosearch..."
echo ""

run_jq_test "autocomplete search" \
    "$HEADWAY_PUBLIC_URL/pelias/v1/autocomplete?text=$SEARCH_TEXT_URI&focus.point.lat=$START_LAT&focus.point.lon=$START_LNG" \
    '.features | length > 0' \
    '.features[0].properties.gid' \
    ".features[0].properties.name | test(\"$SEARCH_RESULT\"; \"i\")" \
    '.features[0].geometry.coordinates'

run_jq_test "reverse geocoding" \
    "$HEADWAY_PUBLIC_URL/pelias/v1/reverse?point.lat=$START_LAT&point.lon=$START_LNG" \
    '.features | length > 0' \
    '.features[0].geometry.coordinates' \
    '.features[0].properties.name'

gid=$(curl -fsS "$HEADWAY_PUBLIC_URL/pelias/v1/autocomplete?text=$SEARCH_TEXT_URI" | jq -r '.features[0].properties.gid')
encoded_gid=$(jq -rn --arg gid "$gid" '$gid | @uri')
run_jq_test "place lookup" \
    "$HEADWAY_PUBLIC_URL/pelias/v1/place?ids=$encoded_gid" \
    ".features[0].properties.gid == \"$gid\""

print_test_summary "Geosearch"
