#!/bin/bash

set -xe
set -o pipefail

PLACE_DETAILS=/place-details/place-details.sqlite

function extract_place_details() {
    zstd -d -f -o "${PLACE_DETAILS}.partial"
    mv "${PLACE_DETAILS}.partial" "$PLACE_DETAILS"
}

if [ -f "$PLACE_DETAILS" ]; then
    echo "Nothing to do, already have place details."
elif [ -f "${PLACE_DETAILS_ARTIFACT_SOURCE_PATH}" ]; then
    echo "Extracting existing artifact."
    extract_place_details < "$PLACE_DETAILS_ARTIFACT_SOURCE_PATH"
elif [ -n "${PLACE_DETAILS_ARTIFACT_URL}" ]; then
    echo "Downloading and extracting artifact."
    wget --tries=100 -O- "$PLACE_DETAILS_ARTIFACT_URL" | extract_place_details
else
    echo "No place details artifact available."
    exit 1
fi
