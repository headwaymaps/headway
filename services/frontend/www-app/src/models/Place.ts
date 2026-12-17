import { localizeAddress, DistanceUnits } from '../utils/models';
import PeliasClient from 'src/services/PeliasClient';
import { LngLat, LngLatBounds, type MapGeoJSONFeature } from 'maplibre-gl';
import { capitalize, startCase } from 'lodash';
import OSMID from './OSMID';
import PlaceKind from './PlaceKind';

/// PlaceId can be either a LngLat or a gid (but not both).
type GID = string;
export class PlaceId {
  public readonly location?: LngLat | undefined;
  public readonly gid?: GID | undefined;
  /// What kind of place it is, when it was found by searching for that kind.
  public readonly kind?: PlaceKind | undefined;

  constructor(location?: LngLat, gid?: GID, kind?: PlaceKind) {
    this.kind = kind;
    if (location) {
      this.location = location;
    } else if (gid) {
      this.gid = gid;
    } else {
      throw new Error('PlaceId requires either location or gid');
    }
  }

  static location(location: LngLat, kind?: PlaceKind): PlaceId {
    return new PlaceId(location, undefined, kind);
  }

  static gid(gid: GID, kind?: PlaceKind): PlaceId {
    return new PlaceId(undefined, gid, kind);
  }

  serialized(): string {
    const place = this.location
      ? `${this.location.lat},${this.location.lng}`
      : this.gid!;
    return this.kind ? `${place},${this.kind.id}` : place;
  }

  public urlEncoded(): string {
    return encodeURIComponent(this.serialized());
  }

  public static urlDecoded(urlEncoded: string): PlaceId {
    const decoded = decodeURIComponent(urlEncoded);
    return PlaceId.deserialize(decoded);
  }

  public static deserialize(serialized: string): PlaceId {
    const kind = PlaceKind.all.find(({ id }) => serialized.endsWith(`,${id}`));
    const place = kind
      ? serialized.slice(0, -`,${kind.id}`.length)
      : serialized;
    const location = PlaceId.parseLocation(place);
    if (location) {
      return PlaceId.location(location, kind);
    } else {
      return PlaceId.gid(place, kind);
    }
  }

  /// Coordinate pairs in URLs are latitude first.
  private static parseLocation(serialized: string): LngLat | undefined {
    const fields = serialized.split(',');
    if (
      fields.length != 2 ||
      fields.some((field) => field.trim().length == 0)
    ) {
      return undefined;
    }
    const first = Number(fields[0]);
    const second = Number(fields[1]);
    if (!isFinite(first) || !isFinite(second)) {
      return undefined;
    }
    return new LngLat(second, first);
  }

  get type(): string {
    if (this.location) {
      return 'location';
    } else {
      return 'gid';
    }
  }

  osmVenueId(): OSMID | undefined {
    if (!this.gid) {
      return undefined;
    }
    // eslint-disable-next-line @typescript-eslint/no-unused-vars
    const [_, osmIdString] = this.gid.split('openstreetmap:venue:');
    if (osmIdString) {
      return OSMID.deserialize(osmIdString);
    }
  }

  public editOSMVenueUrl(): URL | undefined {
    // https://www.openstreetmap.org/edit?editor=id&node=12345
    const osmVenueId = this.osmVenueId();
    if (!osmVenueId) {
      return;
    }
    const url = new URL('https://www.openstreetmap.org/edit');
    url.searchParams.set('editor', 'id');
    url.searchParams.set(osmVenueId.idType, osmVenueId.idNumber.toString());
    return url;
  }
}

export class PlaceStorage {
  /// Cache of serialized PlaceId -> Place
  /// NOTE: I tried using the id as cacheKey without serializing, but I found
  /// duplicated keys. I don't think "hashable" works how I expected.
  ///     static cache = new Map<PlaceId, Place>();
  static cache = new Map<string, Place>();
  private static previews = new Map<string, Place>();
  private static pending = new Map<string, Promise<Place>>();

  /// A selection can be drawn before its full details have been fetched.
  static preview(place: Place, details?: Promise<Place>): void {
    const key = place.serializedId();
    this.previews.set(key, place);
    if (details) this.pending.set(key, details);
  }

