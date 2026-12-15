import { expect, test } from 'vitest';
import OSMID from './OSMID';

test('OSMID.deserialize', () => {
  expect(OSMID.deserialize('way/206623301').isWay()).toBe(true);
  expect(OSMID.deserialize('way/206623301').isNode()).toBe(false);
  expect(OSMID.deserialize('way/206623301').isRelation()).toBe(false);
  expect(OSMID.deserialize('way/206623301').idNumber).toBe(206623301);
  expect(OSMID.deserialize('way/206623301').idType).toBe('way');
});

test('fromTileFeatureId', () => {
  expect(OSMID.fromTileFeatureId(73740002501)).toEqual(OSMID.node(7374000250));
  expect(OSMID.fromTileFeatureId(1232)).toEqual(OSMID.way(123));
  expect(OSMID.fromTileFeatureId(1233)).toEqual(OSMID.relation(123));
  expect(OSMID.fromTileFeatureId(1230)).toBeUndefined();
});

test('tileFeatureId', () => {
  expect(OSMID.node(7374000250).tileFeatureId).toBe(73740002501);
  expect(OSMID.way(123).tileFeatureId).toBe(1232);
  expect(OSMID.relation(123).tileFeatureId).toBe(1233);
});
