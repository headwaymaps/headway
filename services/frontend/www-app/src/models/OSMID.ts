type IDType = 'node' | 'way' | 'relation';

export default class OSMID {
  idType: IDType;
  idNumber: number;

  constructor(idType: IDType, idNumber: number) {
    this.idType = idType;
    this.idNumber = idNumber;
  }

  /// Our tiles' feature ids end in a digit for the type.
  static fromTileFeatureId(featureId: number): OSMID | undefined {
    const number = Math.floor(featureId / 10);
    switch (featureId % 10) {
      case 1:
        return OSMID.node(number);
      case 2:
        return OSMID.way(number);
      case 3:
        return OSMID.relation(number);
      default:
        return undefined;
    }
  }

  get tileFeatureId(): number {
    return this.idNumber * 10 + { node: 1, way: 2, relation: 3 }[this.idType];
  }

  /// The geocoder's id for it.
  get gid(): string {
    return `openstreetmap:venue:${this.idType}/${this.idNumber}`;
  }

  static deserialize(serializedId: string): OSMID {
    const [typeName, idString] = serializedId.split('/');
    const id = Number(idString);
    if (!id) {
      throw new Error(`invalid OSM ID number: ${serializedId}`);
    }

    switch (typeName) {
      case 'node':
        return OSMID.node(id);
      case 'way':
        return OSMID.way(id);
      case 'relation':
        return OSMID.relation(id);
      default:
        throw new Error(`invalid OSM ID type: ${serializedId}`);
    }
  }

  static node(id: number): OSMID {
    return new OSMID('node', id);
  }
  static way(id: number): OSMID {
    return new OSMID('way', id);
  }
  static relation(id: number): OSMID {
    return new OSMID('relation', id);
  }

  isNode(): boolean {
    return this.idType == 'node';
  }
  isWay(): boolean {
    return this.idType == 'way';
  }
  isRelation(): boolean {
    return this.idType == 'relation';
  }
}
