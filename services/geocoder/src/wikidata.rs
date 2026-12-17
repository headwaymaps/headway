//! Wikidata's entities, as its JSON dumps write them.

use serde::{de, Deserialize, Deserializer, Serialize, Serializer};
use std::collections::BTreeMap;
use std::fmt;
use std::str::FromStr;

use crate::place_details::{Localized, PlaceDetails};

/// A Wikidata item's number, written like `Q5317`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub struct WikidataId(pub u32);

impl FromStr for WikidataId {
    type Err = String;

    fn from_str(s: &str) -> Result<Self, String> {
        s.strip_prefix('Q')
            .filter(|digits| digits.bytes().all(|b| b.is_ascii_digit()))
            .and_then(|digits| digits.parse().ok())
            .map(Self)
            .ok_or_else(|| format!("expected a Wikidata id like Q5317, not {s}"))
    }
}

impl fmt::Display for WikidataId {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        write!(f, "Q{}", self.0)
    }
}

impl Serialize for WikidataId {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.collect_str(self)
    }
}

impl<'de> Deserialize<'de> for WikidataId {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        String::deserialize(deserializer)?
            .parse()
            .map_err(de::Error::custom)
    }
}

impl WikidataId {
    /// The item a feature is tagged with, from a line of osmium's OPL format.
    pub fn of_opl_line(line: &str) -> Option<Self> {
        line.split(' ')
            .find_map(|field| field.strip_prefix('T'))?
            .split(',')
            .find_map(|tag| tag.strip_prefix("wikidata="))?
            .parse()
            .ok()
    }

    /// The item a dump line is about, without parsing the rest of it.
    pub fn of_dump_line(line: &[u8]) -> Option<Self> {
        const KEY: &[u8] = br#""id":""#;
        let start = line
            .get(..64)?
            .windows(KEY.len())
            .position(|window| window == KEY)?
            + KEY.len();
        let length = line[start..].iter().position(|byte| *byte == b'"')?;
        std::str::from_utf8(&line[start..start + length])
            .ok()?
            .parse()
            .ok()
    }
}

#[derive(Debug, Deserialize)]
pub struct Entity {
    #[serde(default, deserialize_with = "map_or_empty_list")]
    labels: BTreeMap<String, Text>,
    #[serde(default, deserialize_with = "map_or_empty_list")]
    descriptions: BTreeMap<String, Text>,
    #[serde(default, deserialize_with = "map_or_empty_list")]
    sitelinks: BTreeMap<String, Sitelink>,
    #[serde(default, deserialize_with = "default_if_empty_list")]
    claims: Claims,
}

#[derive(Debug, Deserialize)]
struct Text {
    value: String,
}

#[derive(Debug, Deserialize)]
struct Sitelink {
    title: String,
}

#[derive(Debug, Default, Deserialize)]
struct Claims {
    #[serde(default, rename = "P84")]
    architect: Vec<Claim<Item>>,
    #[serde(default, rename = "P571")]
    inception: Vec<Claim<Time>>,
    #[serde(default, rename = "P1619")]
    opened: Vec<Claim<Time>>,
    #[serde(default, rename = "P2048")]
    height: Vec<Claim<Quantity>>,
}

#[derive(Debug, Deserialize)]
struct Claim<T> {
    mainsnak: Snak<T>,
    rank: Rank,
}

#[derive(Debug, Deserialize)]
struct Snak<T> {
    /// Absent when the value is unknown, or known not to exist.
    datavalue: Option<DataValue<T>>,
}

#[derive(Debug, Deserialize)]
struct DataValue<T> {
    value: T,
}

#[derive(Debug, PartialEq, Deserialize)]
#[serde(rename_all = "lowercase")]
enum Rank {
    Preferred,
    Normal,
    Deprecated,
}

#[derive(Debug, Deserialize)]
struct Item {
    id: WikidataId,
}

#[derive(Debug, Deserialize)]
struct Time {
    /// Like `+1962-04-21T00:00:00Z`.
    time: String,
    precision: u8,
}

