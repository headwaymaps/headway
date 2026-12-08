//! The parts of OpenGeocode's responses that Pelias clients need.

use serde::{Deserialize, Serialize};

#[derive(Debug, Deserialize)]
pub struct Collection {
    pub features: Vec<Feature>,
}

#[derive(Debug, Deserialize)]
pub struct Feature {
    pub geometry: Geometry,
    pub properties: Properties,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(tag = "type")]
pub enum Geometry {
    Point { coordinates: [f64; 2] },
}

#[derive(Debug, Deserialize)]
pub struct Properties {
    pub id: String,
    pub layer: Layer,
    pub name: String,
    pub label: String,
    pub bbox: Option<[f64; 4]>,
    pub contact: Option<Contact>,
    pub opening_hours: Option<String>,
    #[serde(default)]
    pub address: Address,
    #[serde(default)]
    pub context: Context,
    pub distance_m: Option<f64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Layer {
    Address,
    Country,
    District,
    Interpolation,
    Locality,
    Neighbourhood,
    Place,
    Poi,
    Postcode,
    Region,
    Street,
}

#[derive(Debug, Deserialize)]
pub struct Contact {
    pub phone: Option<String>,
    pub website: Option<String>,
}

#[derive(Debug, Default, Deserialize)]
pub struct Address {
    pub housenumber: Option<String>,
    pub street: Option<String>,
    pub postcode: Option<String>,
    pub locality: Option<String>,
    pub region: Option<String>,
    pub country: Option<String>,
}

#[derive(Debug, Default, Deserialize)]
pub struct Context {
    pub neighbourhood: Option<Area>,
    pub locality: Option<Area>,
    pub district: Option<Area>,
    pub region: Option<Area>,
    pub country: Option<Area>,
}

#[derive(Debug, Deserialize)]
pub struct Area {
    pub name: String,
    pub code: Option<String>,
}
