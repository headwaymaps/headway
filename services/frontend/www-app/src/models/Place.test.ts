import { describe, expect, test } from 'vitest';
import { LngLat } from 'maplibre-gl';
import Place, { PlaceId } from './Place';
import OSMID from './OSMID';

test('PlaceId.gid', () => {
  expect(PlaceId.gid('osm:way:206623301').serialized()).toBe(
    'osm:way:206623301',
  );

  expect(PlaceId.gid('osm:way:206623301').urlEncoded()).toBe(
    'osm%3Away%3A206623301',
  );

  expect(PlaceId.deserialize('osm:way:206623301').gid).toEqual(
    'osm:way:206623301',
  );

  expect(PlaceId.deserialize('osm:way:206623301').location).toEqual(undefined);

  expect(PlaceId.urlDecoded('osm%3Away%3A206623301')).toEqual(
    PlaceId.gid('osm:way:206623301'),
  );
});

test('PlaceId.deserialize reads links shared with Pelias gids', () => {
  expect(PlaceId.deserialize('openstreetmap:venue:way/206623301').gid).toEqual(
    'osm:way:206623301',
  );
  expect(PlaceId.deserialize('openstreetmap:street:node/12').gid).toEqual(
    'osm:node:12',
  );
  expect(PlaceId.deserialize('whosonfirst:locality:101730401').gid).toEqual(
    'whosonfirst:locality:101730401',
  );
});

test('PlaceId.location', () => {
  expect(PlaceId.location(new LngLat(12.3, 45.6)).serialized()).toBe(
    '45.6,12.3',
  );

  expect(PlaceId.location(new LngLat(12.3, 45.6)).urlEncoded()).toBe(
    '45.6%2C12.3',
  );

  expect(PlaceId.deserialize('45.6,12.3').gid).toEqual(undefined);

  expect(PlaceId.deserialize('45.6,12.3').location).toEqual(
    new LngLat(12.3, 45.6),
  );

  expect(PlaceId.urlDecoded('45.6%2C12.3')).toEqual(
    PlaceId.location(new LngLat(12.3, 45.6)),
  );

  // `Number` treats whitespace as zero; a malformed URL must not become Null Island.
  expect(PlaceId.deserialize(' ,12.3').location).toBeUndefined();
});

describe('PlaceId#osmId', () => {
  test('happy path', () => {
    expect(PlaceId.deserialize('osm:way:206623301').osmId()).toEqual(
      OSMID.way(206623301),
    );
  });

  test('invalid', () => {
    expect(() =>
      PlaceId.deserialize('osm:wa:206623301').osmId(),
    ).toThrowError();
    expect(() => PlaceId.deserialize('osm:way:foobar').osmId()).toThrowError();
  });

  test('not OSM', () => {
    expect(PlaceId.deserialize('derived:country:US').osmId()).toBeUndefined();
  });

  test('location', () => {
    expect(PlaceId.location(new LngLat(12.3, 45.6)).osmId()).toBeUndefined();
  });
});

describe('PlaceId#editOSMUrl', () => {
  test('node id', () => {
    expect(PlaceId.deserialize('osm:node:1234').editOSMUrl()!.toString()).toBe(
      'https://www.openstreetmap.org/edit?editor=id&node=1234',
    );
  });
});

describe('Place.area', () => {
  function placeWith(properties: Record<string, unknown>): Place {
    return Place.fromFeature(PlaceId.location(new LngLat(-116.2, 43.6)), {
      type: 'Feature',
      geometry: { type: 'Point', coordinates: [-116.2, 43.6] },
      properties: { name: 'Somewhere', ...properties },
    });
  }

  test('names the city and region', () => {
    expect(
      placeWith({
        context: { locality: { name: 'Boise' }, region: { name: 'Idaho' } },
      }).area,
    ).toBe('Boise, Idaho');
  });

  test("prefers the place's own address", () => {
    expect(
      placeWith({
        address: { locality: 'Garden City', region: 'ID' },
        context: { locality: { name: 'Boise' } },
      }).area,
    ).toBe('Garden City, ID');
  });

  test('falls back to whichever of them it has', () => {
    expect(placeWith({ context: { region: { name: 'Idaho' } } }).area).toBe(
      'Idaho',
    );
  });

  test('is absent when it has neither', () => {
    expect(placeWith({}).area).toBeUndefined();
  });
});

describe('Place.countryCode', () => {
  test('from the address, else the derived country', () => {
    const place = (properties: Record<string, unknown>) =>
      Place.fromFeature(PlaceId.location(new LngLat(4.9, 52.4)), {
        type: 'Feature',
        geometry: { type: 'Point', coordinates: [4.9, 52.4] },
        properties: { name: 'Somewhere', ...properties },
      });
    expect(place({ address: { country: 'NL' } }).countryCode).toBe('NL');
    expect(
      place({ context: { country: { id: 'derived:country:BE' } } }).countryCode,
    ).toBe('BE');
  });
});
