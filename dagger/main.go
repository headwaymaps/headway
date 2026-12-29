// Headway mapping stack build system
//
// This Dagger module builds the Headway mapping stack, which consists of:
//
// - Map tiles for the tileserver
// - Routing graphs for Valhalla (car/bike/walking) and OpenTripPlanner (transit)
// - An OpenGeocode Pack for address search
// - Container images for all services (web UI, APIs, databases)
//
// The build system processes OpenStreetMap data, GTFS transit feeds, and other
// geographic data sources to create a complete mapping solution for a given area.

package main

import (
	"context"
	"dagger/headway/internal/dagger"
	"encoding/json"
	"fmt"
	"slices"
	"strconv"
	"strings"
	"time"

	"golang.org/x/sync/errgroup"
	"golang.org/x/sync/semaphore"
)

type Headway struct {
	Area             string
	OSMExport        *OSMExport
	TransitConfigDir *dagger.Directory
	GTFSSecrets      *dagger.Secret
	// How many CPU-heavy steps run at once, across map and transit builds.
	MaxConcurrentBuilds int
	// The repository root.
	RepoDir       *dagger.Directory
	IsPlanetBuild bool
	Countries     string
	// Which side an extract's roads drive on. A planet build takes each road's
	// side from its country instead.
	DrivingSide DrivingSide
	// Elevation tiles to use rather than download, as bin/build-elevation writes them.
	Elevation *dagger.Directory
	// Where bin/refresh-hosted-fixtures and bin/publish-elevation publish to.
	BuildFixturesUrl string
	// Where a planet build downloads OpenAddresses from.
	OpenaddressesUrl string
	// The OpenGeocode admin areas release under BuildFixturesUrl, as bin/publish-admin-areas publishes it.
	AdminAreasRelease string
	// Where terrain.mbtiles and landcover.mbtiles are downloaded from, rather than headway-data.
	TilesUrl string
	// Where the GTFS feed-extents index is downloaded from, rather than headway-data.
	GtfsIndexUrl string

	// Limits how many CPU-heavy steps run at once, across map and transit builds.
	buildSlots *semaphore.Weighted
}

type DrivingSide string

const (
	Right DrivingSide = "RIGHT"
	Left  DrivingSide = "LEFT"
)

// The value of Valhalla's data_processing.default_drive_on_right.
func (s DrivingSide) valhallaDriveOnRight() string {
	if s == Left {
		return "False"
	}
	return "True"
}

// An Artifact is a build output together with the name it gets published
// under.
type Artifact struct {
	// What the artifact is, e.g. "Seattle-valhalla".
	Stem string
	// YYYY-MM-DD, the UTC day this artifact was built on, stamped into its
	// published name.
	//
	// Set when the Artifact is constructed rather than when the build publishes
	// it, so an artifact that comes back out of dagger's cache keeps the day it
	// was really built on instead of picking up today's. It's a string because
	// that's what dagger can serialize across a function boundary, which is
	// what makes that work.
	Date string
	// Everything after the hash, without the leading dot, e.g. "tar.zst"
	Ext string

	File      *dagger.File
	Directory *dagger.Directory
}

func FileArtifact(stem string, ext string, file *dagger.File) *Artifact {
	return &Artifact{Stem: stem, Date: buildDate(), Ext: ext, File: file}
}

func DirectoryArtifact(stem string, directory *dagger.Directory) *Artifact {
	return &Artifact{Stem: stem, Date: buildDate(), Directory: directory}
}

// extension extended to ".zst" for a file, ".tar.zst" for a directory.
func (a *Artifact) Compress() *Artifact {
	if a.Directory != nil {
		if a.File != nil {
			panic("Artifact cannot have both File and Directory set")
		}
		return &Artifact{Stem: a.Stem, Date: a.Date, Ext: join(".", a.Ext, "tar.zst"), File: compressDir(a.Directory)}
	}
	if a.File == nil {
		panic("Artifact must have either File or Directory set")
	}
	return &Artifact{Stem: a.Stem, Date: a.Date, Ext: join(".", a.Ext, "zst"), File: compressFile(a.File)}
}

// AddTo adds the artifact to dir under its content addressed name. Only a file
// artifact can be added: a directory has no single stream of bytes to hash, so
// compress it first.
func (a *Artifact) AddTo(ctx context.Context, dir *dagger.Directory) (*dagger.Directory, error) {
	name, err := a.contentHashedName(ctx)
	if err != nil {
		return nil, err
	}
	return dir.WithFile(name, a.File), nil
}

// build forces the artifact to actually be produced, rather than left as a
// lazy dagger query.
func (a *Artifact) build(ctx context.Context) error {
	var err error
	if a.File != nil {
		_, err = a.File.Sync(ctx)
	} else {
		_, err = a.Directory.Sync(ctx)
	}
	if err != nil {
		return fmt.Errorf("failed to build %s: %w", a.name(), err)
	}
	return nil
}

// buildDate is the day something is built on (YYYY-MM-DD), in UTC so the day
// boundary doesn't depend on where the build runs.
//
// Constructing an Artifact freezes it in, which is what a producer inside a
// cached dagger function wants: reuse the cached artifact, reuse its date. A
// caller that instead wants today no matter what - BuildTransit, keying the
// GTFS download - must be `+cache="never"`, or dagger freezes the date at
// whatever day it first ran.
func buildDate() string {
	return time.Now().UTC().Format("2006-01-02")
}

// build the artifacts concurrently. Each artifact's span sits below the
// group's - those overlap, so they explain where the group's time went without
// adding up to it.
func (h *Headway) buildAll(ctx context.Context, artifacts []*Artifact) error {
	ctx, span := startStep(ctx, "building artifacts")
	defer span.End()

	group, groupCtx := errgroup.WithContext(ctx)
	for _, artifact := range artifacts {
		group.Go(func() error {
			return h.withBuildSlot(groupCtx, func() error {
				ctx, span := startStep(groupCtx, artifact.stepName())
				defer span.End()
				return artifact.build(ctx)
			})
		})
	}
	return group.Wait()
}

const defaultMaxConcurrentBuilds = 3

// initBuildSlots must run before an entry point starts any concurrent work.
func (h *Headway) initBuildSlots() {
	if h.buildSlots != nil {
		return
	}
	limit := h.MaxConcurrentBuilds
	if limit <= 0 {
		limit = defaultMaxConcurrentBuilds
	}
	h.buildSlots = semaphore.NewWeighted(int64(limit))
}

