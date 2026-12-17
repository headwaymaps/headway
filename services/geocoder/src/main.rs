//! Serves Pelias's v1 search API from OpenGeocode, plus details from Wikidata.

mod pelias_compat;

use actix_web::dev::Payload;
use actix_web::http::header::{AcceptLanguage, Header, Preference};
use actix_web::http::StatusCode;
use actix_web::rt::time::timeout;
use actix_web::{web, App, FromRequest, HttpRequest, HttpResponse, HttpServer, ResponseError};
use anyhow::Context;
use geocoder::place_details::PlaceDetailsStore;
use open_geocode::api::{ForwardCollection, ReverseCollection};
use open_geocode::geocoder::Geocoder;
use open_geocode::record::Layer;
use open_geocode::reverse::GeocodeOptions;
use open_geocode::search::TextSearchOptions;
use pelias_compat::{Collection, Feature, Gid};
use serde::Deserialize;
use std::convert::Infallible;
use std::fmt;
use std::future::Ready;
use std::path::PathBuf;
use std::sync::Arc;
use std::time::{Duration, Instant};
use tokio::sync::Semaphore;

#[derive(Debug)]
enum Error {
    BadRequest(String),
    Busy,
    Internal(String),
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        match self {
            Self::BadRequest(message) | Self::Internal(message) => f.write_str(message),
            Self::Busy => f.write_str("too many searches are waiting"),
        }
    }
}

impl ResponseError for Error {
    fn status_code(&self) -> StatusCode {
        match self {
            Self::BadRequest(_) => StatusCode::BAD_REQUEST,
            Self::Busy => StatusCode::SERVICE_UNAVAILABLE,
            Self::Internal(_) => StatusCode::INTERNAL_SERVER_ERROR,
        }
    }

    fn error_response(&self) -> HttpResponse {
        HttpResponse::build(self.status_code()).json(Collection::error(self.to_string()))
    }
}

impl From<open_geocode::Error> for Error {
    fn from(error: open_geocode::Error) -> Self {
        if error.is_caller_error() {
            Self::BadRequest(error.to_string())
        } else {
            log::error!("{error}");
            Self::Internal(error.to_string())
        }
    }
}

#[derive(Debug, Deserialize)]
struct AutocompleteParams {
    text: String,
    #[serde(rename = "focus.point.lat")]
    focus_lat: Option<f64>,
    #[serde(rename = "focus.point.lon")]
    focus_lon: Option<f64>,
}

#[derive(Debug, Deserialize)]
struct PlaceParams {
    ids: String,
}

#[derive(Debug, Deserialize)]
struct ReverseParams {
    #[serde(rename = "point.lat")]
    lat: f64,
    #[serde(rename = "point.lon")]
    lon: f64,
    /// Kilometres.
    #[serde(rename = "boundary.circle.radius")]
    radius: Option<f64>,
    sources: Option<String>,
}

/// A Pelias formatted request, answered from OpenGeocode.
trait Lookup: Send + 'static {
    fn answer(self, geocoder: &Geocoder) -> Result<Collection, Error>;
}

impl Lookup for AutocompleteParams {
    /// Suggestions for the text, falling back to it as a whole place name,
    /// then as an address, as Pelias's autocomplete finds both.
    fn answer(self, geocoder: &Geocoder) -> Result<Collection, Error> {
        let focus = match (self.focus_lon, self.focus_lat) {
            (Some(lon), Some(lat)) => Some([lon, lat]),
            (None, None) => None,
            _ => return Err(Error::BadRequest("focus needs both lat and lon".into())),
        };
        let options = TextSearchOptions {
            focus,
            ..TextSearchOptions::new(self.text, 0)
        };
        let mut found = geocoder.autocomplete(options.clone())?;
        if found.features.is_empty() {
            found = geocoder.places(options.clone())?;
        }
        if found.features.is_empty() {
            found = geocoder.geocode(options)?;
        }
        Ok(Collection::new(forward_features(found)))
    }
}

impl Lookup for PlaceParams {
    fn answer(self, geocoder: &Geocoder) -> Result<Collection, Error> {
        let gids = self
            .ids
            .split(',')
            .map(str::parse)
            .collect::<Result<Vec<Gid>, _>>()
            .map_err(Error::BadRequest)?;
        let og_ids: Vec<String> = gids
            .iter()
            .filter_map(|gid| match gid {
                Gid::Known(source) => Some(source.og_id()),
                Gid::Unknown => None,
            })
            .collect();
        if og_ids.is_empty() {
            return Ok(Collection::new(Vec::new()));
        }
        Ok(Collection::new(forward_features(
            geocoder.places_by_id(&og_ids)?,
        )))
    }
}

impl Lookup for ReverseParams {
    /// The nearest venues, then og's nearest address or street and the areas
    /// holding the point, as Pelias's reverse ranks venues among the rest.
    fn answer(self, geocoder: &Geocoder) -> Result<Collection, Error> {
        const MAX_RADIUS_METRES: f64 = 1000.0;
        const SIZE: usize = 10;
        let mut nearest = GeocodeOptions::at(self.lon, self.lat);
        if let Some(km) = self.radius {
            nearest.radius_m = (km * 1000.0).clamp(0.0, MAX_RADIUS_METRES);
        }
        let venues = GeocodeOptions {
            layer: Some(Layer::Poi),
            ..nearest
        };
        let mut features = reverse_features(geocoder.reverse(venues, SIZE)?);
        features.extend(reverse_features(geocoder.reverse(nearest, 1)?));
        if self.sources.as_deref() == Some("osm") {
            features.retain(Feature::is_osm);
        }
        // Areas have no distance; they hold the point, so they follow.
        let distance = |feature: &Feature| feature.distance().unwrap_or(f64::INFINITY);
        features.sort_by(|a, b| distance(a).total_cmp(&distance(b)));
        features.truncate(SIZE);
        Ok(Collection::new(features))
    }
}

