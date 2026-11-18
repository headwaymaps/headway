#!/bin/bash

set -xe
set -o pipefail

PACK_DIR=/data/pack
EXTRACT_DIR=/data/pack.extract

function extract_pack() {
    rm -fr "$EXTRACT_DIR"
    mkdir "$EXTRACT_DIR"
    tar --zstd -x -f - -C "$EXTRACT_DIR"
    mv "$EXTRACT_DIR" "$PACK_DIR"
}

if [ -d "$PACK_DIR" ]; then
    echo "Nothing to do, already have opengeocode pack."
elif [ -f "${OPENGEOCODE_ARTIFACT_SOURCE_PATH}" ]; then
    echo "Extracting existing artifact."
    extract_pack < "$OPENGEOCODE_ARTIFACT_SOURCE_PATH"
elif [ -n "${OPENGEOCODE_ARTIFACT_URL}" ]; then
    echo "Downloading and extracting artifact."
    wget --tries=100 -O- "$OPENGEOCODE_ARTIFACT_URL" | extract_pack
else
    echo "No opengeocode artifact available."
    exit 1
fi