// withBuildSlot runs f once one of the MaxConcurrentBuilds slots is free.
func (h *Headway) withBuildSlot(ctx context.Context, f func() error) error {
	if err := h.buildSlots.Acquire(ctx, 1); err != nil {
		return err
	}
	defer h.buildSlots.Release(1)
	return f()
}

func (a *Artifact) name() string {
	return join(".", join("-", a.Stem, a.Date), a.Ext)
}

// contentHashedName is <stem>-<date>-<hash>.<ext>, e.g.
// "Seattle-valhalla-2026-08-19-2f1c9ab7.tar.zst"
func (a *Artifact) contentHashedName(ctx context.Context) (string, error) {
	if a.File == nil {
		return "", fmt.Errorf("cannot content hash directory artifact %q: compress it first", a.name())
	}
	if a.Date == "" {
		return "", fmt.Errorf("artifact %q has no build date set", a.name())
	}
	hash, err := contentHash(ctx, a.File)
	if err != nil {
		return "", fmt.Errorf("failed to hash %s: %w", a.name(), err)
	}
	name := join("-", a.Stem, a.Date, hash)
	return join(".", name, a.Ext), nil
}

// join non-empty parts with separator
func join(separator string, parts ...string) string {
	return strings.Join(slices.DeleteFunc(parts, func(s string) bool { return s == "" }), separator)
}

type Bbox struct {
	Left   float64
	Bottom float64
	Right  float64
	Top    float64
}

func (b *Bbox) CommaSeparated() string {
	// west, south, east, north
	return fmt.Sprintf("%f,%f,%f,%f", b.Left, b.Bottom, b.Right, b.Top)
}

func (b *Bbox) SpaceSeparated() string {
	// west, south, east, north
	return fmt.Sprintf("%f %f %f %f", b.Left, b.Bottom, b.Right, b.Top)
}

func ParseBboxStr(bboxStr string) (*Bbox, error) {
	parts := strings.Fields(strings.TrimSpace(bboxStr))
	if len(parts) != 4 {
		return nil, fmt.Errorf("invalid bbox format")
	}
	left, err := strconv.ParseFloat(parts[0], 64)
	if err != nil {
		return nil, fmt.Errorf("failed to parse left: %w", err)
	}
	bottom, err := strconv.ParseFloat(parts[1], 64)
	if err != nil {
		return nil, fmt.Errorf("failed to parse bottom: %w", err)
	}
	right, err := strconv.ParseFloat(parts[2], 64)
	if err != nil {
		return nil, fmt.Errorf("failed to parse right: %w", err)
	}
	top, err := strconv.ParseFloat(parts[3], 64)
	if err != nil {
		return nil, fmt.Errorf("failed to parse top: %w", err)
	}

	result := Bbox{Left: left, Bottom: bottom, Right: right, Top: top}
	return &result, nil
}

type OSMExport struct {
	// PBF file
	File *dagger.File
}

func New(
	// +defaultPath="./"
	// Ignore all, allow-listing only what we know we need.
	// +ignore=["*", "!services", "!Cargo.toml", "!Cargo.lock", "**/node_modules", "**/target", "**/gtfs-secrets.json"]
	repoDir *dagger.Directory) *Headway {
	return &Headway{RepoDir: repoDir, DrivingSide: Right}
}

func (h *Headway) WithArea(
	// Area name (e.g. "Seattle")
	area string,

	// +optional
	countries string,

	// Local OSM PBF file to mount, if missing will download from bbike based on area name
	// +defaultPath=""
	localPbf *dagger.File,

	// +optional
	// +ignore=["**/.env", "**/gtfs-secrets.json"]
	transitDir *dagger.Directory,

	// +optional
	gtfsSecrets *dagger.Secret,

	// How many CPU-heavy steps run at once, across map and transit builds.
	// +default=3
	maxConcurrentBuilds int,

	// Which side the extract's roads drive on.
	// +default="RIGHT"
	drivingSide DrivingSide,

	// Elevation tiles to use rather than download, as bin/build-elevation writes them.
	// +optional
	elevation *dagger.Directory,

	// Where bin/refresh-hosted-fixtures and bin/publish-elevation publish to.
	// +default="https://data.maps.earth/build_fixtures"
	buildFixturesUrl string,

	// Where a planet build downloads OpenAddresses from.
	// +optional
	openaddressesUrl string,

	// The OpenGeocode admin areas release under buildFixturesUrl, as bin/publish-admin-areas publishes it.
	// +optional
	adminAreasRelease string,

	// Where OSM extracts are downloaded from, as <pbfUrl>/<area>/<area>.osm.pbf.
	// +default="https://download.bbbike.org/osm/bbbike"
	pbfUrl string,

	// Where terrain.mbtiles and landcover.mbtiles are downloaded from, rather than headway-data.
	// +optional
	tilesUrl string,

	// Where the GTFS feed-extents index is downloaded from, rather than headway-data.
	// +optional
	gtfsIndexUrl string,
) *Headway {
	h.IsPlanetBuild = countries == "ALL"
	h.Countries = countries
	h.DrivingSide = drivingSide
	h.Area = area
	h.TransitConfigDir = transitDir
	h.GTFSSecrets = gtfsSecrets
	h.MaxConcurrentBuilds = maxConcurrentBuilds
	h.Elevation = elevation
	h.BuildFixturesUrl = buildFixturesUrl
	h.OpenaddressesUrl = openaddressesUrl
	h.AdminAreasRelease = adminAreasRelease
	h.TilesUrl = tilesUrl
	h.GtfsIndexUrl = gtfsIndexUrl
	if localPbf == nil {
		h.OSMExport = h.DownloadPBF(area, pbfUrl)
	} else {
		h.OSMExport = h.LocalPBF(localPbf)
	}

	return h
}

func (h *Headway) ServicesDir() *dagger.Directory {
	if h.RepoDir == nil {
		panic("Headway.RepoDir was nil - did you start with `new`?")
	}
	return h.RepoDir.Directory("services")
}

func (h *Headway) ServiceDir(subDirectory string) *dagger.Directory {
	return h.ServicesDir().Directory(subDirectory)
}

/**
 * Full build
 */