fn forward_features(collection: ForwardCollection) -> Vec<Feature> {
    collection.features.into_iter().map(Feature::from).collect()
}

fn reverse_features(collection: ReverseCollection) -> Vec<Feature> {
    collection.features.into_iter().map(Feature::from).collect()
}

struct PlaceSearch {
    geocoder: Geocoder,
    place_details: PlaceDetailsStore,
}

impl PlaceSearch {
    fn answer(&self, lookup: impl Lookup, language: &Language) -> Result<Collection, Error> {
        const TIMEOUT: Duration = Duration::from_secs(1);
        let found = self
            .geocoder
            .within(TIMEOUT, |geocoder| Ok(lookup.answer(geocoder)))??;
        Ok(found.with_details(&self.place_details, &language.0))
    }
}

/// The language the client prefers, like `es`.
struct Language(String);

impl Default for Language {
    fn default() -> Self {
        Self("en".to_string())
    }
}

impl FromRequest for Language {
    type Error = Infallible;
    type Future = Ready<Result<Self, Infallible>>;

    fn from_request(request: &HttpRequest, _: &mut Payload) -> Self::Future {
        let preferred =
            AcceptLanguage::parse(request)
                .ok()
                .and_then(|accepted| match accepted.preference() {
                    Preference::Specific(tag) => Some(Self(tag.primary_language().to_string())),
                    Preference::Any => None,
                });
        std::future::ready(Ok(preferred.unwrap_or_default()))
    }
}

/// Runs as many lookups at once as there are threads for them.
struct Lookups {
    search: Arc<PlaceSearch>,
    slots: Arc<Semaphore>,
}

impl Lookups {
    const MAX_WAIT: Duration = Duration::from_secs(1);

    async fn run(&self, lookup: impl Lookup, language: Language) -> Result<Collection, Error> {
        let slot = timeout(Self::MAX_WAIT, self.slots.clone().acquire_owned())
            .await
            .map_err(|_| Error::Busy)?
            .map_err(|e| Error::Internal(e.to_string()))?;
        let search = self.search.clone();
        web::block(move || {
            // The lookup outlives a request whose client leaves, so it holds the slot.
            let _slot = slot;
            search.answer(lookup, &language)
        })
        .await
        .map_err(|e| Error::Internal(e.to_string()))?
    }
}

async fn respond<L: Lookup>(
    lookups: web::Data<Lookups>,
    lookup: web::Query<L>,
    language: Language,
) -> Result<web::Json<Collection>, Error> {
    lookups
        .run(lookup.into_inner(), language)
        .await
        .map(web::Json)
}

async fn alive() -> HttpResponse {
    HttpResponse::Ok().finish()
}

/// Ready when a search on the threads that serve users succeeds.
async fn ready(lookups: web::Data<Lookups>) -> Result<HttpResponse, Error> {
    let search = AutocompleteParams {
        text: "station".into(),
        focus_lat: None,
        focus_lon: None,
    };
    lookups.run(search, Language::default()).await?;
    Ok(HttpResponse::Ok().finish())
}

#[actix_web::main]
async fn main() -> anyhow::Result<()> {
    env_logger::init();
    let pack = PathBuf::from(std::env::var("PACK").unwrap_or_else(|_| "/data/pack".into()));
    let port = std::env::var("PORT")
        .map_or(Ok(8000), |port| port.parse())
        .context("PORT must be a port number")?;
    let place_details = PathBuf::from(
        std::env::var("PLACE_DETAILS_PATH")
            .unwrap_or_else(|_| "/place-details/place-details.sqlite".into()),
    );
    let threads = std::thread::available_parallelism()?.get();
    log::info!("opening {}", pack.display());
    let opening = Instant::now();
    let geocoder = Geocoder::open(&pack).with_context(|| format!("opening {}", pack.display()))?;
    log::info!("opened {} in {:.1?}", pack.display(), opening.elapsed());
    let lookups = web::Data::new(Lookups {
        search: Arc::new(PlaceSearch {
            geocoder,
            place_details: PlaceDetailsStore::open(&place_details)
                .with_context(|| format!("opening {}", place_details.display()))?,
        }),
        slots: Arc::new(Semaphore::new(threads)),
    });
    log::info!("serving {} on port {port}", pack.display());
    HttpServer::new(move || {
        App::new()
            .app_data(lookups.clone())
            .app_data(
                web::QueryConfig::default()
                    .error_handler(|err, _| Error::BadRequest(err.to_string()).into()),
            )
            .route("/health/alive", web::get().to(alive))
            .route("/health/ready", web::get().to(ready))
            .route(
                "/v1/autocomplete",
                web::get().to(respond::<AutocompleteParams>),
            )
            .route("/v1/place", web::get().to(respond::<PlaceParams>))
            .route("/v1/reverse", web::get().to(respond::<ReverseParams>))
    })
    // One worker, so every lookup shares one pool with a thread per CPU.
    .workers(1)
    .worker_max_blocking_threads(threads)
    .bind(("0.0.0.0", port))?
    .run()
    .await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use actix_web::test::TestRequest;

    #[actix_web::test]
    async fn the_preferred_language_is_the_highest_ranked() {
        for (header, expected) in [
            ("es-MX,es;q=0.9,en;q=0.8", "es"),
            ("en;q=0.5,de", "de"),
            ("*", "en"),
            ("", "en"),
        ] {
            let request = TestRequest::default()
                .insert_header(("Accept-Language", header))
                .to_http_request();
            let Ok(Language(language)) = Language::extract(&request).await;
            assert_eq!(language, expected, "{header}");
        }
    }
}
