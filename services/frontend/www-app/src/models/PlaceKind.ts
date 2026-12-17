import { i18n } from 'src/i18n/lang';

const MIN_PREFIX_LENGTH = 3;

const iconUrls = import.meta.glob<string>('../assets/{poi,menu/poi}_*.svg', {
  eager: true,
  query: '?inline',
  import: 'default',
});

/// A kind of place that can be searched for by what it is, e.g. every trash can in view.
export default class PlaceKind {
  constructor(
    /// Identifies it in URLs and translations.
    readonly id: string,
    /// The map tiles' name for it.
    readonly subclass: string,
    readonly icon: string,
    /// What people call it, in every language we support, without accents.
    readonly terms: string[],
  ) {}

  static readonly all = [
    new PlaceKind('trash', 'waste_basket', 'waste_basket', [
      'trash',
      'trash can',
      'trash bin',
      'garbage',
      'garbage can',
      'garbage bin',
      'rubbish',
      'rubbish bin',
      'litter bin',
      'waste basket',
      'wastebasket',
      'bin',
      'basura',
      'bote de basura',
      'cubo de basura',
      'papelera',
    ]),
    new PlaceKind('drinking-water', 'drinking_water', 'drinking_water', [
      'water fountain',
      'drinking water',
      'drinking fountain',
      'fountain',
      'bubbler',
      'fuente',
      'fuente de agua',
      'agua potable',
      'bebedero',
    ]),
    new PlaceKind('bathroom', 'toilets', 'toilets', [
      'bathroom',
      'restroom',
      'toilet',
      'public toilet',
      'public restroom',
      'washroom',
      'lavatory',
      'loo',
      'wc',
      'bano',
      'bano publico',
      'aseo',
    ]),
    new PlaceKind('atm', 'atm', 'atm', [
      'atm',
      'cash machine',
      'cashpoint',
      'cajero',
      'cajero automatico',
    ]),
    new PlaceKind('recycling', 'recycling', 'recycling', [
      'recycling',
      'recycling bin',
      'recycle',
      'recycle bin',
      'reciclaje',
    ]),
    new PlaceKind('post-box', 'post_box', 'post', [
      'post box',
      'postbox',
      'mailbox',
      'mail box',
      'letter box',
      'letterbox',
      'buzon',
      'buzon de correos',
    ]),
    new PlaceKind('parking', 'parking', 'parking', [
      'parking',
      'parking lot',
      'parking garage',
      'car park',
      'estacionamiento',
      'aparcamiento',
    ]),
    new PlaceKind('bike-parking', 'bicycle_parking', 'bicycle_parking', [
      'bike parking',
      'bicycle parking',
      'bike rack',
      'bicycle rack',
      'aparcabicicletas',
      'estacionamiento de bicicletas',
    ]),
    new PlaceKind('ev-charging', 'charging_station', 'charging_station', [
      'ev charging',
      'ev charger',
      'ev charging station',
      'charging station',
      'car charger',
      'electric vehicle charging',
      'punto de carga',
      'estacion de carga',
      'cargador',
    ]),
    new PlaceKind('playground', 'playground', 'playground', [
      'playground',
      'play area',
      'parque infantil',
      'juegos infantiles',
    ]),
    new PlaceKind('picnic-area', 'picnic_site', 'picnic_site', [
      'picnic area',
      'picnic site',
      'picnic',
      'picnic table',
      'zona de picnic',
      'area de picnic',
      'merendero',
    ]),
    new PlaceKind('dog-park', 'dog_park', 'dog_park', [
      'dog park',
      'dog run',
      'off leash',
      'off leash area',
      'parque para perros',
      'parque canino',
    ]),
  ];

  /// How the map draws it.
  get iconUrl(): string {
    return iconUrls[`../assets/poi_${this.icon}.svg`]!;
  }

  /// Without the ring that sets it off from a map.
  get menuIconUrl(): string {
    return iconUrls[`../assets/menu/poi_${this.icon}.svg`]!;
  }

  /// What one of them is called.
  get name(): string {
    return i18n.global.t(`place_kinds.${this.id}`, 1);
  }

  get pluralName(): string {
    return i18n.global.t(`place_kinds.${this.id}`, 2);
  }

  static withId(id: string): PlaceKind | undefined {
    return PlaceKind.all.find((kind) => kind.id === id);
  }

  /// The kind that `text` names, or has started to.
  static suggestedFor(text: string): PlaceKind | undefined {
    const typed = normalize(text);
    return PlaceKind.all.find((kind) =>
      kind.searchNames.some(
        (name) =>
          name === typed ||
          (typed.length >= MIN_PREFIX_LENGTH && name.startsWith(typed)),
      ),
    );
  }

  isNamed(text: string): boolean {
    return this.searchNames.includes(normalize(text));
  }

  get searchNames(): string[] {
    return this.terms.flatMap((term) => [term, `${term}s`]);
  }
}

function normalize(text: string): string {
  return text
    .normalize('NFD')
    .replace(/\p{Diacritic}/gu, '')
    .toLowerCase()
    .trim()
    .replace(/\s+/g, ' ');
}
