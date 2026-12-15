import { describe, expect, test } from 'vitest';
import { LngLat } from 'maplibre-gl';
import Place, { PlaceId, PlaceStorage } from './Place';
import OSMID from './OSMID';
import PlaceKind from './PlaceKind';

test('a place preview is available before its details resolve', async () => {
  const preview = Place.bareLocation(new LngLat(-122.3, 47.6));
  const details = new Place(preview.id, preview.point, undefined, {
    name: 'Coffee shop',
  });
  let resolveDetails!: (place: Place) => void;
  const pending = new Promise<Place>((resolve) => (resolveDetails = resolve));
  PlaceStorage.preview(preview, pending);
  expect(PlaceStorage.takePreview(preview.serializedId())).toBe(preview);
  const loaded = PlaceStorage.fetchFromSerializedId(preview.serializedId());
  resolveDetails(details);
  expect(await loaded).toBe(details);
});

test('PlaceId.gid', () => {
  expect(PlaceId.gid('openstreetmap:venue:way/206623301').serialized()).toBe(
    'openstreetmap:venue:way/206623301',
  );

  expect(PlaceId.gid('openstreetmap:venue:way/206623301').urlEncoded()).toBe(
    'openstreetmap%3Avenue%3Away%2F206623301',
  );

  expect(PlaceId.deserialize('openstreetmap:venue:way/206623301').gid).toEqual(
    'openstreetmap:venue:way/206623301',
  );

  expect(
    PlaceId.deserialize('openstreetmap:venue:way/206623301').location,
  ).toEqual(undefined);

  expect(PlaceId.urlDecoded('openstreetmap%3Avenue%3Away%2F206623301')).toEqual(
    PlaceId.gid('openstreetmap:venue:way/206623301'),
  );
});

test('PlaceId.gid of a known kind', () => {
  const parking = PlaceKind.withId('parking')!;
  const id = PlaceId.gid('openstreetmap:venue:way/1234', parking);
  expect(id.serialized()).toBe('openstreetmap:venue:way/1234,parking');
  expect(PlaceId.deserialize(id.serialized())).toEqual(id);
  expect(id.osmVenueId()).toEqual(OSMID.way(1234));
});

test('PlaceId.location of a known kind', () => {
  const trash = PlaceKind.withId('trash')!;
  const id = PlaceId.location(new LngLat(12.3, 45.6), trash);
  expect(id.serialized()).toBe('45.6,12.3,trash');
  expect(PlaceId.deserialize('45.6,12.3,trash')).toEqual(id);
  expect(PlaceId.deserialize('45.6,12.3,bogus').location).toBeUndefined();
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

describe('PlaceId#osmVenueId', () => {
  test('happy path', () => {
    expect(
      PlaceId.deserialize('openstreetmap:venue:way/206623301').osmVenueId(),
    ).toEqual(OSMID.way(206623301));
  });

  test('typo in "way"', () => {
    expect(() =>
      PlaceId.deserialize('openstreetmap:venue:wa/206623301').osmVenueId(),
    ).toThrowError();
  });

  test('invalid numeric id', () => {
    expect(() =>
      PlaceId.deserialize('openstreetmap:venue:way/foobar').osmVenueId(),
    ).toThrowError();

    expect(() =>
      PlaceId.deserialize('openstreetmap:venue:way/0').osmVenueId(),
    ).toThrowError();

    expect(() =>
      PlaceId.deserialize('openstreetmap:venue:way/').osmVenueId(),
    ).toThrowError();
  });

  test('not a venue', () => {
    expect(
      PlaceId.deserialize('openstreetmap:foobar:way/206623301').osmVenueId(),
    ).toBeFalsy();
  });

  test('not OSM', () => {
    expect(
      PlaceId.deserialize('something:else:way/206623301').osmVenueId(),
    ).toBeFalsy();
  });
});

describe('PlaceId#editOSMVenueUrl', () => {
  test('node id', () => {
    expect(
      PlaceId.deserialize('openstreetmap:venue:node/1234')!
        .editOSMVenueUrl()!
        .toString(),
    ).toBe('https://www.openstreetmap.org/edit?editor=id&node=1234');
  });
  test('way id', () => {
    expect(
      PlaceId.deserialize('openstreetmap:venue:way/1234')!
        .editOSMVenueUrl()!
        .toString(),
    ).toBe('https://www.openstreetmap.org/edit?editor=id&way=1234');
  });
  test('not osm', () => {
    expect(
      PlaceId.deserialize('foobar:venue:node/1234')!.editOSMVenueUrl(),
    ).toBeUndefined();
  });
  test('not a venue', () => {
    expect(
      PlaceId.deserialize('openstreetmap:foobar:node/1234')!.editOSMVenueUrl(),
    ).toBeUndefined();
  });
  test('typo', () => {
    expect(() =>
      PlaceId.deserialize(
        'openstreetmap:venue:nodeeeeeeoops/1234',
      )!.editOSMVenueUrl(),
    ).toThrowError();
  });
  test('location, not GID', () => {
    expect(
      PlaceId.location(new LngLat(12.3, 45.6))!.editOSMVenueUrl(),
    ).toBeUndefined();
  });
});

describe('Place.area', () => {
  function placeWith(properties: Record<string, string>): Place {
    return Place.fromFeature(PlaceId.location(new LngLat(-116.2, 43.6)), {
      type: 'Feature',
      geometry: { type: 'Point', coordinates: [-116.2, 43.6] },
      properties: {
        name: 'Somewhere',
        country_code: 'US',
        ...properties,
      },
    });
  }

  test('names the city and region', () => {
    expect(placeWith({ locality: 'Boise', region: 'Idaho' }).area).toBe(
      'Boise, Idaho',
    );
  });

  test('falls back to whichever of them it has', () => {
    expect(placeWith({ region: 'Idaho' }).area).toBe('Idaho');
  });

  test('is absent when it has neither', () => {
    expect(placeWith({}).area).toBeUndefined();
  });
});