  static takePreview(id: string): Place | undefined {
    const preview = this.previews.get(id);
    this.previews.delete(id);
    return preview;
  }

  /// Opens `place` as it is, to fill in its details once they're fetched.
  static previewWithDetails(place: Place): void {
    this.preview(place, this.fetchDetails(place));
  }

  /// The details of a place drawn on the map, rather than of a more prominent neighbor.
  static async fetchDetails({ id, point, name }: Place): Promise<Place> {
    if (id.gid) {
      try {
        return await this.fetchFromId(id);
      } catch {
        // The geocoder doesn't know every place on the map.
      }
    }
    const nearby = await PeliasClient.findByLocation(point).catch(
      () => undefined,
    );
    const found = nearby?.features.find(
      ({ properties }) => name && properties?.name === name,
    );
    if (found) {
      return Place.fromFeature(
        PlaceId.gid(found.properties!.gid, id.kind),
        found,
      );
    }
    const place = Place.withSurroundings(
      PlaceId.location(point, id.kind),
      point,
      name,
      nearby?.features[0],
    );
    this.cache.set(place.serializedId(), place);
    return place;
  }

  public static async fetchFromSerializedId(
    serializedId: string,
  ): Promise<Place> {
    const pending = this.pending.get(serializedId);
    if (pending) {
      this.pending.delete(serializedId);
      return pending;
    }
    const id = PlaceId.deserialize(serializedId);
    return PlaceStorage.fetchFromId(id);
  }

  public static async fetchFromId(id: PlaceId): Promise<Place> {
    const cacheKey = id.serialized();
    const cached = this.cache.get(cacheKey);

    if (cached) {
      return cached;
    }

    const placeJson = await (async () => {
      if (id.gid) {
        return await PeliasClient.findByGid(id.gid);
      } else if (id.location) {
        return await PeliasClient.findByLocation(id.location);
      } else {
        throw new Error(`Invalid PlaceId: ${id}`);
      }
    })();

    const feature = placeJson.features[0];
    if (!feature) {
      if (!id.location) {
        // presumably if it was a gid, we'd hit something in pelias
        throw new Error(`missing location for id: ${id}`);
      }
      const place = new Place(id, id.location, undefined, {
        name: id.kind?.name,
      });
      this.cache.set(cacheKey, place);
      return place;
    }

    const place =
      id.location && id.kind
        ? Place.withSurroundings(id, id.location, id.kind.name, feature)
        : Place.fromFeature(id, feature);

    // if user clicked on location, keep that precise location
    if (id.location) {
      place.point = id.location;
    }

    this.cache.set(cacheKey, place);
    return place;
  }
}

/// What Wikidata adds to a place, in the browser's language.
export interface PlaceDetails {
  description?: string;
  wikipedia_url?: string;
  opened_year?: number;
  established_year?: number;
  architects: string[];
  height_meters?: number;
}

type PlaceProperties = {
  countryCode?: string;
  name?: string;
  address?: string;
  phone?: string;
  website?: string;
  openingHours?: string;
  details?: PlaceDetails;
  area?: string;
};

/// Wrapper around a pelias response
export default class Place {
  id: PlaceId;
  point: LngLat;
  bbox?: LngLatBounds | undefined;
  countryCode?: string | undefined;
  public address?: string | null | undefined;
  name?: string | undefined;
  public phone?: string | undefined;
  public website?: string | undefined;
  public openingHours?: string | undefined;
  public details?: PlaceDetails | undefined;
  /// The city or region containing this place, e.g. "Boise, Idaho".
  public area?: string | undefined;

  constructor(
    id: PlaceId,
    point: LngLat,
    bbox?: LngLatBounds,
    props: PlaceProperties = {},
  ) {
    this.id = id;
    this.point = point;
    this.bbox = bbox;
    this.countryCode = props.countryCode;
    this.name = props.name;
    this.address = props.address;
    this.phone = props.phone;
    this.website = props.website;
    this.openingHours = props.openingHours;
    this.details = props.details;
    this.area = props.area;
  }

