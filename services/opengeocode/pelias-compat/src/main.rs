//! Serves Pelias's v1 search API from OpenGeocode, for clients that still speak Pelias.

mod og;
mod pelias;

use actix_web::http::StatusCode;
use actix_web::{web, App, HttpResponse, HttpServer, ResponseError};
use pelias::{Collection, Feature, Gid};
use serde::Deserialize;
use std::fmt;

#[derive(Debug)]
enum Error {
    BadRequest(String),
    Upstream(String),
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        match self {
            Self::BadRequest(message) | Self::Upstream(message) => f.write_str(message),
        }
    }
}

impl ResponseError for Error {
    fn status_code(&self) -> StatusCode {
        match self {
            Self::BadRequest(_) => StatusCode::BAD_REQUEST,
            Self::Upstream(_) => StatusCode::BAD_GATEWAY,
        }
    }

    fn error_response(&self) -> HttpResponse {
        HttpResponse::build(self.status_code()).json(Collection::error(self.to_string()))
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

/// The query parameters of one OpenGeocode request.
#[derive(Clone, Default)]
struct OgQuery(Vec<(&'static str, String)>);

impl OgQuery {
    fn with(mut self, key: &'static str, value: Option<impl ToString>) -> Self {
        if let Some(value) = value {
            self.0.push((key, value.to_string()));
        }
        self
    }
}

struct OpenGeocode {
    base: String,
    client: reqwest::Client,
}

impl OpenGeocode {
    async fn get(&self, endpoint: &str, query: &OgQuery) -> Result<Vec<Feature>, Error> {
        let response = self
            .client
            .get(format!("{}/{endpoint}", self.base))
            .query(&query.0)
            .send()
            .await
            .map_err(|e| Error::Upstream(e.to_string()))?;
        let status = response.status();
        if status.is_client_error() {
            let body = response.text().await.unwrap_or_default();
            return Err(Error::BadRequest(body));
        }
        let collection: og::Collection = response
            .error_for_status()
            .map_err(|e| Error::Upstream(e.to_string()))?
            .json()
            .await
            .map_err(|e| Error::Upstream(e.to_string()))?;
        Ok(collection.features.into_iter().map(Feature::from).collect())
    }

    /// Suggestions for the text, falling back to it as a whole place name,
    /// then as an address, as Pelias's autocomplete finds both.
    async fn autocomplete(&self, params: AutocompleteParams) -> Result<Collection, Error> {
        let focus = match (params.focus_lon, params.focus_lat) {
            (Some(lon), Some(lat)) => Some(format!("{lon},{lat}")),
            (None, None) => None,
            _ => return Err(Error::BadRequest("focus needs both lat and lon".into())),
        };
        let query = OgQuery::default()
            .with("q", Some(params.text))
            .with("focus", focus);
        let mut features = Vec::new();
        for endpoint in ["autocomplete", "places", "geocode"] {
            features = self.get(endpoint, &query).await?;
            if !features.is_empty() {
                break;
            }
        }
        Ok(Collection::new(features))
    }

    async fn place(&self, params: PlaceParams) -> Result<Collection, Error> {
        let gids = params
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
        let query = OgQuery::default().with("ids", Some(og_ids.join(",")));
        Ok(Collection::new(self.get("places", &query).await?))
    }

    /// The nearest venues, then og's nearest address or street and the areas
    /// holding the point, as Pelias's reverse ranks venues among the rest.
    async fn reverse(&self, params: ReverseParams) -> Result<Collection, Error> {
        const MAX_RADIUS_METRES: f64 = 1000.0;
        const SIZE: usize = 10;
        let query = OgQuery::default()
            .with("lat", Some(params.lat))
            .with("lon", Some(params.lon))
            .with(
                "radius",
                params.radius.map(|km| (km * 1000.0).min(MAX_RADIUS_METRES)),
            );
        let venues = query
            .clone()
            .with("layer", Some("poi"))
            .with("limit", Some(SIZE));
        let mut features = self.get("reverse", &venues).await?;
        features.extend(self.get("reverse", &query).await?);
        if params.sources.as_deref() == Some("osm") {
            features.retain(Feature::is_osm);
        }
        // Areas have no distance; they hold the point, so they follow.
        let distance = |feature: &Feature| feature.distance().unwrap_or(f64::INFINITY);
        features.sort_by(|a, b| distance(a).total_cmp(&distance(b)));
        features.truncate(SIZE);
        Ok(Collection::new(features))
    }

    async fn is_ready(&self) -> bool {
        let response = self
            .client
            .get(format!("{}/readyz", self.base))
            .send()
            .await;
        response.is_ok_and(|response| response.status().is_success())
    }
}

async fn autocomplete(
    og: web::Data<OpenGeocode>,
    params: web::Query<AutocompleteParams>,
) -> Result<web::Json<Collection>, Error> {
    og.autocomplete(params.into_inner()).await.map(web::Json)
}

async fn place(
    og: web::Data<OpenGeocode>,
    params: web::Query<PlaceParams>,
) -> Result<web::Json<Collection>, Error> {
    og.place(params.into_inner()).await.map(web::Json)
}

async fn reverse(
    og: web::Data<OpenGeocode>,
    params: web::Query<ReverseParams>,
) -> Result<web::Json<Collection>, Error> {
    og.reverse(params.into_inner()).await.map(web::Json)
}

async fn ready(og: web::Data<OpenGeocode>) -> HttpResponse {
    if og.is_ready().await {
        HttpResponse::Ok().finish()
    } else {
        HttpResponse::ServiceUnavailable().finish()
    }
}

#[actix_web::main]
async fn main() -> std::io::Result<()> {
    env_logger::init();
    let base =
        std::env::var("OPENGEOCODE_URL").unwrap_or_else(|_| "http://opengeocode:8080".into());
    let port = std::env::var("PORT")
        .map_or(Ok(8000), |port| port.parse())
        .expect("PORT must be a port number");
    let og = web::Data::new(OpenGeocode {
        base: base.trim_end_matches('/').to_string(),
        client: reqwest::Client::new(),
    });
    log::info!("serving on port {port}, from OpenGeocode at {}", og.base);
    HttpServer::new(move || {
        App::new()
            .app_data(og.clone())
            .app_data(
                web::QueryConfig::default()
                    .error_handler(|err, _| Error::BadRequest(err.to_string()).into()),
            )
            .route("/health/ready", web::get().to(ready))
            .route("/v1/autocomplete", web::get().to(autocomplete))
            .route("/v1/place", web::get().to(place))
            .route("/v1/reverse", web::get().to(reverse))
    })
    .bind(("0.0.0.0", port))?
    .run()
    .await
}
