//! What Wikidata adds to OpenStreetMap's places, baked into a SQLite file at build time.

use rusqlite::{Connection, OpenFlags, OptionalExtension};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::Path;
use std::sync::Mutex;
use url::Url;

use crate::wikidata::WikidataId;

pub const SCHEMA: &str = "
    CREATE TABLE item (wikidata_id INTEGER PRIMARY KEY, details TEXT NOT NULL);
";

/// Text by language code.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Localized(BTreeMap<String, String>);

impl FromIterator<(String, String)> for Localized {
    fn from_iter<I: IntoIterator<Item = (String, String)>>(texts: I) -> Self {
        Self(texts.into_iter().collect())
    }
}

impl Localized {
    /// The text and its language: the one asked for, else Wikidata's language-neutral text, else English.
    fn get<'a>(&'a self, language: &'a str) -> Option<(&'a str, &'a str)> {
        [language, "mul", "en"]
            .into_iter()
            .find_map(|language| Some((language, self.0.get(language)?.as_str())))
    }

    fn text(&self, language: &str) -> Option<String> {
        self.get(language).map(|(_, text)| text.to_string())
    }
}

/// An item's details, in every language.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct PlaceDetails<Architect = Localized> {
    pub descriptions: Localized,
    pub wikipedia_titles: Localized,
    pub opened_year: Option<u32>,
    pub established_year: Option<u32>,
    pub architects: Vec<Architect>,
    pub height_meters: Option<f64>,
}

impl<Architect> PlaceDetails<Architect> {
    pub fn with_architects<Other>(self, architects: Vec<Other>) -> PlaceDetails<Other> {
        PlaceDetails {
            descriptions: self.descriptions,
            wikipedia_titles: self.wikipedia_titles,
            opened_year: self.opened_year,
            established_year: self.established_year,
            architects,
            height_meters: self.height_meters,
        }
    }
}

/// An item's details, in one language.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct LocalizedDetails {
    #[serde(skip_serializing_if = "Option::is_none")]
    description: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    wikipedia_url: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    opened_year: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    established_year: Option<u32>,
    architects: Vec<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    height_meters: Option<f64>,
}

pub struct PlaceDetailsStore {
    connection: Mutex<Connection>,
}

impl PlaceDetailsStore {
    const ITEM_QUERY: &'static str = "SELECT details FROM item WHERE wikidata_id = ?1";

    pub fn open(path: &Path) -> anyhow::Result<Self> {
        Self::new(Connection::open_with_flags(
            path,
            OpenFlags::SQLITE_OPEN_READ_ONLY,
        )?)
    }

    pub fn new(connection: Connection) -> anyhow::Result<Self> {
        connection.prepare_cached(Self::ITEM_QUERY)?;
        Ok(Self {
            connection: Mutex::new(connection),
        })
    }

    pub fn find(&self, id: WikidataId, language: &str) -> anyhow::Result<Option<LocalizedDetails>> {
        let connection = self
            .connection
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        let details: Option<String> = connection
            .prepare_cached(Self::ITEM_QUERY)?
            .query_row([id.0], |row| row.get(0))
            .optional()?;
        details
            .map(|details| Ok(Self::localize(serde_json::from_str(&details)?, language)))
            .transpose()
    }

    fn localize(details: PlaceDetails, language: &str) -> LocalizedDetails {
        LocalizedDetails {
            description: details.descriptions.text(language),
            wikipedia_url: details
                .wikipedia_titles
                .get(language)
                .and_then(|(language, title)| Self::wikipedia_url(language, title)),
            opened_year: details.opened_year,
            established_year: details.established_year,
            architects: details
                .architects
                .iter()
                .filter_map(|names| names.text(language))
                .collect(),
            height_meters: details.height_meters,
        }
    }

    fn wikipedia_url(language: &str, title: &str) -> Option<String> {
        let mut url = Url::parse(&format!("https://{language}.wikipedia.org/wiki/")).ok()?;
        url.path_segments_mut()
            .ok()?
            .pop_if_empty()
            .push(&title.replace(' ', "_"));
        Some(url.into())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn store() -> PlaceDetailsStore {
        let connection = Connection::open_in_memory().unwrap();
        connection.execute_batch(SCHEMA).unwrap();
        connection
            .execute_batch(
                r#"INSERT INTO item VALUES (5317, '{
                    "descriptions": {"en": "observation tower", "es": "torre de observación"},
                    "wikipedia_titles": {"en": "Space Needle", "de": "Space Needle"},
                    "opened_year": 1962,
                    "established_year": null,
                    "architects": [{"mul": "John Graham"}],
                    "height_meters": 184.4
                }');"#,
            )
            .unwrap();
        PlaceDetailsStore::new(connection).unwrap()
    }

    #[test]
    fn details_come_in_the_language_or_else_english() {
        assert_eq!(
            store().find(WikidataId(5317), "es").unwrap(),
            Some(LocalizedDetails {
                description: Some("torre de observación".into()),
                wikipedia_url: Some("https://en.wikipedia.org/wiki/Space_Needle".into()),
                opened_year: Some(1962),
                established_year: None,
                architects: vec!["John Graham".into()],
                height_meters: Some(184.4),
            })
        );
    }

    #[test]
    fn an_item_not_baked_in_has_no_details() {
        assert_eq!(store().find(WikidataId(1), "en").unwrap(), None);
    }

    #[test]
    fn wikipedia_urls_escape_the_title() {
        assert_eq!(
            PlaceDetailsStore::wikipedia_url("en", "Who? What/Where").unwrap(),
            "https://en.wikipedia.org/wiki/Who%3F_What%2FWhere"
        );
    }
}