// Top-level orchestrator: never cached on its own, so that the cache policies of
// the steps it composes are the ones that actually govern. Re-entering it is
// cheap - every expensive step underneath keeps its own cache entry.
//
// +cache="never"
func (h *Headway) Build(ctx context.Context,
	// artifacts.json keys to build, e.g. "pmtiles" or "otp-graphs.london".
	// Builds everything when empty.
	// +optional
	only []string) (*dagger.Directory, error) {
	selection, err := h.parseBuildSelection(only)
	if err != nil {
		return nil, err
	}
	h.initBuildSlots()

	var mapOutput, transitOutput *dagger.Directory
	group, groupCtx := errgroup.WithContext(ctx)
	if len(selection.mapKeys) > 0 {
		group.Go(func() error {
			var err error
			mapOutput, err = h.buildMapArtifacts(groupCtx, selection.mapKeys)
			return err
		})
	}
	if selection.transit {
		group.Go(func() error {
			var err error
			transitOutput, err = h.BuildTransit(groupCtx, h.TransitConfigDir, h.GTFSSecrets, selection.transitZones)
			return err
		})
	}
	if err := group.Wait(); err != nil {
		return nil, err
	}

	output := dag.Directory()
	if mapOutput != nil {
		output = mapOutput
	}
	if transitOutput != nil {
		output = output.WithDirectory("transit", transitOutput)
	}
	return output, nil
}

// The artifacts.json keys built outside of transit.
var mapArtifactKeys = []string{"osm", "pmtiles", "valhalla", "opengeocode", "terrain", "landcover"}

// The keys built by BuildTransit. A zone's graph and GTFS can also be picked
// individually, e.g. "otp-graphs.london".
var transitArtifactKeys = []string{"otp-graphs", "gtfs"}

type buildSelection struct {
	mapKeys []string
	transit bool
	// Every zone when empty.
	transitZones []string
}

func (h *Headway) parseBuildSelection(only []string) (*buildSelection, error) {
	if len(only) == 0 {
		return &buildSelection{mapKeys: mapArtifactKeys, transit: h.TransitConfigDir != nil}, nil
	}

	selection := &buildSelection{}
	allZones := false
	for _, key := range only {
		kind, zone, hasZone := strings.Cut(key, ".")
		switch {
		case slices.Contains(mapArtifactKeys, key):
			if !slices.Contains(selection.mapKeys, key) {
				selection.mapKeys = append(selection.mapKeys, key)
			}
		case slices.Contains(transitArtifactKeys, key):
			selection.transit = true
			allZones = true
		case hasZone && (kind == "otp-graphs" || kind == "gtfs"):
			selection.transit = true
			if !slices.Contains(selection.transitZones, zone) {
				selection.transitZones = append(selection.transitZones, zone)
			}
		default:
			valid := append(slices.Clone(mapArtifactKeys), transitArtifactKeys...)
			return nil, fmt.Errorf("unknown artifact %q, expected one of %s, or otp-graphs.<zone>", key, strings.Join(valid, ", "))
		}
	}
	if allZones {
		selection.transitZones = nil
	}
	if selection.transit && h.TransitConfigDir == nil {
		return nil, fmt.Errorf("transit artifacts require --transit-dir")
	}
	return selection, nil
}

// buildMapArtifacts builds the selected non-transit artifacts. Artifacts that
// come out of the same step - terrain and landcover - are built together.
func (h *Headway) buildMapArtifacts(ctx context.Context, keys []string) (*dagger.Directory, error) {
	if h.Area == "" {
		return nil, fmt.Errorf("Area is required")
	}

	selected := func(candidates ...string) bool {
		return slices.ContainsFunc(candidates, func(key string) bool { return slices.Contains(keys, key) })
	}

	// Each of these does some of its work eagerly - pulling an image, resolving
	// a commit, generating config - before the artifact it describes is ever
	// built, so time them apart from the build itself.
	var artifacts []*Artifact
	if selected("osm") {
		artifacts = append(artifacts, FileArtifact(h.Area, "osm.pbf", h.OSMExport.File))
	}

	if selected("pmtiles") {
		stepCtx, span := startStep(ctx, "pmtiles-prepare")
		pmtiles, err := h.Pmtiles(stepCtx, "mvt")
		span.End()
		if err != nil {
			return nil, fmt.Errorf("failed to build pmtiles: %w", err)
		}
		artifacts = append(artifacts, FileArtifact(h.Area, "pmtiles", pmtiles))
	}

	if selected("terrain", "landcover") {
		stepCtx, span := startStep(ctx, "terrain-prepare")
		terrain, err := h.TileserverTerrain(stepCtx)
		span.End()
		if err != nil {
			return nil, fmt.Errorf("failed to download tileserver terrain: %w", err)
		}
		artifacts = append(artifacts,
			FileArtifact("terrain", "mbtiles", terrain.File("terrain.mbtiles")),
			FileArtifact("landcover", "mbtiles", terrain.File("landcover.mbtiles")))
	}

	if selected("valhalla") {
		stepCtx, span := startStep(ctx, "valhalla-prepare")
		artifacts = append(artifacts, h.ValhallaTiles(stepCtx).Compress())
		span.End()
	}

	if selected("opengeocode") {
		stepCtx, span := startStep(ctx, "opengeocode-prepare")
		artifacts = append(artifacts, h.OpengeocodePack(stepCtx).Compress())
		span.End()
	}

	if err := h.buildAll(ctx, artifacts); err != nil {
		return nil, err
	}

	hashCtx, span := startStep(ctx, "content-hash")
	defer span.End()
	output := dag.Directory()
	for _, artifact := range artifacts {
		var err error
		output, err = artifact.AddTo(hashCtx, output)
		if err != nil {
			return nil, err
		}
	}

	return output, nil
}

func (o *OSMExport) Clip(ctx context.Context, bbox *Bbox) *OSMExport {
	container := slimContainer("osmium-tool").
		WithExec([]string{"mkdir", "-p", "/app"}).
		WithMountedFile("/app/data.osm.pbf", o.File).
		WithExec([]string{"osmium", "extract", "--bbox", bbox.CommaSeparated(), "--output", "/app/clipped.osm.pbf", "/app/data.osm.pbf"})

	return &OSMExport{File: container.File("/app/clipped.osm.pbf")}
}

// clipMany extracts all regions from the input PBF in one osmium invocation.
// The output names are relative to /app/clips and must be unique.
func (o *OSMExport) clipMany(ctx context.Context, extracts []osmiumExtract) *dagger.Directory {
	config, err := json.Marshal(struct {
		Directory string          `json:"directory"`
		Extracts  []osmiumExtract `json:"extracts"`
	}{
		Directory: "/app/clips",
		Extracts:  extracts,
	})
	if err != nil {
		panic(fmt.Errorf("failed to marshal osmium extract config: %w", err))
	}

	container := slimContainer("osmium-tool").
		WithExec([]string{"mkdir", "-p", "/app/clips"}).
		WithMountedFile("/app/data.osm.pbf", o.File).
		WithNewFile("/app/extracts.json", string(config)).
		WithExec([]string{"osmium", "extract", "--config", "/app/extracts.json", "/app/data.osm.pbf"})

	return container.Directory("/app/clips")
}

