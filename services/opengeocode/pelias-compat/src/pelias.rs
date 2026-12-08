//! OpenGeocode results in the shape of Pelias's v1 API.

use crate::og;
use serde::Serialize;
use std::fmt;
use std::str::FromStr;

#[derive(Debug, Clone, Copy, PartialEq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Layer {
    Venue,
    Address,
    Street,
    Neighbourhood,
    Locality,
    County,
    Region,
    Country,
    PostalCode,
}

impl From<og::Layer> for Layer {
    fn from(layer: og::Layer) -> Self {
        match layer {
            og::Layer::Poi => Self::Venue,
            og::Layer::Address | og::Layer::Interpolation => Self::Address,
            og::Layer::Street => Self::Street,
            og::Layer::Neighbourhood => Self::Neighbourhood,
            og::Layer::Locality | og::Layer::Place => Self::Locality,
            og::Layer::District => Self::County,
            og::Layer::Region => Self::Region,
            og::Layer::Country => Self::Country,
            og::Layer::Postcode => Self::PostalCode,
        }
    }
}

impl Layer {
    fn as_str(self) -> &'static str {
        match self {
            Self::Venue => "venue",
            Self::Address => "address",
            Self::Street => "street",
            Self::Neighbourhood => "neighbourhood",
            Self::Locality => "locality",
            Self::County => "county",
            Self::Region => "region",
            Self::Country => "country",
            Self::PostalCode => "postalcode",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum OsmType {
    Node,
    Way,
    Relation,
}

impl FromStr for OsmType {
    type Err = ();

    fn from_str(s: &str) -> Result<Self, ()> {
        match s {
            "node" => Ok(Self::Node),
            "way" => Ok(Self::Way),
            "relation" => Ok(Self::Relation),
            _ => Err(()),
        }
    }
}

impl fmt::Display for OsmType {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        f.write_str(match self {
            Self::Node => "node",
            Self::Way => "way",
            Self::Relation => "relation",
        })
    }
}

/// A record's identity, as Pelias gids and OpenGeocode ids both name it.
#[derive(Debug, Clone, PartialEq)]
pub enum Source {
    Osm {
        osm_type: OsmType,
        id: u64,
    },
    /// A record with no OSM id, which only OpenGeocode can find again.
    OpenGeocode(String),
}

impl Source {
    pub fn from_og_id(og_id: &str) -> Self {
        let osm = og_id.strip_prefix("osm:").and_then(|rest| {
            let (osm_type, id) = rest.split_once(':')?;
            Some(Self::Osm {
                osm_type: osm_type.parse().ok()?,
                id: id.parse().ok()?,
            })
        });
        osm.unwrap_or_else(|| Self::OpenGeocode(og_id.to_string()))
    }

    pub fn og_id(&self) -> String {
        match self {
            Self::Osm { osm_type, id } => format!("osm:{osm_type}:{id}"),
            Self::OpenGeocode(og_id) => og_id.clone(),
        }
    }

    fn name(&self) -> &'static str {
        match self {
            Self::Osm { .. } => "openstreetmap",
            Self::OpenGeocode(_) => "opengeocode",
        }
    }

    fn source_id(&self) -> String {
        match self {
            Self::Osm { osm_type, id } => format!("{osm_type}/{id}"),
            Self::OpenGeocode(og_id) => og_id.clone(),
        }
    }

    pub fn gid(&self, layer: Layer) -> String {
        format!("{}:{}:{}", self.name(), layer.as_str(), self.source_id())
    }
}

/// A gid a client asks for: one we can look up, or one from a Pelias source
/// OpenGeocode doesn't have, like Who's On First.
#[derive(Debug, PartialEq)]
pub enum Gid {
    Known(Source),
    Unknown,
}

impl FromStr for Gid {
    type Err = String;

    fn from_str(gid: &str) -> Result<Self, String> {
        let invalid = || format!("invalid gid: {gid}");
        let mut parts = gid.splitn(3, ':');
        let (Some(source), Some(_layer), Some(source_id)) =
            (parts.next(), parts.next(), parts.next())
        else {
            return Err(invalid());
        };
        match source {
            "openstreetmap" => {
                let (osm_type, id) = source_id.split_once('/').ok_or_else(invalid)?;
                Ok(Self::Known(Source::Osm {
                    osm_type: osm_type.parse().map_err(|_| invalid())?,
                    id: id.parse().map_err(|_| invalid())?,
                }))
            }
            "opengeocode" => Ok(Self::Known(Source::OpenGeocode(source_id.to_string()))),
            _ => Ok(Self::Unknown),
        }
    }
}

