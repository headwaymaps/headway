import addressFormatter from '@fragaria/address-formatter';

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

// eslint-disable-next-line
export function localizeAddress(properties: any, oneLine = true): string {
  // eslint-disable-next-line
  let addressProperties: any = {};
  for (const [key, value] of Object.entries(properties)) {
    if (key === 'region') {
      // This looks like a localization bug but pelias aliases state, province, etc to region which the address formatter doesn't expect. Alias them back.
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