type osmiumExtract struct {
	Output string    `json:"output"`
	Bbox   []float64 `json:"bbox"`
}

/**
 * TileServer
 */

// Builds use the commit of headway-data's main branch pinned in dagger.lock, not
// the live branch. To pick up new headway-data commits, run:
//
//	dagger lock update headway-data
const headwayDataRepo = "https://github.com/headwaymaps/headway-data"

// Downloads terrain tiles from headway-data repository
//
// Turns "main" into its pinned commit (see headwayDataRepo) and hands off to
// TileserverTerrainAtCommit, which is where the caching happens.
//
// +cache="never"
func (h *Headway) TileserverTerrain(ctx context.Context) (*dagger.Directory, error) {
	if h.TilesUrl != "" {
		return terrainTiles(h.TilesUrl), nil
	}
	commit, err := dag.Git(headwayDataRepo).Branch("main").Commit(ctx)
	if err != nil {
		return nil, fmt.Errorf("failed to resolve %s main: %w", headwayDataRepo, err)
	}
	return h.TileserverTerrainAtCommit(ctx, commit)
}

// Downloads terrain tiles at a specific headway-data commit
//
// The commit is a function argument, so it's part of dagger's cache key: the
// download is cached until the pinned commit changes.
func (h *Headway) TileserverTerrainAtCommit(ctx context.Context, commit string) (*dagger.Directory, error) {
	return terrainTiles(fmt.Sprintf("%s/raw/%s/tiles", headwayDataRepo, commit)), nil
}

// terrainTiles downloads terrain.mbtiles and landcover.mbtiles from under root.
func terrainTiles(root string) *dagger.Directory {
	root = strings.TrimSuffix(root, "/")
	return dag.Directory().
		WithFile("terrain.mbtiles", downloadFile(root+"/terrain.mbtiles")).
		WithFile("landcover.mbtiles", downloadFile(root+"/landcover.mbtiles"))
}

// Build tileserver init container image
func (h *Headway) TileserverInitContainer(ctx context.Context) *dagger.Container {
	return downloadContainer().
		WithFile("/app/init.sh", h.ServiceDir("tileserver").File("init.sh")).
		WithDefaultArgs([]string{"/app/init.sh"})
}

func martinBinary() *dagger.File {
	const martinFeatures = "fonts,mbtiles,pmtiles,styles,sprites,mlt"

	// To build from source (e.g. for debugging a fork), set this to true
	const buildFromSource = true
	if buildFromSource {
		source := dag.Git("https://github.com/michaelkirk/martin.git").Branch("mkirk/tilejson-encoding-2026-07-30").Tree()
		return rustBinaries(source, "martin", "--no-default-features", "--features", martinFeatures).File("martin")
	} else {
		const martinVersion = "1.10.1"
		return rustBuildContainer().
			WithExec([]string{"cargo", "install", "--locked", "--version", martinVersion, "--no-default-features", "--features", martinFeatures, "martin"}).
			File("/usr/local/cargo/bin/martin")
	}
}

func (h *Headway) TileserverServeContainer(ctx context.Context) *dagger.Container {
	serviceDir := h.ServiceDir("tileserver")
	assets := serviceDir.Directory("assets").
		WithFile("styles/basic-v3.json", h.headwayStyle("v3")).
		WithFile("styles/basic-v4.json", h.headwayStyle("v4")).
		WithFile("styles/basic-v5.json", h.headwayStyle("v5"))
	return slimContainer("ca-certificates", "libfreetype6", "libssl3").
		WithFile("/usr/local/bin/martin", martinBinary(), dagger.ContainerWithFileOpts{Permissions: 0755}).
		WithDirectory("/app/assets", assets).
		WithFile("/app/martin-config.yaml", serviceDir.File("martin-config.yaml")).
		WithFile("/app/configure-and-run.sh", serviceDir.File("configure-and-run.sh")).
		WithWorkdir("/").
		WithExposedPort(8000).
		WithDefaultArgs([]string{"/app/configure-and-run.sh"})
}

// headwayStyle renders the checked-in Rust source during the container build,
// so the tile server always ships the style represented by maplibre_style::headway.
func (h *Headway) headwayStyle(version string) *dagger.File {
	return rustBuildContainer().
		WithMountedDirectory("/src", h.rustWorkspace("services/tileserver/maplibre-style")).
		WithWorkdir("/src").
		WithExec([]string{"sh", "-c", "cargo run --locked --quiet -p maplibre-style --bin headway-style " + version + " > /tmp/style.json"}).
		File("/tmp/style.json")
}

// The OpenMapTiles profile that services/tilebuilder builds on. Its version
// must match the dependency in services/tilebuilder/pom.xml.
const (
	planetilerOpenMapTilesRepo   = "https://github.com/openmaptiles/planetiler-openmaptiles.git"
	planetilerOpenMapTilesCommit = "60b0ea877879bb827edf74022f3dc0119d60ccc2"
)

// Builds Headway's tile profile, on OpenMapTiles' at the pinned commit.
func (h *Headway) planetilerJar() *dagger.File {
	return dag.Container().From("maven:3.9.11-eclipse-temurin-25").
		WithMountedCache("/root/.m2", dag.CacheVolume("maven-m2")).
		WithMountedDirectory("/openmaptiles", dag.Git(planetilerOpenMapTilesRepo).Commit(planetilerOpenMapTilesCommit).Tree()).
		WithWorkdir("/openmaptiles").
		WithExec([]string{"mvn", "--batch-mode", "--quiet", "-DskipTests", "-Dspotless.check.skip=true", "-Dmaven.buildNumber.skip=true", "-Dassembly-phase=none", "install"}).
		WithMountedDirectory("/src", h.ServiceDir("tilebuilder").WithoutDirectory("target")).
		WithWorkdir("/src").
		WithExec([]string{"mvn", "--batch-mode", "--quiet", "package"}).
		WithExec([]string{"sh", "-c", "cp target/*-with-deps.jar /planetiler.jar"}).
		File("/planetiler.jar")
}

