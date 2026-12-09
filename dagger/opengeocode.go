package main

import (
	"context"
	"dagger/headway/internal/dagger"
)

/**
 * OpenGeocode
 */

const (
	opengeocodeRepo   = "https://github.com/headwaymaps/open-geocode.git"
	opengeocodeCommit = "70ee4aa776d1560135b88401265ab83cb48554a7"
	opengeocodePort   = 8080
)

func opengeocodeBinaries() *dagger.Directory {
	source := dag.Git(opengeocodeRepo).Commit(opengeocodeCommit).Tree()
	return rustBinaries(source, ".", "--features", "tui")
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
		WithFile("/usr/local/bin/open-geocode", opengeocodeBinaries().File("open-geocode"), dagger.ContainerWithFileOpts{Permissions: 0755}).
		WithMountedFile("/data/data.osm.pbf", h.OSMExport.File)
	if h.OpenaddressesUrl != "" {
		container = container.WithMountedFile("/data/collection-global.zip", downloadFile(h.OpenaddressesUrl+"/openaddr-collected-global.zip"))
		command = append(command, "--openaddresses-zip", "/data/collection-global.zip")
	}
	pack := container.WithExec(command).Directory("/output/pack").
		// The build's download caches; serving doesn't read them.
		WithoutDirectory("admin-areas").
		WithoutDirectory("typed-queries")

	return DirectoryArtifact(h.Area+"-opengeocode", pack)
}

// OpengeocodeAdminAreas builds the worldwide admin areas asset that Pack builds take their enclosing areas from.
func (h *Headway) OpengeocodeAdminAreas(
	ctx context.Context,
	// The snapshot date as YYYY-MM-DD, which names the asset
	date string,
) *dagger.Directory {
	source := dag.Git(opengeocodeRepo).Commit(opengeocodeCommit).Tree()
	// The osmium install script needs trixie's Python.
	return WithAptPackages(dag.Container().From("debian:trixie-slim"), "build-essential", "cmake", "python3", "ca-certificates",
		"libboost-program-options-dev", "libbz2-dev", "libexpat1-dev", "liblz4-dev", "nlohmann-json3-dev", "zlib1g-dev").
		WithFile("/app/install_osmium.py", source.File("scripts/install_test_osmium.py")).
		WithExec([]string{"python3", "/app/install_osmium.py", "/opt/osmium"}).
		WithEnvVariable("PATH", "/opt/osmium/bin:${PATH}", dagger.ContainerWithEnvVariableOpts{Expand: true}).
		WithFile("/usr/local/bin/open-geocode", opengeocodeBinaries().File("open-geocode"), dagger.ContainerWithFileOpts{Permissions: 0755}).
		WithMountedFile("/data/planet.osm.pbf", h.OSMExport.File).
		WithExec([]string{"open-geocode", "areas", "build", "--input", "/data/planet.osm.pbf", "--output", "/output/admin-areas", "--date", date}).
		Directory("/output/admin-areas")
}

func (h *Headway) OpengeocodeInitContainer(ctx context.Context) *dagger.Container {
	return downloadContainer().
		WithFile("/app/init.sh", h.ServiceDir("opengeocode").File("init.sh"), dagger.ContainerWithFileOpts{Permissions: 0755}).
		WithDefaultArgs([]string{"/app/init.sh"})
}

func (h *Headway) OpengeocodeServeContainer(ctx context.Context) *dagger.Container {
	return slimContainer("ca-certificates", "curl").
		WithFile("/usr/local/bin/og", opengeocodeBinaries().File("og"), dagger.ContainerWithFileOpts{Permissions: 0755}).
		WithExposedPort(opengeocodePort).
		WithEntrypoint([]string{"/usr/local/bin/og"}).
		WithDefaultArgs([]string{"serve", "/data/pack", "--bind", "0.0.0.0:8080"})
}
