import { localizeAddress, DistanceUnits } from '../utils/models';
import OpenGeocodeClient from 'src/services/OpenGeocodeClient';
import { LngLat, LngLatBounds } from 'maplibre-gl';
import OSMID from './OSMID';

/// PlaceId can be either a LngLat or an OpenGeocode id like
/// `osm:node:1234` (but not both).
type GID = string;
export class PlaceId {
  public readonly location?: LngLat | undefined;
  public readonly gid?: GID | undefined;

  constructor(location?: LngLat, gid?: GID) {
    if (location) {
      this.location = location;
    } else if (gid) {
      this.gid = gid;
    } else {
      throw new Error('PlaceId requires either location or gid');
    }
  }

  static location(location: LngLat): PlaceId {
    return new PlaceId(location, undefined);
  }

  static gid(gid: GID): PlaceId {
    return new PlaceId(undefined, gid);
  }

  serialized(): string {
    if (this.location) {
      return `${this.location.lat},${this.location.lng}`;
    } else {
      return this.gid!;
    }
  }

  public urlEncoded(): string {
    return encodeURIComponent(this.serialized());
  }

  public static urlDecoded(urlEncoded: string): PlaceId {
    const decoded = decodeURIComponent(urlEncoded);
    return PlaceId.deserialize(decoded);
  }

  public static deserialize(serialized: string): PlaceId {
    const location = PlaceId.parseLocation(serialized);
    if (location) {
      return PlaceId.location(location);
    } else {
      return PlaceId.gid(PlaceId.fromPeliasGid(serialized) ?? serialized);
    }
  }

  /// Links shared before OpenGeocode carry Pelias gids like
  /// `openstreetmap:venue:node/1234`.
  private static fromPeliasGid(gid: string): GID | undefined {
    const match = gid.match(
      /^openstreetmap:[a-z]+:(node|way|relation)\/(\d+)$/,
    );
    if (match) {
      return `osm:${match[1]}:${match[2]}`;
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

  osmId(): OSMID | undefined {
    if (!this.gid?.startsWith('osm:')) {
      return undefined;
    }
    return OSMID.deserialize(this.gid.slice('osm:'.length).replace(':', '/'));
  }

  public editOSMUrl(): URL | undefined {
    // https://www.openstreetmap.org/edit?editor=id&node=12345
    const osmId = this.osmId();
    if (!osmId) {
      return;
    }
    const url = new URL('https://www.openstreetmap.org/edit');
    url.searchParams.set('editor', 'id');
    url.searchParams.set(osmId.idType, osmId.idNumber.toString());
    return url;
  }
}

export class PlaceStorage {
  /// Cache of serialized PlaceId -> Place
  /// NOTE: I tried using the id as cacheKey without serializing, but I found
  /// duplicated keys. I don't think "hashable" works how I expected.
  ///     static cache = new Map<PlaceId, Place>();
  static cache = new Map<string, Place>();

  public static async fetchFromSerializedId(
    serializedId: string,
  ): Promise<Place> {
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
        return await OpenGeocodeClient.findById(id.gid);
      } else if (id.location) {
        return await OpenGeocodeClient.findByLocation(id.location);
      } else {
        throw new Error(`Invalid PlaceId: ${id}`);
      }
    })();

    const feature = placeJson.features[0];
    if (!feature) {
      if (!id.location) {
        throw new Error(`missing location for id: ${id}`);
      }
      const place = Place.bareLocation(id.location);
      this.cache.set(cacheKey, place);
      return place;
    }

    const place = Place.fromFeature(id, feature);

    // if user clicked on location, keep that precise location
    if (id.location) {
      place.point = id.location;
    }

    this.cache.set(cacheKey, place);
    return place;
  }
}

type PlaceProperties = {
  countryCode?: string;
  name?: string;
  address?: string;
  phone?: string;
  website?: string;
  openingHours?: string;
  area?: string;
};

/// Wrapper around an OpenGeocode feature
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

    const properties = feature.properties ?? {};
    const address = properties.address ?? {};
    const context = properties.context ?? {};
    const countryCode: string | undefined =
      address.country ??
      context.country?.id?.match(/^derived:country:(.+)$/)?.[1];
    const locality = address.locality ?? context.locality?.name;
    const region = address.region ?? context.region?.name;

    const formattedAddress = localizeAddress({
      housenumber: address.housenumber,
      street: address.street,
      postcode: address.postcode,
      locality,
      region,
      country_code: countryCode,
    });

    const name = properties.name;
    console.assert(name, 'no name found for feature', feature);

    const area =
      [locality, region].filter((part) => part).join(', ') || undefined;

    const place = new Place(id, location, bbox, {
      countryCode,
      area,
      name,
      address: formattedAddress,
    });
    return place;
  }

  static bareLocation(location: LngLat) {
    return new Place(PlaceId.location(location), location);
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