// Builds maptiles using Planetiler
func (h *Headway) Pmtiles(ctx context.Context, tileFormat string) (*dagger.File, error) {

	if h.OSMExport == nil || h.OSMExport.File == nil {
		panic("Headway.OSMExport.File must be set to build pmtiles")
	}

	container := dag.Container().
		From("eclipse-temurin:25-jre").
		WithFile("/app/planetiler.jar", h.planetilerJar()).
		// Planetiler reads its downloaded sources from data/sources, relative to here.
		WithWorkdir("/")

	memoryScript := h.ServiceDir("tilebuilder").File("percent-of-available-memory")
	memoryBudget, err := container.
		WithFile("percent-of-available-memory", memoryScript).
		WithExec([]string{"/percent-of-available-memory", "75"}).
		Stdout(ctx)
	if err != nil {
		return nil, fmt.Errorf("failed to compute memory budget: %w", err)
	}
	// The script prints a JVM-style size like "12345M", with a trailing newline.
	memoryBudget = strings.TrimSpace(memoryBudget)

	for _, source := range []string{"lake_centerline.shp.zip", "natural_earth_vector.sqlite.zip", "water-polygons-split-3857.zip"} {
		container = container.WithMountedFile("/data/sources/"+source, downloadFile(h.BuildFixturesUrl+"/"+source))
	}

	container = container.
		WithMountedFile("/data/data.osm.pbf", h.OSMExport.File)

	output := "/data/output.pmtiles"
	entrypoint := []string{
		"java", "-jar", "/app/planetiler.jar",
		"--osm_path=/data/data.osm.pbf",
		"--force",
		"--building_hide_outlines_with_parts=true",
		fmt.Sprintf("--tile-format=%s", tileFormat),
		fmt.Sprintf("--output=%s", output),
	}
	if tileFormat == "mlt" {
		entrypoint = append(entrypoint, "--tile_compression=none")
	}
	if h.IsPlanetBuild {
		// -XX:MaxHeapFreeRatio returns unused heap to the OS.
		container = container.
			WithEnvVariable("JAVA_TOOL_OPTIONS", fmt.Sprintf("-Xmx%s -XX:MaxHeapFreeRatio=40", memoryBudget)).
			WithExec(append(entrypoint,
				"--bounds=planet",
				"--nodemap-type=array",
				"--storage=mmap",
			))
	} else {
		container = container.WithExec(entrypoint)
	}

	return container.File(output), nil
}

/**
 * Valhalla
 */
// Our fork's `headway` branch: upstream master plus our changes that upstream
// hasn't merged yet.
const (
	valhallaRepo   = "https://github.com/headwaymaps/valhalla.git"
	valhallaCommit = "632a4e51563ccd7a6a6b92481ec51c13e3fbaed8"
	valhallaImage  = "ghcr.io/headwaymaps/valhalla-base:" + valhallaCommit
)

func compileValhalla() *dagger.Container {
	return dag.Git(valhallaRepo).Commit(valhallaCommit).Tree().
		DockerBuild(dagger.DirectoryDockerBuildOpts{Dockerfile: "docker/Dockerfile"})
}

// Publishes Valhalla compiled at valhallaCommit, unless it already is.
//
// +cache="never"
func (h *Headway) PublishValhallaImage(ctx context.Context) (string, error) {
	if _, err := dag.Container().From(valhallaImage).Sync(ctx); err == nil {
		return valhallaImage, nil
	}
	return compileValhalla().Publish(ctx, valhallaImage)
}

// Compiling Valhalla takes about 20 minutes, so it's only a fallback for when
// valhallaImage isn't published, or not for this platform.
func (h *Headway) valhallaBaseContainer(ctx context.Context) *dagger.Container {
	compiled := dag.Container().From(valhallaImage)
	if _, err := compiled.Sync(ctx); err != nil {
		compiled = compileValhalla()
	}
	return compiled.
		WithExec([]string{"useradd", "-s", "/usr/sbin/nologin", "valhalla"}).
		WithUser("valhalla").
		WithWorkdir("/tiles")
}

// Where the tile build reads elevation from: outside /tiles, which becomes the
// artifact.
const valhallaElevationDir = "/elevation"

func (h *Headway) valhallaBuildContainer(ctx context.Context, configFlags ...string) *dagger.Container {
	return h.valhallaBaseContainer(ctx).
		WithExec([]string{"sh", "-c", "valhalla_build_config --mjolnir-tile-dir /tiles --mjolnir-timezone /tiles/timezones.sqlite --mjolnir-admin /tiles/admins.sqlite --additional-data-elevation " + valhallaElevationDir + " " + strings.Join(configFlags, " ") + " > valhalla.json"}).
		// valhalla_build_timezones leaves its mktemp scratch copy of the output behind.
		WithExec([]string{"sh", "-c", "export TMPDIR=$(mktemp -d) && valhalla_build_timezones > /tiles/timezones.sqlite && rm -r $TMPDIR"})
}

// Builds Valhalla routing tiles, with elevation along each road.
func (h *Headway) ValhallaTiles(ctx context.Context) *Artifact {
	if h.OSMExport == nil || h.OSMExport.File == nil {
		panic("Headway.OSMExport.File must be set to build Valhalla tiles")
	}

	var container *dagger.Container
	if h.IsPlanetBuild {
		// Each road's country decides which side it drives on.
		container = h.valhallaBuildContainer(ctx).
			WithMountedFile("/data/osm/data.osm.pbf", h.OSMExport.File).
			WithExec([]string{"valhalla_build_admins", "-c", "valhalla.json", "/data/osm/data.osm.pbf"})
	} else {
		// An area's extract is clipped short of its country's boundary, which
		// leaves no admins to build. Roads drive on the build's side unless
		// tagged otherwise.
		container = h.valhallaBuildContainer(ctx,
			"--mjolnir-data-processing-use-admin-db", "False",
			"--mjolnir-data-processing-default-drive-on-right", h.DrivingSide.valhallaDriveOnRight(),
		).
			WithMountedFile("/data/osm/data.osm.pbf", h.OSMExport.File)
	}
	container = container.
		WithMountedDirectory(valhallaElevationDir, h.valhallaElevation(ctx)).
		WithExec([]string{"valhalla_build_tiles", "-c", "valhalla.json", "/data/osm/data.osm.pbf"})

	return DirectoryArtifact(h.Area+"-valhalla", container.Directory("/tiles"))
}

