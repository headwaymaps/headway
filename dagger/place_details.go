package main

import (
	"context"
	"dagger/headway/internal/dagger"
	"fmt"
	"strings"
)

/**
 * Place details, from Wikidata
 */

const wikidataDumpsUrl = "https://dumps.wikimedia.org/wikidatawiki/entities"

func (h *Headway) placeDetailsContainer(packages ...string) *dagger.Container {
	builder := h.rustWorkspaceBinaries("services/geocoder").File("build-place-details")
	return slimContainer(append(packages, "libssl3", "ca-certificates")...).
		WithFile("/usr/local/bin/build-place-details", builder, dagger.ContainerWithFileOpts{Permissions: 0755})
}

// The features tagged with a Wikidata item, in osmium's OPL format.
func (o *OSMExport) wikidataPlaces() *dagger.File {
	return slimContainer("osmium-tool").
		WithMountedFile("/data/data.osm.pbf", o.File).
		WithExec([]string{"osmium", "tags-filter", "--omit-referenced", "--output-format", "opl,add_metadata=false",
			"--output", "/places.opl", "/data/data.osm.pbf", "nwr/wikidata"}).
		File("/places.opl")
}

// PlaceDetails builds the details the geocoder serves for the area's places.
func (h *Headway) PlaceDetails(ctx context.Context) *Artifact {
	if h.WikidataRelease == "" {
		panic("Headway.WikidataRelease must be set to build place details")
	}

	release := h.BuildFixturesUrl + "/wikidata/" + h.WikidataRelease + ".geomedea"
	command := []string{"build-place-details", "area", "--places", "/data/places.opl", "--output", "/place-details.sqlite"}
	container := h.placeDetailsContainer().
		WithMountedFile("/data/places.opl", h.OSMExport.wikidataPlaces())
	if h.IsPlanetBuild {
		container = container.WithMountedFile("/data/release.geomedea", downloadFile(release))
		command = append(command, "file", "/data/release.geomedea")
	} else {
		bbox, err := h.BBox(ctx)
		if err != nil {
			panic(fmt.Errorf("failed to get bounding box: %w", err))
		}
		command = append(command, "bbox", release)
		command = append(command, strings.Fields(bbox.SpaceSeparated())...)
	}
	return FileArtifact(h.Area+"-place-details", "sqlite", container.WithExec(command).File("/place-details.sqlite"))
}

// BuildPlanetWikidata builds the worldwide place details that area builds take
// theirs from: the Wikidata items the planet's places are tagged with.
func (h *Headway) BuildPlanetWikidata(
	ctx context.Context,
	// The dump's date as YYYY-MM-DD
	date string,

	// A copy of the dump to use rather than download.
	// +optional
	dump *dagger.File,
) *dagger.File {
	if dump == nil {
		day := strings.ReplaceAll(date, "-", "")
		dump = downloadFile(fmt.Sprintf("%s/%s/wikidata-%s-all.json.bz2", wikidataDumpsUrl, day, day))
	}
	bash := func(script string) []string {
		return []string{"bash", "-c", "set -o pipefail; " + script}
	}
	return h.placeDetailsContainer("osmium-tool", "lbzip2").
		WithMountedFile("/data/planet.osm.pbf", h.OSMExport.File).
		WithExec([]string{"osmium", "tags-filter", "--output", "/tagged.osm.pbf", "/data/planet.osm.pbf", "nwr/wikidata"}).
		WithExec(bash("osmium add-locations-to-ways --keep-member-nodes --output-format opl,add_metadata=false /tagged.osm.pbf | "+
			"build-place-details places --staging /staging.sqlite")).
		WithMountedFile("/data/dump.json.bz2", dump).
		WithExec(bash("lbzip2 -dc /data/dump.json.bz2 | build-place-details items --staging /staging.sqlite")).
		WithExec(bash("lbzip2 -dc /data/dump.json.bz2 | build-place-details names --staging /staging.sqlite")).
		WithExec([]string{"build-place-details", "release", "--staging", "/staging.sqlite", "--output", "/release.geomedea"}).
		File("/release.geomedea")
}