impl Time {
    const YEAR_PRECISION: u8 = 9;

    /// The year, when it's known that precisely and is in the common era.
    fn year(&self) -> Option<u32> {
        if self.precision < Self::YEAR_PRECISION {
            return None;
        }
        self.time.strip_prefix('+')?.split('-').next()?.parse().ok()
    }
}

#[derive(Debug, Deserialize)]
struct Quantity {
    amount: String,
    /// The unit's item, like `http://www.wikidata.org/entity/Q11573`.
    unit: String,
}

impl Quantity {
    fn meters(&self) -> Option<f64> {
        let meters_per_unit = match self.unit.rsplit('/').next()? {
            "Q11573" => 1.0,
            "Q3710" => 0.3048,
            _ => return None,
        };
        Some(self.amount.parse::<f64>().ok()? * meters_per_unit)
    }
}

impl<T> Claim<T> {
    /// The preferred values, or else the normal ones.
    fn best(claims: &[Self]) -> Vec<&T> {
        [Rank::Preferred, Rank::Normal]
            .iter()
            .map(|rank| {
                claims
                    .iter()
                    .filter(|claim| claim.rank == *rank)
                    .filter_map(|claim| Some(&claim.mainsnak.datavalue.as_ref()?.value))
                    .collect::<Vec<_>>()
            })
            .find(|values| !values.is_empty())
            .unwrap_or_default()
    }
}

impl Claim<Time> {
    fn earliest_year(claims: &[Self]) -> Option<u32> {
        Self::best(claims).into_iter().filter_map(Time::year).min()
    }
}

impl Entity {
    pub fn names(&self) -> Localized {
        Self::localized(&self.labels)
    }

    /// The details, with the architects still to be named.
    pub fn place_details(&self) -> PlaceDetails<WikidataId> {
        PlaceDetails {
            descriptions: Self::localized(&self.descriptions),
            wikipedia_titles: self.wikipedia_titles(),
            opened_year: Claim::earliest_year(&self.claims.opened),
            established_year: Claim::earliest_year(&self.claims.inception),
            architects: Claim::best(&self.claims.architect)
                .into_iter()
                .map(|item| item.id)
                .collect(),
            height_meters: Claim::best(&self.claims.height)
                .into_iter()
                .filter_map(Quantity::meters)
                .reduce(f64::max),
        }
    }

    fn localized(texts: &BTreeMap<String, Text>) -> Localized {
        texts
            .iter()
            .map(|(language, text)| (language.clone(), text.value.clone()))
            .collect()
    }

    fn wikipedia_titles(&self) -> Localized {
        const OTHER_WIKIS: &[&str] = &[
            "abstract",
            "commons",
            "foundation",
            "mediawiki",
            "meta",
            "outreach",
            "sources",
            "species",
            "wikidata",
            "wikifunctions",
            "wikimania",
        ];
        self.sitelinks
            .iter()
            .filter_map(|(site, link)| {
                let language = site.strip_suffix("wiki")?;
                (!OTHER_WIKIS.contains(&language))
                    .then(|| (language.replace('_', "-"), link.title.clone()))
            })
            .collect()
    }
}

/// The dumps write an empty map as `[]`.
#[derive(Deserialize)]
#[serde(untagged)]
enum OrEmptyList<T> {
    Value(T),
    Empty([(); 0]),
}

fn map_or_empty_list<'de, D, T>(deserializer: D) -> Result<BTreeMap<String, T>, D::Error>
where
    D: Deserializer<'de>,
    T: Deserialize<'de>,
{
    default_if_empty_list(deserializer)
}