// The elevation tiles for the area's Valhalla build.
func (h *Headway) valhallaElevation(ctx context.Context) *dagger.Directory {
	if h.IsPlanetBuild {
		if h.Elevation == nil {
			panic("a planet build needs data/elevation, from bin/build-elevation")
		}
		return h.Elevation
	}
	bbox, err := h.BBox(ctx)
	if err != nil {
		panic(fmt.Errorf("failed to get bounding box: %w", err))
	}
	return h.elevationTiles(bbox)
}

func (h *Headway) ValhallaPolylines(ctx context.Context) *dagger.File {
	container := h.valhallaBuildContainer(ctx).
		WithMountedDirectory("/tiles", h.ValhallaTiles(ctx).Directory).
		WithExec([]string{"sh", "-c", "valhalla_export_edges -c valhalla.json > /tiles/polylines.0sv"})

	return container.File("/tiles/polylines.0sv")
}

func (h *Headway) ValhallaInitContainer(ctx context.Context) *dagger.Container {
	container := h.valhallaBaseContainer(ctx).
		WithUser("root")
	container = WithAptPackages(container, "wget", "zstd")
	return container.
		WithFile("/app/init.sh", h.ServiceDir("valhalla").File("init.sh")).
		WithEntrypoint([]string{"/bin/bash"}).
		WithDefaultArgs([]string{"/app/init.sh"})
}

func (h *Headway) ValhallaServeContainer(ctx context.Context) *dagger.Container {
	return h.valhallaBaseContainer(ctx).
		WithEntrypoint([]string{"valhalla_service"}).
		WithDefaultArgs([]string{"/data/valhalla.json"})
}

// Extracts bounding box for a given area from areas.csv
func (h *Headway) BBox(ctx context.Context) (*Bbox, error) {
	areasFile := h.ServicesDir().File("areas.csv")

	// Area name to look up (must exist in areas.csv)
	area := h.Area
	if area == "" {
		return nil, fmt.Errorf("Area is required to get bounding box")
	}

	container := slimContainer().
		WithMountedFile("/areas.csv", areasFile).
		WithExec([]string{"sh", "-c", fmt.Sprintf("test $(grep '^%s,' /areas.csv | wc -l) -eq 1", area)}).
		WithExec([]string{"sh", "-c", fmt.Sprintf("grep '^%s,' /areas.csv | cut -d',' -f3", area)})

	bboxStr, err := container.Stdout(ctx)
	if err != nil {
		return nil, fmt.Errorf("failed to get bbox for area %s: %w", area, err)
	}
	return ParseBboxStr(bboxStr)
}

func (h *Headway) Elevations(ctx context.Context) *dagger.Directory {
	bbox, err := h.BBox(ctx)
	if err != nil {
		panic(fmt.Errorf("failed to get bounding box: %w", err))
	}
	return elevations(ctx, bbox, h)
}

// Downloads the whole planet's elevation tiles from Skadi for bin/build-elevation.
//
// One tar file, since exporting the tiles as a directory stalls.
func (h *Headway) PlanetElevation(ctx context.Context) *dagger.File {
	const archive = "/elevation.tar"
	script := dag.Git(valhallaRepo).Commit(valhallaCommit).Tree().File("scripts/valhalla_build_elevation")
	return slimContainer("python3", "python3-numpy", "python3-zstandard", "ca-certificates").
		WithFile("/valhalla_build_elevation", script).
		WithExec([]string{"python3", "/valhalla_build_elevation", "--from-bbox=-180,-90,180,90", "--outdir", "/elevation", "--dzst", "-v"}).
		WithExec([]string{"tar", "-C", "/elevation", "-cf", archive, "."}).
		File(archive)
}

// The elevation tiles covering bbox, from h.Elevation or else the data host.
func (h *Headway) elevationTiles(bbox *Bbox) *dagger.Directory {
	const outputDir = "/elevation-tiles"
	const localDir = "/local-elevation"
	local := h.Elevation
	if local == nil {
		local = dag.Directory()
	}
	fetch := append([]string{"/fetch-elevation-tiles", localDir, h.BuildFixturesUrl + "/elevation", outputDir}, strings.Fields(bbox.SpaceSeparated())...)
	return slimContainer("curl", "ca-certificates").
		WithFile("/fetch-elevation-tiles", h.ServiceDir("valhalla").File("fetch-elevation-tiles"), dagger.ContainerWithFileOpts{Permissions: 0755}).
		WithMountedDirectory(localDir, local).
		WithExec(fetch).
		Directory(outputDir)
}

func elevations(ctx context.Context, bbox *Bbox, headway *Headway) *dagger.Directory {
	// Convert elevation tiles to TIF format
	demScript := headway.ServiceDir("otp").File("dem-hgt-to-tif")
	container := slimContainer("gdal-bin", "python3", "python3-numpy", "zstd").
		WithMountedFile("/dem-hgt-to-tif", demScript).
		WithMountedDirectory("/elevation-tiles", headway.elevationTiles(bbox)).
		WithExec([]string{"/dem-hgt-to-tif", "/elevation-tiles", "/elevation-tifs"})

	return container.Directory("/elevation-tifs")
}

/**
 * OSM PBF
 */

// Downloads OSM extract from bbike
func (h *Headway) DownloadPBF(
	// Area name (e.g. "Seattle")
	area string,
	// +default="https://download.bbbike.org/osm/bbbike"
	pbfUrl string,
) *OSMExport {
	downloadUrl := fmt.Sprintf("%s/%s/%s.osm.pbf", pbfUrl, area, area)
	pbf := downloadFile(downloadUrl)

	return &OSMExport{File: pbf}
}

// Mounts a local OSM PBF file
func (h *Headway) LocalPBF(
	// Local OSM PBF file to mount
	pbfFile *dagger.File) *OSMExport {
	return &OSMExport{
		File: pbfFile,
	}
}

// ===
// Travelmux
// ===

func (h *Headway) TravelmuxServer(ctx context.Context) *dagger.File {
	return h.rustWorkspaceBinaries("services/travelmux").File("travelmux-server")
}

func (h *Headway) TravelmuxServeContainer(ctx context.Context) *dagger.Container {
	serverBin := h.TravelmuxServer(ctx)

	container := slimContainer("libssl3", "ca-certificates").
		WithExec([]string{"adduser", "--disabled-login", "travelmux", "--gecos", ""}).
		WithUser("travelmux").
		WithWorkdir("/home/travelmux").
		WithFile("/home/travelmux/travelmux-server", serverBin, dagger.ContainerWithFileOpts{Permissions: 0755}).
		WithExposedPort(8000).
		WithEnvVariable("RUST_LOG", "info").
		WithEntrypoint([]string{"/home/travelmux/travelmux-server"}).
		WithDefaultArgs([]string{"--valhalla=valhalla=http://valhalla:8002"})

	return container
}

