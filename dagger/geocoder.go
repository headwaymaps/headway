package main

import (
	"context"
	"dagger/headway/internal/dagger"
	"fmt"
	"regexp"
	"strings"
)

/**
 * Geocoder
 */

const (
	// The parser training data the pinned og names, as bin/refresh-hosted-fixtures hosts it.
	// og downloads it from GitHub when this names another version.
	// Keep in sync with bin/refresh-hosted-fixtures and og's src/builder/training/typed.rs.
	opengeocodeTypedQueries = "typed-queries-2026-11.tsv.zst"
)

var opengeocodePin = regexp.MustCompile(`(?m)^open-geocode = \{ git = "([^"]+)", rev = "([0-9a-f]{40})" \}$`)

// opengeocodeSource is the og commit that services/geocoder/Cargo.toml pins, so the Pack matches its reader.
func (h *Headway) opengeocodeSource(ctx context.Context) *dagger.Directory {
	// For development, build a checkout (not a symlink) at services/geocoder/open-geocode:
	// return h.ServiceDir("geocoder/open-geocode")
	manifest, err := h.ServiceDir("geocoder").File("Cargo.toml").Contents(ctx)
	if err != nil {
		panic(fmt.Sprintf("reading services/geocoder/Cargo.toml: %v", err))
	}
	pin := opengeocodePin.FindStringSubmatch(manifest)
	if pin == nil {
		panic("services/geocoder/Cargo.toml must pin open-geocode by git and rev")
	}
	return dag.Git(pin[1]).Commit(pin[2]).Tree()
}

func (h *Headway) opengeocodeBinaries(ctx context.Context) *dagger.Directory {
	return rustBinaries(h.opengeocodeSource(ctx), ".")
}

// OpengeocodePack builds the geocoding Pack for the area from its OSM extract.
func (h *Headway) OpengeocodePack(ctx context.Context) *Artifact {
	if h.OSMExport == nil || h.OSMExport.File == nil {
		panic("Headway.OSMExport.File must be set to build an OpenGeocode Pack")
	}

	if h.AdminAreasRelease == "" {
		panic("Headway.AdminAreasRelease must be set to build an OpenGeocode Pack")
	}

	adminAreas := h.BuildFixturesUrl + "/admin-areas/" + h.AdminAreasRelease
	command := []string{"open-geocode", "pack", "build", "--input", "/data/data.osm.pbf", "--pack", "/output/pack", "--admin-areas", adminAreas}
	container := slimContainer("ca-certificates").
		WithFile("/usr/local/bin/open-geocode", h.opengeocodeBinaries(ctx).File("open-geocode"), dagger.ContainerWithFileOpts{Permissions: 0755}).
		WithMountedFile("/data/data.osm.pbf", h.OSMExport.File).
		WithFile("/output/pack/typed-queries/"+opengeocodeTypedQueries, downloadFile(h.BuildFixturesUrl+"/"+opengeocodeTypedQueries))
	if h.IsPlanetBuild {
		// The planet needs all 2 GB, so fetch it with wget's retries and dagger's cache.
		container = container.WithDirectory("/output/pack/admin-areas", downloadAdminAreas(ctx, adminAreas))
	}
	if h.OpenaddressesUrl != "" {
		container = container.WithMountedFile("/data/collection-global.zip", downloadFile(h.OpenaddressesUrl+"/openaddr-collected-global.zip"))
		command = append(command, "--openaddresses-zip", "/data/collection-global.zip", "--covers", "planet")
	}
	pack := container.WithExec(command).
		// Serving mounts the Pack read-only, so it can't write this itself.
		WithExec([]string{"open-geocode", "pack", "places", "--pack", "/output/pack"}).
		Directory("/output/pack").
		Filter(dagger.DirectoryFilterOpts{Include: []string{"CURRENT", "generations/*/pack.ogp", "generations/*/pack.ogp.places"}})

	return DirectoryArtifact(h.Area+"-opengeocode", pack)
}

// downloadAdminAreas fetches a published admin areas release, laid out as og's download cache.
func downloadAdminAreas(ctx context.Context, url string) *dagger.Directory {
	sums, err := downloadFile(url + "/SHA256SUMS").Contents(ctx)
	if err != nil {
		panic(fmt.Sprintf("reading %s/SHA256SUMS: %v", url, err))
	}
	release := dag.Directory()
	for _, line := range strings.Split(strings.TrimSpace(sums), "\n") {
		fields := strings.Fields(line)
		if len(fields) != 2 {
			panic(fmt.Sprintf("unexpected line in %s/SHA256SUMS: %q", url, line))
		}
		name := strings.TrimPrefix(fields[1], "*")
		if strings.HasSuffix(name, ".report.json") {
			continue
		}
		release = release.WithFile(name, downloadFile(url+"/"+name))
	}
	return release
}

func (h *Headway) BuildPlanetAdminAreas(
	ctx context.Context,
	// The snapshot date as YYYY-MM-DD, which names the asset
	date string,
) *dagger.Directory {
	source := h.opengeocodeSource(ctx)
	// The osmium install script needs trixie's Python.
	return WithAptPackages(dag.Container().From("debian:trixie-slim"), "build-essential", "cmake", "python3", "ca-certificates",
		"libboost-program-options-dev", "libbz2-dev", "libexpat1-dev", "liblz4-dev", "nlohmann-json3-dev", "zlib1g-dev").
		WithFile("/app/install_osmium.py", source.File("scripts/install_test_osmium.py")).
		WithExec([]string{"python3", "/app/install_osmium.py", "/opt/osmium"}).
		WithEnvVariable("PATH", "/opt/osmium/bin:${PATH}", dagger.ContainerWithEnvVariableOpts{Expand: true}).
		WithFile("/usr/local/bin/open-geocode", h.opengeocodeBinaries(ctx).File("open-geocode"), dagger.ContainerWithFileOpts{Permissions: 0755}).
		WithMountedFile("/data/planet.osm.pbf", h.OSMExport.File).
		WithExec([]string{"open-geocode", "areas", "build", "--input", "/data/planet.osm.pbf", "--output", "/output/admin-areas", "--date", date}).
		Directory("/output/admin-areas")
}

func (h *Headway) GeocoderInitContainer(ctx context.Context) *dagger.Container {
	return downloadContainer().
		WithFile("/app/init.sh", h.ServiceDir("geocoder").File("init.sh"), dagger.ContainerWithFileOpts{Permissions: 0755}).
		WithFile("/app/init_place_details.sh", h.ServiceDir("geocoder").File("init_place_details.sh"), dagger.ContainerWithFileOpts{Permissions: 0755}).
		WithDefaultArgs([]string{"/app/init.sh"})
}

func (h *Headway) GeocoderServeContainer(ctx context.Context) *dagger.Container {
	serverBin := h.rustWorkspaceBinaries("services/geocoder").File("geocoder")
	return slimContainer().
		WithExec([]string{"adduser", "--disabled-login", "geocoder", "--gecos", ""}).
		WithUser("geocoder").
		WithFile("/usr/local/bin/geocoder", serverBin, dagger.ContainerWithFileOpts{Permissions: 0755}).
		WithExposedPort(8000).
		WithEnvVariable("RUST_LOG", "info").
		WithEntrypoint([]string{"/usr/local/bin/geocoder"})
}