#[derive(Debug, Serialize)]
pub struct Collection {
    geocoding: Geocoding,
    #[serde(rename = "type")]
    kind: &'static str,
    features: Vec<Feature>,
    #[serde(skip_serializing_if = "Option::is_none")]
    bbox: Option<[f64; 4]>,
}

#[derive(Debug, Serialize)]
struct Geocoding {
    version: &'static str,
    attribution: &'static str,
    engine: Engine,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    errors: Vec<String>,
}

#[derive(Debug, Serialize)]
struct Engine {
    name: &'static str,
}

impl Geocoding {
    fn new(errors: Vec<String>) -> Self {
        Self {
            version: "0.2",
            attribution: "https://www.openstreetmap.org/copyright",
            engine: Engine {
                name: "opengeocode",
            },
            errors,
        }
    }
}

impl Collection {
    pub fn new(features: Vec<Feature>) -> Self {
        let bbox = Self::bounds(&features);
        Self {
            geocoding: Geocoding::new(Vec::new()),
            kind: "FeatureCollection",
            features,
            bbox,
        }
    }

    pub fn error(message: String) -> Self {
        Self {
            geocoding: Geocoding::new(vec![message]),
            kind: "FeatureCollection",
            features: Vec::new(),
            bbox: None,
        }
    }

    /// The box around every feature, spanning all longitudes when one
    /// crosses the antimeridian.
    fn bounds(features: &[Feature]) -> Option<[f64; 4]> {
        features
            .iter()
            .map(Feature::extent)
            .reduce(|[w1, s1, e1, n1], [w2, s2, e2, n2]| {
                [w1.min(w2), s1.min(s2), e1.max(e2), n1.max(n2)]
            })
    }
}

#[derive(Debug, Serialize)]
pub struct Feature {
    #[serde(rename = "type")]
    kind: &'static str,
    geometry: og::Geometry,
    properties: Properties,
    #[serde(skip_serializing_if = "Option::is_none")]
    bbox: Option<[f64; 4]>,
}

impl Feature {
    pub fn is_osm(&self) -> bool {
        self.properties.source == "openstreetmap"
    }

    pub fn distance(&self) -> Option<f64> {
        self.properties.distance
    }

    fn extent(&self) -> [f64; 4] {
        match self.bbox {
            Some([west, south, east, north]) if west > east => [-180.0, south, 180.0, north],
            Some(bbox) => bbox,
            None => {
                let og::Geometry::Point {
                    coordinates: [lon, lat],
                } = self.geometry;
                [lon, lat, lon, lat]
            }
        }
    }
}

#[derive(Debug, Serialize)]
struct Properties {
    id: String,
    gid: String,
    layer: Layer,
    source: &'static str,
    source_id: String,
    name: String,
    label: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    housenumber: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    street: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    postalcode: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    neighbourhood: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    locality: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    county: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    region: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    region_a: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    country: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    country_code: Option<String>,
    /// Kilometres from the focus or queried point.
    #[serde(skip_serializing_if = "Option::is_none")]
    distance: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    addendum: Option<Addendum>,
}

#[derive(Debug, Serialize)]
struct Addendum {
    osm: OsmAddendum,
}

#[derive(Debug, Serialize)]
struct OsmAddendum {
    #[serde(skip_serializing_if = "Option::is_none")]
    phone: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    website: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    opening_hours: Option<String>,
}

