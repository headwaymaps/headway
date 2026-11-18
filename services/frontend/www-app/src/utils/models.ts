import addressFormatter from '@fragaria/address-formatter';
import { PlaceId } from 'src/models/Place';

const addressKeys = [
  'archipelago',
  'city',
  // 'continent',
  'country',
  'countryCode',
  'county',
  'hamlet',
  'house',
  'houseNumber',
  'island',
  'municipality',
  'neighbourhood',
  'postalCity',
  'postcode',
  'region',
  'road',
  'state',
  'stateDistrict',
  'village',
  'allotments',
  'borough',
  'building',
  'cityBlock',
  'cityDistrict',
  'commercial',
  'countryName',
  'countyCode',
  'croft',
  'department',
  'district',
  'farmland',
  'footway',
  'housenumber',
  'houses',
  'industrial',
  'isolatedDwelling',
  'localAdministrativeArea',
  'locality',
  'partialPostcode',
  'path',
  'pedestrian',
  'place',
  'postcode',
  'province',
  'publicBuilding',
  'quarter',
  'residential',
  'roadReference',
  'roadReferenceIntl',
  'square',
  'stateCode',
  'street',
  'streetName',
  'streetNumber',
  'subcounty',
  'subdistrict',
  'subdivision',
  'suburb',
  'town',
  'township',
  'ward',
];

/// The OpenGeocode id of a tile feature, whose id is the OSM id times ten plus
/// 1, 2 or 3 for a node, way or relation.
export function placeIdForMapFeature(
  feature: GeoJSON.Feature,
): PlaceId | undefined {
  if (typeof feature.id != 'number') {
    return undefined;
  }
  const osmType = ['node', 'way', 'relation'][(feature.id % 10) - 1];
  if (!osmType) {
    return undefined;
  }
  return PlaceId.gid(`osm:${osmType}:${Math.floor(feature.id / 10)}`);
}

// eslint-disable-next-line
export function localizeAddress(properties: any, oneLine = true): string {
  // eslint-disable-next-line
  let addressProperties: any = {};
  for (const [key, value] of Object.entries(properties)) {
    if (key === 'region') {
      // The address formatter calls a region a state.
      addressProperties['state'] = value;
    } else if (addressKeys.includes(key)) {
      addressProperties[key] = value;
    }
  }
  const address = addressFormatter.format(addressProperties, {
    abbreviate: true,
    output: 'string',
    countryCode: properties.country_code,
    appendCountry: false,
  });
  if (oneLine) {
    return address.trim().replaceAll('\n', ', ');
  }
  return address;
}

export function isDense(): boolean {
  return window.innerWidth <= 800;
}

export enum DistanceUnits {
  Miles = 'miles',
  Kilometers = 'kilometers',
  Meters = 'meters',
  Feet = 'feet',
}

export enum TravelMode {
  Bike = 'bicycle',
  Walk = 'walk',
  Drive = 'car',
  Transit = 'transit',
}
