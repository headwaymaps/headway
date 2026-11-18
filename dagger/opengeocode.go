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
	opengeocodeCommit = "fb37490037742e3dd094b9a31c34517d0c79039f"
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

	pack := slimContainer("ca-certificates").
		WithFile("/usr/local/bin/open-geocode", opengeocodeBinaries().File("open-geocode"), dagger.ContainerWithFileOpts{Permissions: 0755}).
		WithMountedFile("/data/data.osm.pbf", h.OSMExport.File).
		WithExec([]string{"open-geocode", "pack", "build", "--input", "/data/data.osm.pbf", "--pack", "/output/pack"}).
		Directory("/output/pack")

	return DirectoryArtifact(h.Area+"-opengeocode", pack)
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
