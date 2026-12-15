import { expect, test } from 'vitest';
import PlaceKind from './PlaceKind';

test.each([
  ['tra', 'trash'],
  ['Trash  Cans', 'trash'],
  ['papelera', 'trash'],
  ['baños', 'bathroom'],
  ['wc', 'bathroom'],
  ['ATM', 'atm'],
  ['park', 'parking'],
  ['estacionamiento', 'parking'],
  ['bike p', 'bike-parking'],
  ['dog park', 'dog-park'],
  ['mailbox', 'post-box'],
  ['water f', 'drinking-water'],
  ['fountain', 'drinking-water'],
])('suggests a kind for "%s"', (text, id) => {
  expect(PlaceKind.suggestedFor(text)?.id).toBe(id);
});

test.each(['', 'tr', 'can', 'trash can pub', 'train'])(
  'suggests no kind for "%s"',
  (text) => {
    expect(PlaceKind.suggestedFor(text)).toBeUndefined();
  },
);

test('gives each search word to only one kind', () => {
  for (const kind of PlaceKind.all) {
    for (const name of kind.searchNames) {
      expect(PlaceKind.suggestedFor(name)).toBe(kind);
    }
  }
});

test('is named by a whole term, but not by the start of one', () => {
  const trash = PlaceKind.withId('trash')!;
  expect(trash.isNamed('trash can')).toBe(true);
  expect(trash.isNamed(' Trash Cans ')).toBe(true);
  expect(trash.isNamed('tras')).toBe(false);
});