func (h *Headway) TransitZonerServer(ctx context.Context) *dagger.File {
	return h.rustWorkspaceBinaries("services/gtfs/transit-zoner", "services/gtfs/gtfout").File("transit-zoner")
}

func (h *Headway) TransitZonerServeContainer(ctx context.Context,
	// A feed-extents GeoPackage to serve instead of the copy published in
	// headway-data, e.g. file:///path/to/data/transit-zoner/feed-extents.gpkg.
	// For trying out an index before publishing it.
	// +optional
	gtfsIndex *dagger.File) (*dagger.Container, error) {
	if gtfsIndex == nil {
		var err error
		gtfsIndex, err = h.DownloadGtfsIndex(ctx)
		if err != nil {
			return nil, err
		}
	}

	return slimContainer("ca-certificates", "libssl3").
		WithFile("/usr/local/bin/transit-zoner", h.TransitZonerServer(ctx), dagger.ContainerWithFileOpts{Permissions: 0755}).
		WithFile("/app/feed-extents.gpkg", gtfsIndex).
		WithExposedPort(8420).
		WithEntrypoint([]string{"/usr/local/bin/transit-zoner"}).
		WithDefaultArgs([]string{"--host", "0.0.0.0", "--gtfs-index", "/app/feed-extents.gpkg"}), nil
}

/**
 * Web Frontend
 */

func (h *Headway) WebBuild(ctx context.Context,
	// +optional
	branding string) *dagger.Directory {
	srcDir := h.ServiceDir("frontend/www-app").
		WithoutDirectory("dist").
		WithoutDirectory("node_modules")
	container := slimNodeContainer().
		WithMountedDirectory("/www-app", srcDir).
		WithWorkdir("/www-app")

	if branding != "" {
		container = container.WithExec([]string{"sed", "-i", "s/.*productName.*/  \"productName\": \"" + branding + "\",/", "package.json"})
	}

	return container.
		WithExec([]string{"yarn", "install", "--frozen-lockfile", "--ignore-scripts"}).
		WithExec([]string{"yarn", "build"}).
		Directory("/www-app/dist/spa")
}

func (h *Headway) WebServeContainer(ctx context.Context,
	// +optional
	branding string) *dagger.Container {
	webBuild := h.WebBuild(ctx, branding)

	return dag.Container().
		From("nginx:stable").
		WithDirectory("/usr/share/nginx/html/", webBuild).
		WithFile("/etc/nginx/templates/nginx.conf.template", h.ServiceDir("frontend").File("nginx.conf.template")).
		WithEnvVariable("HEADWAY_PUBLIC_URL", "http://127.0.0.1:8080").
		WithEnvVariable("HEADWAY_SHARED_VOL", "/data").
		WithEnvVariable("HEADWAY_HTTP_PORT", "8080").
		WithEnvVariable("HEADWAY_RESOLVER", "127.0.0.11").
		WithEnvVariable("HEADWAY_TRAVELMUX_URL", "http://travelmux:8000").
		WithEnvVariable("HEADWAY_TILESERVER_URL", "http://tileserver:8000").
		WithEnvVariable("HEADWAY_GEOCODER_URL", "http://geocoder:8000").
		WithEnvVariable("HEADWAY_VALHALLA_URL", "http://valhalla:8002").
		WithEnvVariable("HEADWAY_TRANSIT_ZONER_URL", "http://127.0.0.1:8420").
		WithEnvVariable("ESC", "$").
		WithEnvVariable("NGINX_ENVSUBST_OUTPUT_DIR", "/etc/nginx")
}

func (h *Headway) WebInitContainer(ctx context.Context) *dagger.Container {
	return downloadContainer().
		WithFile("/app/init.sh", h.ServiceDir("frontend").File("init.sh")).
		WithFile("/app/generate_config.sh", h.ServiceDir("frontend").File("generate_config.sh")).
		WithEnvVariable("HEADWAY_SHARED_VOL", "/data").
		WithDefaultArgs([]string{"/app/init.sh"})
}

// ===
// Helpers
// ===

func slimContainer(packages ...string) *dagger.Container {
	container := dag.Container().From("debian:bookworm-slim")
	if len(packages) == 0 {
		return container
	}
	return WithAptPackages(container, packages...)
}

// Must match the workspace members in Cargo.toml.
var rustWorkspaceMembers = []string{
	"services/gtfs/transit-zoner",
	"services/gtfs/gtfout",
	"services/tileserver/maplibre-style",
	"services/travelmux",
	"services/geocoder",
}

// rustWorkspace is the cargo workspace with sources for only the given workspace members.
func (h *Headway) rustWorkspace(workspaceMembers ...string) *dagger.Directory {
	workspace := dag.Directory().
		WithFile("Cargo.toml", h.RepoDir.File("Cargo.toml")).
		WithFile("Cargo.lock", h.RepoDir.File("Cargo.lock"))
	for _, workspaceMember := range rustWorkspaceMembers {
		if slices.Contains(workspaceMembers, workspaceMember) {
			workspace = workspace.WithDirectory(workspaceMember, h.RepoDir.Directory(workspaceMember))
		} else {
			// cargo loads every workspace member, so the rest need a manifest and a target.
			workspace = workspace.
				WithFile(workspaceMember+"/Cargo.toml", h.RepoDir.File(workspaceMember+"/Cargo.toml")).
				WithNewFile(workspaceMember+"/src/lib.rs", "")
		}
	}
	return workspace
}

const cargoTargetDir = "/cargo-target"

const (
	cargoRegistryVolume = "cargo-registry"
	cargoTargetVolume   = "cargo-target"
)

// The cargo volumes' mount. The sharing mode is part of a volume's identity, so
// every mount of them must agree on it.
var lockedCache = dagger.ContainerWithMountedCacheOpts{Sharing: dagger.CacheSharingModeLocked}

func rustCachesContainer() *dagger.Container {
	container := slimContainer("zstd").
		// The volumes' contents aren't part of the cache key, so always rerun.
		WithEnvVariable("CACHE_BUSTER", time.Now().String())
	for _, volume := range []string{cargoRegistryVolume, cargoTargetVolume} {
		container = container.WithMountedCache("/caches/"+volume, dag.CacheVolume(volume), lockedCache)
	}
	return container
}