impl From<og::Feature> for Feature {
    fn from(feature: og::Feature) -> Self {
        let og::Properties {
            id,
            layer,
            name,
            label,
            bbox,
            contact,
            opening_hours,
            address,
            context,
            distance_m,
        } = feature.properties;
        let layer = Layer::from(layer);
        let source = Source::from_og_id(&id);
        let (phone, website) = contact.map_or((None, None), |c| (c.phone, c.website));
        let addendum =
            (phone.is_some() || website.is_some() || opening_hours.is_some()).then_some(Addendum {
                osm: OsmAddendum {
                    phone,
                    website,
                    opening_hours,
                },
            });
        let country_code = address
            .country
            .or_else(|| context.country.as_ref()?.code.clone())
            .map(|code| code.to_ascii_uppercase());
        let region_a = context
            .region
            .as_ref()
            .and_then(|region| region.code.as_deref()?.split_once('-'))
            .map(|(_, subdivision)| subdivision.to_string());
        let properties = Properties {
            id: source.source_id(),
            gid: source.gid(layer),
            layer,
            source: source.name(),
            source_id: source.source_id(),
            name,
            label,
            housenumber: address.housenumber,
            street: address.street,
            postalcode: address.postcode,
            neighbourhood: context.neighbourhood.map(|area| area.name),
            locality: address.locality.or(context.locality.map(|area| area.name)),
            county: context.district.map(|area| area.name),
            region: address.region.or(context.region.map(|area| area.name)),
            region_a,
            country: context.country.map(|area| area.name),
            country_code,
            distance: distance_m.map(|metres| metres / 1000.0),
            addendum,
        };
        Self {
            kind: "Feature",
            geometry: feature.geometry,
            properties,
            bbox,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{json, Value};

    fn convert(fixture: &str) -> Value {
        let og: og::Collection = serde_json::from_str(fixture).unwrap();
        let features = og.features.into_iter().map(Feature::from).collect();
        serde_json::to_value(Collection::new(features)).unwrap()
    }

    #[test]
    fn a_poi_becomes_a_pelias_venue() {
        let collection = convert(include_str!("../tests/fixtures/autocomplete.json"));
        let feature = &collection["features"][0];
        assert_eq!(
            feature["properties"],
            json!({
                "id": "way/11",
                "gid": "openstreetmap:venue:way/11",
                "layer": "venue",
                "source": "openstreetmap",
                "source_id": "way/11",
                "name": feature["properties"]["name"],
                "label": feature["properties"]["label"],
                "housenumber": "12",
                "street": "King Street",
                "postalcode": "M5V 1A1",
                "locality": "Toronto",
                "region": "Ontario",
                "region_a": "ON",
                "country": "Canada",
                "country_code": "CA",
                "addendum": {"osm": {
                    "phone": "+1 416-555-0111",
                    "website": "https://queenbakery.example/",
                    "opening_hours": feature["properties"]["addendum"]["osm"]["opening_hours"],
                }},
            })
        );
        assert_eq!(
            feature["bbox"],
            json!([-79.0051, 42.99992, -79.0049, 43.00008])
        );
        assert_eq!(feature["geometry"]["type"], "Point");
        assert!(collection["bbox"].is_array());
    }

    #[test]
    fn gids_round_trip_through_og_ids() {
        for og_id in [
            "osm:node:123",
            "osm:way:11",
            "osm:relation:2",
            "derived:country:US",
        ] {
            let gid = Source::from_og_id(og_id).gid(Layer::Locality);
            let Ok(Gid::Known(source)) = gid.parse() else {
                panic!("{gid} did not parse");
            };
            assert_eq!(source.og_id(), og_id);
        }
    }

    #[test]
    fn gids_pelias_handed_out_resolve() {
        assert_eq!(
            "openstreetmap:address:way/11".parse::<Gid>(),
            Ok(Gid::Known(Source::Osm {
                osm_type: OsmType::Way,
                id: 11
            }))
        );
        assert_eq!(
            "whosonfirst:locality:101730401".parse::<Gid>(),
            Ok(Gid::Unknown)
        );
        assert!("openstreetmap:venue:node/x".parse::<Gid>().is_err());
        assert!("openstreetmap".parse::<Gid>().is_err());
    }

    #[test]
    fn a_box_across_the_antimeridian_spans_every_longitude() {
        let collection = convert(
            &json!({"features": [{
                "geometry": {"type": "Point", "coordinates": [179.5, -17.0]},
                "properties": {
                    "id": "osm:relation:1", "layer": "country", "name": "Fiji",
                    "label": "Fiji", "bbox": [176.0, -21.0, -178.0, -12.0],
                },
            }]})
            .to_string(),
        );
        assert_eq!(collection["bbox"], json!([-180.0, -21.0, 180.0, -12.0]));
    }
}
