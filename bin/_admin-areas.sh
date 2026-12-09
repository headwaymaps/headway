# Sourced: names the OpenGeocode admin areas releases.

# The release Pack builds read. Admin boundaries change slowly, so it stays put
# when the planet is bumped; move it to a newer release once that's published.
ADMIN_AREAS_RELEASE=admin-areas-2026-11-09

# The release bin/build-admin-areas makes from builds/planet's planet, and
# bin/publish-admin-areas publishes.
_planet_version=$(grep -E '^HEADWAY_PLANET_VERSION=' "$(git rev-parse --show-toplevel)/builds/planet/.env" | cut -d= -f2)
_planet_date=$(echo "$_planet_version" | grep -oE '[0-9]{6}$')
PLANET_ADMIN_AREAS_DATE="20${_planet_date:0:2}-${_planet_date:2:2}-${_planet_date:4:2}"
PLANET_ADMIN_AREAS_RELEASE="admin-areas-${PLANET_ADMIN_AREAS_DATE}"
unset _planet_version _planet_date