// Copies the Rust build caches out of the engine, to carry them between CI runs.
//
// One compressed file, since exporting the volumes' many small files to the host crawls.
//
// +cache="never"
func (h *Headway) ExportRustCaches() *dagger.File {
	const archive = "/rust-caches.tar.zst"
	return rustCachesContainer().
		// Extracted crate sources are regenerated from the downloaded .crate files.
		WithExec([]string{"sh", "-c", "tar -C /caches --exclude=./" + cargoRegistryVolume + "/src -cf - . | zstd -T0 -o " + archive}).
		File(archive)
}

// Seeds the Rust build caches from an archive made by ExportRustCaches.
//
// +cache="never"
func (h *Headway) ImportRustCaches(ctx context.Context, caches *dagger.File) error {
	_, err := rustCachesContainer().
		WithMountedFile("/import.tar.zst", caches).
		WithExec([]string{"sh", "-c", "zstd -dc /import.tar.zst | tar -C /caches -xpf -"}).
		Sync(ctx)
	return err
}

// rustBuildContainer shares cargo's downloads and build output between all Rust
// builds, so rebuilds are incremental. They take turns with them, since cargo
// builds running at once collide in them.
func rustBuildContainer() *dagger.Container {
	return dag.Container().From("rust:bookworm").
		WithMountedCache("/usr/local/cargo/registry", dag.CacheVolume(cargoRegistryVolume), lockedCache).
		WithMountedCache(cargoTargetDir, dag.CacheVolume(cargoTargetVolume), lockedCache).
		WithEnvVariable("CARGO_TARGET_DIR", cargoTargetDir).
		// GitHub's brief outages outlast cargo's default 3 retries.
		WithEnvVariable("CARGO_NET_RETRY", "10")
}

// rustBinaries builds the crate at cratePath within workDir, returning the directory holding its binaries.
func rustBinaries(workDir *dagger.Directory, cratePath string, cargoArgs ...string) *dagger.Directory {
	const installRoot = "/usr/local/installed"
	return rustBuildContainer().
		WithMountedDirectory("/src", workDir).
		WithWorkdir("/src").
		WithExec(append([]string{"cargo", "install", "--locked", "--path", cratePath, "--root", installRoot}, cargoArgs...)).
		Directory(installRoot + "/bin")
}

// rustWorkspaceBinaries builds a member of our cargo workspace.
func (h *Headway) rustWorkspaceBinaries(workspaceMember string, pathDependencies ...string) *dagger.Directory {
	return rustBinaries(h.rustWorkspace(append(pathDependencies, workspaceMember)...), workspaceMember)
}

func slimNodeContainer(packages ...string) *dagger.Container {
	container := dag.Container().From("node:22-slim")
	if len(packages) == 0 {
		return container
	}
	return WithAptPackages(container, packages...)
}

func downloadContainer() *dagger.Container {
	return slimContainer("wget", "curl", "ca-certificates", "zstd").
		WithWorkdir("/data")
}

func downloadFile(url string) *dagger.File {
	// Not wget: it gives up on a failed TLS handshake whatever --tries says.
	container := downloadContainer().
		WithExec([]string{"curl", "--fail", "--location", "--silent", "--show-error", "--user-agent", "headway/1.0",
			"--retry", "5", "--retry-all-errors", "--retry-delay", "10", "--connect-timeout", "60", "--speed-time", "60", "--speed-limit", "1",
			"--output", "/data/file", url})
	return container.File("/data/file")
}

// Returns a container with the specified apt packages installed
func WithAptPackages(container *dagger.Container, packages ...string) *dagger.Container {
	if len(packages) == 0 {
		println("WithAptPackages: no packages specified, returning original container")
		return container
	}

	pkgList := strings.Join(packages, " ")
	cmd := fmt.Sprintf("apt-get -o Acquire::Retries=5 update && apt-get -o Acquire::Retries=5 install -y --no-install-recommends %s && rm -rf /var/lib/apt/lists/*", pkgList)

	return container.WithExec([]string{"sh", "-c", cmd})
}

// Publish a container to multiple registry addresses in a single Dagger
// session, so every tag points at the same image digest, labeled with the git
// revision it was built from.
//
// Pushing is a side effect we always want to actually happen - a cache hit here
// would silently skip the push and hand back refs for tags that were never
// written.
//
// +cache="never"
func (h *Headway) PublishMulti(
	ctx context.Context,
	container *dagger.Container,
	addresses []string,
	revisionLabel string,
) ([]string, error) {
	container = container.WithLabel("org.opencontainers.image.revision", revisionLabel)
	out := make([]string, 0, len(addresses))
	for _, addr := range addresses {
		ref, err := container.Publish(ctx, addr)
		if err != nil {
			return nil, fmt.Errorf("publishing %q: %w", addr, err)
		}
		out = append(out, ref)
	}
	return out, nil
}

func compressDir(dir *dagger.Directory) *dagger.File {
	container := slimContainer("zstd").
		WithExec([]string{"mkdir", "/app"}).
		WithWorkdir("/app").
		WithMountedDirectory("/app/input", dir).
		WithExec([]string{"sh", "-c", "tar --use-compress-program='zstd -T0' -cf output.tar.zst -C input ."})

	return container.File("output.tar.zst")
}

func compressFile(input *dagger.File) *dagger.File {
	container := slimContainer("zstd").
		WithExec([]string{"mkdir", "/app"}).
		WithWorkdir("/app").
		WithMountedFile("/app/input", input).
		WithExec([]string{"sh", "-c", "zstd -T0 input"})

	return container.File("input.zst")
}

// ===
// Content addressed artifact names
// ===

// Truncated from blake3's 256 bits. The hash only separates builds sharing a
// stem and a date - a handful at most - so 32 bits is ample, and readable.
const contentHashChars = 8

// contentHash is blake3 of the file's bytes.
func contentHash(ctx context.Context, file *dagger.File) (string, error) {
	stdout, err := slimContainer("b3sum").
		WithMountedFile("/app/input", file).
		WithExec([]string{"b3sum", "--no-names", "/app/input"}).
		Stdout(ctx)
	if err != nil {
		return "", err
	}

	hash := strings.TrimSpace(stdout)
	if len(hash) < contentHashChars {
		return "", fmt.Errorf("unexpected b3sum output: %q", stdout)
	}
	return hash[:contentHashChars], nil
}
