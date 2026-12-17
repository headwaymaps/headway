//! Builds the place details the geocoder serves from a Wikidata dump and OpenStreetMap extracts.

mod release;
mod tagged_places;

use anyhow::Context;
use clap::{Parser, Subcommand};
use geocoder::place_details::{Localized, PlaceDetails, SCHEMA};
use geocoder::wikidata::{Entity, WikidataId};
use geomedea::{Bounds, LngLat};
use release::{Release, ReleaseWriter};
use rusqlite::{Connection, OptionalExtension};
use std::collections::BTreeSet;
use std::fs::File;
use std::io::{BufRead, BufReader};
use std::path::{Path, PathBuf};
use tagged_places::TaggedPlaces;

/// What a release is made from, gathered by `places`, `items` and `names`.
const STAGING_SCHEMA: &str = "
    CREATE TABLE place (wikidata_id INTEGER, west REAL, south REAL, east REAL, north REAL);
    CREATE TABLE item (wikidata_id INTEGER PRIMARY KEY, details TEXT NOT NULL);
    CREATE TABLE name (wikidata_id INTEGER PRIMARY KEY, names TEXT NOT NULL);
";

#[derive(Parser)]
struct Args {
    #[command(subcommand)]
    command: Command,
}

/// `places`, `items`, `names` then `release` make a worldwide release, which `area` takes one area's places from.
#[derive(Subcommand)]
enum Command {
    /// Stage the places tagged with an item, from osmium's OPL format on stdin
    Places {
        #[arg(long)]
        staging: PathBuf,
    },
    /// Stage the items that places are tagged with, from a dump on stdin
    Items {
        #[arg(long)]
        staging: PathBuf,
    },
    /// Stage the names of the architects that items mention, from the same dump on stdin
    Names {
        #[arg(long)]
        staging: PathBuf,
    },
    /// Write what's staged as a release
    Release {
        #[arg(long)]
        staging: PathBuf,
        #[arg(long)]
        output: PathBuf,
    },
    /// Write the details of one area's places
    Area {
        /// The area's tagged places, in osmium's OPL format
        #[arg(long)]
        places: PathBuf,
        #[arg(long)]
        output: PathBuf,
        #[command(subcommand)]
        release: Release,
    },
}

impl Command {
    fn run(self) -> anyhow::Result<()> {
        match self {
            Self::Places { staging } => stage_places(Connection::open(staging)?),
            Self::Items { staging } => {
                let connection = Connection::open(staging)?;
                let wanted = connection
                    .prepare("SELECT DISTINCT wikidata_id FROM place")?
                    .query_map([], |row| Ok(WikidataId(row.get(0)?)))?
                    .collect::<Result<_, _>>()?;
                copy_from_dump(connection, &wanted, "item", |entity| {
                    serde_json::to_string(&entity.place_details())
                })
            }
            Self::Names { staging } => {
                let connection = Connection::open(staging)?;
                let wanted = connection
                    .prepare(
                        "SELECT DISTINCT architect.value
                         FROM item, json_each(item.details, '$.architects') AS architect",
                    )?
                    .query_map([], |row| row.get::<_, String>(0))?
                    .map(|id| id?.parse().map_err(anyhow::Error::msg))
                    .collect::<anyhow::Result<BTreeSet<_>>>()?;
                copy_from_dump(connection, &wanted, "name", |entity| {
                    serde_json::to_string(&entity.names())
                })
            }
            Self::Release { staging, output } => {
                write_release(&Connection::open(staging)?, ReleaseWriter::create(&output)?)
            }
            Self::Area {
                places,
                output,
                release,
            } => write_area(&tagged_items(&places)?, release, Connection::open(output)?),
        }
    }
}

fn stage_places(mut connection: Connection) -> anyhow::Result<()> {
    let tagged = TaggedPlaces::read(std::io::stdin().lock())?;
    let transaction = connection.transaction()?;
    transaction.execute_batch(STAGING_SCHEMA)?;
    let mut count = 0;
    {
        let mut insert = transaction.prepare("INSERT INTO place VALUES (?1, ?2, ?3, ?4, ?5)")?;
        for (id, bounds) in tagged.places() {
            let (min, max) = (bounds.min(), bounds.max());
            count += insert.execute((
                id.0,
                min.lng_degrees(),
                min.lat_degrees(),
                max.lng_degrees(),
                max.lat_degrees(),
            ))?;
        }
    }
    anyhow::ensure!(count > 0, "no places are tagged with an item");
    transaction.commit()?;
    log::info!("staged {count} places");
    Ok(())
}