  static fromFeature(id: PlaceId, feature: GeoJSON.Feature): Place {
    const geometry = feature.geometry as GeoJSON.Point;
    console.assert(geometry, 'no geometry found for feature', feature);
    console.assert(
      geometry.type == 'Point',
      'unexpected geometry found for feature',
      geometry,
    );
    const [lng, lat] = geometry.coordinates;
    console.assert(lng, 'missing lng');
    console.assert(lat, 'missing lat');
    const location = new LngLat(lng!, lat!);

    let bbox;
    if (feature.bbox?.length == 4) {
      bbox = LngLatBounds.convert(
        feature.bbox as [number, number, number, number],
      );
    } else {
      console.assert(
        !feature.bbox,
        'bbox was present, but had unexpected length',
        feature.bbox,
      );
    }

    const countryCode = feature.properties?.country_code;
    const address = localizeAddress(feature.properties);

    // This happens when searching for continent - e.g. "North America"
    if (
      feature.properties?.layer == 'continent' ||
      feature.properties?.layer == 'empire'
    ) {
      console.assert(
        !countryCode,
        'expecting continent to have no countryCode',
        feature,
      );
      console.assert(
        !address,
        'expecting continent to have no address',
        feature,
      );
    } else {
      console.assert(countryCode, 'no country code found for feature', feature);
      console.assert(address, 'no address found for feature', feature);
    }

    const name = feature.properties?.name;
    console.assert(name, 'no name found for feature', feature);

    // "addendum": {
    //   "osm": {
    //       "website": "https://hopvinepub.com/",
    //       "phone": "+1-206-328-3120",
    //       "opening_hours": "Su-Fr 13:00-22:00; Sa 13:00-23:00"
    //   }
    // }
    const website = feature.properties?.addendum?.osm?.website;
    const phone = feature.properties?.addendum?.osm?.phone;
    const openingHours = feature.properties?.addendum?.osm?.opening_hours;

    const details = feature.properties?.addendum?.wikidata;

    const area =
      [feature.properties?.locality, feature.properties?.region]
        .filter((part) => part)
        .join(', ') || undefined;

    const place = new Place(id, location, bbox, {
      countryCode,
      area,
      name,
      address,
      website,
      phone,
      openingHours,
      details,
    });
    return place;
  }

  /// What's known from the map alone about a place drawn on it.
  static fromMapFeature(feature: MapGeoJSONFeature, kind?: PlaceKind): Place {
    const { coordinates } = feature.geometry as GeoJSON.Point;
    const point = LngLat.convert(coordinates as [number, number]);
    const { name, subclass } = feature.properties;
    const osmId =
      feature.sourceLayer === 'poi'
        ? OSMID.fromTileFeatureId(Number(feature.id))
        : undefined;
    if (name) {
      const id = osmId
        ? PlaceId.gid(osmId.gid, kind)
        : PlaceId.location(point, kind);
      return new Place(id, point, undefined, { name });
    }
    kind ??= PlaceKind.all.find((kind) => kind.subclass === subclass);
    return new Place(PlaceId.location(point, kind), point, undefined, {
      name: kind?.name ?? capitalize(startCase(subclass)),
    });
  }

  /// A place the geocoder doesn't know, with the address of what it found there.
  static withSurroundings(
    id: PlaceId,
    point: LngLat,
    name: string | undefined,
    nearby: GeoJSON.Feature | undefined,
  ): Place {
    const place = new Place(id, point, undefined, { name });
    if (nearby) {
      const { countryCode, address, area } = Place.fromFeature(id, nearby);
      Object.assign(place, { countryCode, address, area });
    }
    return place;
  }

  static bareLocation(location: LngLat) {
    return new Place(PlaceId.location(location), location);
  }

  static atPosition({ coords }: GeolocationPosition, name: string): Place {
    const place = Place.bareLocation(
      new LngLat(coords.longitude, coords.latitude),
    );
    place.name = name;
    return place;
  }

  public serializedId(): string {
    return this.id.serialized();
  }

  public urlEncodedId(): string {
    return this.id.urlEncoded();
  }

  public preferredDistanceUnits(): DistanceUnits | undefined {
    const imperialDogs = ['US', 'GB', 'LR', 'MM'];
    if (!this.countryCode) {
      return undefined;
    }

    if (imperialDogs.includes(this.countryCode)) {
      return DistanceUnits.Miles;
    } else {
      return DistanceUnits.Kilometers;
    }
  }
}
