//! Where OpenStreetMap's features are, for those tagged with a Wikidata item.

use geocoder::wikidata::WikidataId;
use geomedea::{Bounds, LngLat};
use std::collections::HashMap;
use std::io::BufRead;

/// Reads features in osmium's OPL format, with locations on their ways.
#[derive(Default)]
pub struct TaggedPlaces {
    /// By type and id, like `w123`.
    bounds: HashMap<FeatureId, Bounds>,
    tagged: Vec<(FeatureId, WikidataId)>,
    /// The relations within each relation.
    subrelations: Vec<(FeatureId, Vec<FeatureId>)>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
enum FeatureId {
    Node(u64),
    Way(u64),
    Relation(u64),
}

impl FeatureId {
    fn parse(text: &str) -> Option<Self> {
        let id = text.get(1..)?.parse().ok()?;
        match text.as_bytes()[0] {
            b'n' => Some(Self::Node(id)),
            b'w' => Some(Self::Way(id)),
            b'r' => Some(Self::Relation(id)),
            _ => None,
        }
    }
}

impl TaggedPlaces {
    /// Features of one item in the same cell of this many degrees count as one place.
    const CELL_DEGREES: f64 = 0.25;

    pub fn read(opl: impl BufRead) -> anyhow::Result<Self> {
        let mut places = Self::default();
        for line in opl.lines() {
            places.add_line(&line?);
        }
        places.resolve_subrelations();
        Ok(places)
    }

    fn add_line(&mut self, line: &str) {
        let Some(id) = line.split(' ').next().and_then(FeatureId::parse) else {
            return;
        };
        let field = |prefix: char| {
            line.split(' ')
                .skip(1)
                .find_map(move |field| field.strip_prefix(prefix))
        };
        let bounds = match id {
            FeatureId::Node(_) => field('x').zip(field('y')).and_then(Self::point),
            FeatureId::Way(_) => Self::union(
                field('N')
                    .into_iter()
                    .flat_map(|nodes| nodes.split(','))
                    .filter_map(|node| node.split_once('x')?.1.split_once('y'))
                    .filter_map(Self::point),
            ),
            FeatureId::Relation(_) => {
                let (relations, others): (Vec<_>, Vec<_>) = field('M')
                    .into_iter()
                    .flat_map(|members| members.split(','))
                    .filter_map(|member| FeatureId::parse(member.split('@').next()?))
                    .partition(|member| matches!(member, FeatureId::Relation(_)));
                if !relations.is_empty() {
                    self.subrelations.push((id, relations));
                }
                Self::union(
                    others
                        .iter()
                        .filter_map(|member| self.bounds.get(member).cloned()),
                )
            }
        };
        self.bounds.extend(bounds.map(|bounds| (id, bounds)));
        self.tagged
            .extend(WikidataId::of_opl_line(line).map(|item| (id, item)));
    }

    fn point((lng, lat): (&str, &str)) -> Option<Bounds> {
        let point = LngLat::degrees(lng.parse().ok()?, lat.parse().ok()?);
        Some(Bounds::from_corners(&point, &point))
    }

    fn union(bounds: impl Iterator<Item = Bounds>) -> Option<Bounds> {
        bounds.reduce(|mut union, bounds| {
            union.extend(&bounds);
            union
        })
    }

    /// Relations may hold each other in any order, or in a loop, so this repeats until nothing grows.
    fn resolve_subrelations(&mut self) {
        loop {
            let mut grew = false;
            for (id, members) in &self.subrelations {
                let before = self.bounds.get(id).cloned();
                let after = Self::union(
                    before.iter().cloned().chain(
                        members
                            .iter()
                            .filter_map(|member| self.bounds.get(member).cloned()),
                    ),
                );
                if after != before {
                    grew = true;
                    self.bounds.extend(after.map(|bounds| (*id, bounds)));
                }
            }
            if !grew {
                return;
            }
        }
    }

    /// Each item's places.
    pub fn places(&self) -> impl Iterator<Item = (WikidataId, Bounds)> {
        let mut places: HashMap<(WikidataId, [i32; 2]), Bounds> = HashMap::new();
        for (id, item) in &self.tagged {
            let Some(bounds) = self.bounds.get(id) else {
                continue;
            };
            places
                .entry((*item, Self::cell(bounds)))
                .and_modify(|place| place.extend(bounds))
                .or_insert_with(|| bounds.clone());
        }
        places.into_iter().map(|((item, _), bounds)| (item, bounds))
    }

    fn cell(bounds: &Bounds) -> [i32; 2] {
        let (min, max) = (bounds.min(), bounds.max());
        [
            min.lng_degrees() + max.lng_degrees(),
            min.lat_degrees() + max.lat_degrees(),
        ]
        .map(|sum| (sum / 2.0 / Self::CELL_DEGREES).floor() as i32)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn places(opl: &str) -> Vec<(u32, [f64; 4])> {
        let mut places: Vec<_> = TaggedPlaces::read(opl.as_bytes())
            .unwrap()
            .places()
            .map(|(item, bounds)| {
                let (min, max) = (bounds.min(), bounds.max());
                let corners = [
                    min.lng_degrees(),
                    min.lat_degrees(),
                    max.lng_degrees(),
                    max.lat_degrees(),
                ];
                (item.0, corners)
            })
            .collect();
        places.sort_by(|a, b| a.partial_cmp(b).unwrap());
        places
    }

    #[test]
    fn a_relation_covers_its_members_and_their_relations() {
        let opl = "\
n1 T x5 y6
w1 T Nn2x1y2,n3x3y1,n4xy
r1 Twikidata=Q1 Mr2@,n1@stop
r2 T Mr1@,w1@outer";
        assert_eq!(places(opl), [(1, [1.0, 1.0, 5.0, 6.0])]);
    }

    #[test]
    fn only_an_items_nearby_features_are_one_place() {
        let opl = "\
n1 Twikidata=Q1 x1.01 y1.01
n2 Twikidata=Q1 x1.02 y1.02
n3 Twikidata=Q1 x50 y1";
        assert_eq!(
            places(opl),
            [(1, [1.01, 1.01, 1.02, 1.02]), (1, [50.0, 1.0, 50.0, 1.0])]
        );
    }

    #[test]
    fn features_without_a_location_are_no_place() {
        assert_eq!(places("w1 Twikidata=Q1 Nn1,n2\nr1 Twikidata=Q2 Mw9@"), []);
    }
}