fn write_release(staging: &Connection, mut release: ReleaseWriter) -> anyhow::Result<()> {
    let mut find_names = staging.prepare("SELECT names FROM name WHERE wikidata_id = ?1")?;
    let mut places = staging.prepare(
        "SELECT wikidata_id, west, south, east, north, details FROM place JOIN item USING (wikidata_id)",
    )?;
    let mut rows = places.query([])?;
    let mut count = 0;
    while let Some(row) = rows.next()? {
        let details: PlaceDetails<WikidataId> =
            serde_json::from_str(&row.get::<_, String>("details")?)?;
        let mut architects: Vec<Localized> = Vec::new();
        for architect in &details.architects {
            let names: Option<String> = find_names
                .query_row([architect.0], |row| row.get(0))
                .optional()?;
            if let Some(names) = names {
                architects.push(serde_json::from_str(&names)?);
            }
        }
        let bounds = Bounds::from_corners(
            &LngLat::degrees(row.get("west")?, row.get("south")?),
            &LngLat::degrees(row.get("east")?, row.get("north")?),
        );
        release.add(
            WikidataId(row.get("wikidata_id")?),
            &bounds,
            &details.with_architects(architects),
        )?;
        count += 1;
    }
    release.finish()?;
    log::info!("released {count} places");
    Ok(())
}

fn write_area(
    wanted: &BTreeSet<WikidataId>,
    release: Release,
    mut output: Connection,
) -> anyhow::Result<()> {
    let transaction = output.transaction()?;
    transaction.execute_batch(SCHEMA)?;
    let mut count = 0;
    {
        // An item with several places is in the release once for each.
        let mut insert = transaction.prepare("INSERT OR IGNORE INTO item VALUES (?1, ?2)")?;
        release.for_each(|id, details| {
            if wanted.contains(&id) {
                count += insert.execute((id.0, details))?;
            }
            Ok(())
        })?;
    }
    anyhow::ensure!(count > 0, "the release has none of the area's items");
    transaction.commit()?;
    log::info!("wrote {count} of the area's {} items", wanted.len());
    Ok(())
}

/// The items that features in an OPL file are tagged with.
fn tagged_items(opl: &Path) -> anyhow::Result<BTreeSet<WikidataId>> {
    let file = File::open(opl).with_context(|| format!("opening {}", opl.display()))?;
    let mut items = BTreeSet::new();
    for line in BufReader::new(file).lines() {
        items.extend(WikidataId::of_opl_line(&line?));
    }
    Ok(items)
}

/// Fills the table with what `content` makes of each wanted entity.
fn copy_from_dump(
    mut connection: Connection,
    wanted: &BTreeSet<WikidataId>,
    table: &str,
    content: impl Fn(&Entity) -> serde_json::Result<String>,
) -> anyhow::Result<()> {
    const BUFFER_SIZE: usize = 1 << 20;
    let transaction = connection.transaction()?;
    let mut found = 0;
    {
        let mut insert = transaction.prepare(&format!("INSERT INTO {table} VALUES (?1, ?2)"))?;
        let mut dump = BufReader::with_capacity(BUFFER_SIZE, std::io::stdin().lock());
        let mut line = Vec::new();
        while dump.read_until(b'\n', &mut line)? > 0 {
            if let Some(id) = WikidataId::of_dump_line(&line).filter(|id| wanted.contains(id)) {
                let json = line.trim_ascii_end();
                let json = json.strip_suffix(b",").unwrap_or(json);
                let entity =
                    serde_json::from_slice(json).with_context(|| format!("parsing {id}"))?;
                insert.execute((id.0, content(&entity)?))?;
                found += 1;
            }
            line.clear();
        }
    }
    anyhow::ensure!(
        found > 0 || wanted.is_empty(),
        "the dump has none of the {} wanted entities",
        wanted.len()
    );
    transaction.commit()?;
    log::info!(
        "found {found} of {} wanted entities for {table}",
        wanted.len()
    );
    Ok(())
}

fn main() -> anyhow::Result<()> {
    env_logger::Builder::from_env(env_logger::Env::default().default_filter_or("info")).init();
    Args::parse().command.run()
}
