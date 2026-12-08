# Sourced: names the OpenGeocode admin areas release that bin/build-admin-areas
# makes from builds/planet's planet and that Pack builds read.

_planet_version=$(grep -E '^HEADWAY_PLANET_VERSION=' "$(git rev-parse --show-toplevel)/builds/planet/.env" | cut -d= -f2)
_planet_date=$(echo "$_planet_version" | grep -oE '[0-9]{6}$')
ADMIN_AREAS_DATE="20${_planet_date:0:2}-${_planet_date:2:2}-${_planet_date:4:2}"
ADMIN_AREAS_RELEASE="admin-areas-${ADMIN_AREAS_DATE}"
unset _planet_version _planet_date
