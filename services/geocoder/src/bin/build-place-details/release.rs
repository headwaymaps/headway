//! The worldwide release of place details: a geomedea file, so an area can be read from it remotely.

use anyhow::Context;
use futures_util::StreamExt;
use geocoder::place_details::PlaceDetails;
use geocoder::wikidata::WikidataId;
use geomedea::{
    Bounds, Feature, Geometry, HttpReader, LineString, LngLat, Properties, PropertyValue, Reader,
    Writer,
};
use std::fs::File;
use std::io::{BufReader, BufWriter};
use std::path::{Path, PathBuf};

const ITEM_PROPERTY: &str = "wikidata";
const DETAILS_PROPERTY: &str = "details";

pub struct ReleaseWriter(Writer<BufWriter<File>>);

impl ReleaseWriter {
    const DICTIONARY_SIZE: usize = 64 * 1024;

    pub fn create(path: &Path) -> anyhow::Result<Self> {
        let mut writer = Writer::new(BufWriter::new(File::create(path)?), true)?;
        writer.set_dictionary_size(Self::DICTIONARY_SIZE);
        Ok(Self(writer))
    }

    pub fn add(
        &mut self,
        id: WikidataId,
        bounds: &Bounds,
        details: &PlaceDetails,
    ) -> anyhow::Result<()> {
        let mut properties = Properties::empty();
        properties.insert(ITEM_PROPERTY.into(), PropertyValue::UInt32(id.0));
        let details = serde_json::to_string(details)?;
        properties.insert(DETAILS_PROPERTY.into(), PropertyValue::String(details));
        // The smallest geometry with these bounds.
        let diagonal = LineString::new(vec![bounds.min().clone(), bounds.max().clone()]);
        self.0
            .add_feature(&Feature::new(Geometry::from(diagonal), properties))?;
        Ok(())
    }

    pub fn finish(self) -> anyhow::Result<()> {
        self.0.finish()?;
        Ok(())
    }
}

#[derive(clap::Subcommand)]
pub enum Release {
    /// Read all of a local release
    File { path: PathBuf },
    /// Download only the places that overlap a box
    Bbox {
        url: String,
        #[arg(allow_negative_numbers = true)]
        west: f64,
        #[arg(allow_negative_numbers = true)]
        south: f64,
        #[arg(allow_negative_numbers = true)]
        east: f64,
        #[arg(allow_negative_numbers = true)]
        north: f64,
    },
}

impl Release {
    /// Calls `visit` with each item and its details, as JSON.
    pub fn for_each(
        self,
        mut visit: impl FnMut(WikidataId, &str) -> anyhow::Result<()>,
    ) -> anyhow::Result<()> {
        match self {
            Self::File { path } => {
                let file =
                    File::open(&path).with_context(|| format!("opening {}", path.display()))?;
                let mut features = Reader::new(BufReader::new(file))?.select_all()?;
                while let Some(feature) = features.try_next()? {
                    Self::visit_feature(&feature, &mut visit)?;
                }
                Ok(())
            }
            Self::Bbox {
                url,
                west,
                south,
                east,
                north,
            } => actix_web::rt::System::new().block_on(async {
                let bounds = Bounds::from_corners(
                    &LngLat::degrees(west, south),
                    &LngLat::degrees(east, north),
                );
                let mut release = HttpReader::open(&url)
                    .await
                    .with_context(|| format!("opening {url}"))?;
                let mut features = release.select_bbox(&bounds).await?;
                while let Some(feature) = features.next().await {
                    Self::visit_feature(&feature?, &mut visit)?;
                }
                Ok(())
            }),
        }
    }

    fn visit_feature(
        feature: &Feature,
        visit: &mut impl FnMut(WikidataId, &str) -> anyhow::Result<()>,
    ) -> anyhow::Result<()> {
        let (Some(PropertyValue::UInt32(id)), Some(PropertyValue::String(details))) = (
            feature.property(ITEM_PROPERTY),
            feature.property(DETAILS_PROPERTY),
        ) else {
            anyhow::bail!("not a place details release");
        };
        visit(WikidataId(*id), details)
    }
}