fn default_if_empty_list<'de, D, T>(deserializer: D) -> Result<T, D::Error>
where
    D: Deserializer<'de>,
    T: Deserialize<'de> + Default,
{
    Ok(match OrEmptyList::deserialize(deserializer)? {
        OrEmptyList::Value(value) => value,
        OrEmptyList::Empty(_) => T::default(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn details(entity: serde_json::Value) -> PlaceDetails<WikidataId> {
        serde_json::from_value::<Entity>(entity)
            .unwrap()
            .place_details()
    }

    fn claim(rank: &str, value: serde_json::Value) -> serde_json::Value {
        json!({"rank": rank, "mainsnak": {"snaktype": "value", "datavalue": {"value": value}}})
    }

    #[test]
    fn wikidata_ids_are_q_and_digits() {
        assert_eq!("Q5317".parse(), Ok(WikidataId(5317)));
        for malformed in ["5317", "Q", "Q+5", "q5317", "Q1;Q2", "P31"] {
            assert!(malformed.parse::<WikidataId>().is_err(), "{malformed}");
        }
    }

    #[test]
    fn finds_the_item_a_feature_is_tagged_with() {
        let line = "w12903132 Tbrand:wikidata=Q1,name=Space%20%Needle,wikidata=Q5317 Nn1,n2";
        assert_eq!(WikidataId::of_opl_line(line), Some(WikidataId(5317)));
        for line in ["n1 Tbrand:wikidata=Q1", "n1 Twikidata=Q1;Q2", "n1 T", ""] {
            assert_eq!(WikidataId::of_opl_line(line), None, "{line}");
        }
    }

    #[test]
    fn finds_the_item_a_dump_line_is_about() {
        let padding = " ".repeat(64);
        let line = format!(r#"{{"type":"item","id":"Q31","labels":{{}}}},{padding}"#);
        assert_eq!(
            WikidataId::of_dump_line(line.as_bytes()),
            Some(WikidataId(31))
        );
        let property = format!(r#"{{"type":"property","id":"P31"}}{padding}"#);
        assert_eq!(WikidataId::of_dump_line(property.as_bytes()), None);
        assert_eq!(WikidataId::of_dump_line(b"["), None);
    }

    #[test]
    fn empty_maps_may_be_lists() {
        let empty = details(json!({
            "labels": [], "descriptions": [], "sitelinks": [], "claims": []
        }));
        assert_eq!(
            empty,
            PlaceDetails::<Localized>::default().with_architects(vec![])
        );
    }

    #[test]
    fn preferred_values_win_and_deprecated_ones_never_count() {
        let time = |time: &str, precision: u8| json!({"time": time, "precision": precision});
        let found = details(json!({"claims": {
            "P1619": [
                claim("deprecated", time("+1900-00-00T00:00:00Z", 9)),
                claim("normal", time("+1950-00-00T00:00:00Z", 9)),
                claim("preferred", time("+1962-04-21T00:00:00Z", 11)),
            ],
            "P571": [claim("normal", time("+1900-00-00T00:00:00Z", 7))],
            "P84": [
                {"rank": "normal", "mainsnak": {"snaktype": "somevalue"}},
                claim("normal", json!({"id": "Q7"})),
            ],
        }}));
        assert_eq!(found.opened_year, Some(1962));
        assert_eq!(
            found.established_year, None,
            "a century is too vague to show"
        );
        assert_eq!(found.architects, [WikidataId(7)]);
    }

    #[test]
    fn heights_convert_to_meters() {
        let height = |unit: &str| {
            let unit = format!("http://www.wikidata.org/entity/{unit}");
            details(json!({"claims": {
                "P2048": [claim("normal", json!({"amount": "+100", "unit": unit}))]
            }}))
            .height_meters
        };
        assert_eq!(height("Q11573"), Some(100.0));
        assert_eq!(height("Q3710"), Some(100.0 * 0.3048));
        assert_eq!(height("Q1"), None);
    }

    #[test]
    fn only_wikipedias_become_wikipedia_titles() {
        let found = details(json!({"sitelinks": {
            "zh_yuewiki": {"title": "太空針塔"},
            "commonswiki": {"title": "Space Needle"},
            "enwikivoyage": {"title": "Seattle"},
        }}));
        assert_eq!(
            found.wikipedia_titles,
            Localized::from_iter([("zh-yue".to_string(), "太空針塔".to_string())])
        );
    }
}
