# Geocoding conformance

`run` scores search, place lookup and reverse geocoding through the Pelias API
that www and iOS call, against the cases in `cases.json`.

```
tests/geocode/run                                  # the local stack, Seattle cases
tests/geocode/run --area planet https://maps.earth/pelias
```

A `must` case is something clients rely on; `run` exits 1 if any fails. A
`nice` case is quality we want and track, but don't block on.

## Updating OpenGeocode

Score the current version first, so the update has a before and after:

```
tests/geocode/run --save tests/geocode/results/og-<old commit>-seattle.tsv
```

Then bump `rev` in `services/geocoder/Cargo.toml`, which the Pack build reads
too. If og's
`src/builder/training/typed.rs` names a new typed queries release, update it in
`dagger/geocoder.go` and `bin/refresh-hosted-fixtures`, and run the latter on
the data host. Rebuild the Seattle Pack and the image, and restart the stack on
them:

```
bin/build builds/Seattle opengeocode
bin/build-images geocoder
bin/artifacts --pin builds/Seattle
bin/reset-services builds/Seattle
tests/geocode/run --compare tests/geocode/results/og-<old commit>-seattle.tsv \
    --save tests/geocode/results/og-<new commit>-seattle.tsv
```

Commit the new results file with the bump. After deploying, score the planet
too with `--area planet` against that deployment.

## Cases

Each case calls one endpoint (`autocomplete`, `place` or `reverse`) with the
query parameters in `in`, and passes when:

- the response has HTTP `status` (default 200),
- every object in `expected` matches one of the first `priorityThresh` results
  (default 1). Keys are Pelias properties, compared case-insensitively, plus
  `near: {lat, lon, meters}` for the result's distance from a point,
- and every `jq` expression in `assert` is true of the response.

`area` is `seattle` for cases the Seattle build can answer, or `planet`.
Several cases come from [pelias/docker](https://github.com/pelias/docker)'s
`projects/*/test_cases`, in the same shape.
