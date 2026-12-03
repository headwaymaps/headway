import { LocationQuery } from 'vue-router';
import Place, { PlaceId, PlaceStorage } from 'src/models/Place';

export type TransitQueryParams = {
  searchTime?: string;
  searchDate?: string;
  arriveBy?: boolean;
  transitWithBicycle?: boolean;
};

export default class TransitQuery {
  constructor(
    readonly params: TransitQueryParams,
    /// The stops between the trip's start and end, in order.
    readonly vias: PlaceId[] = [],
  ) {}

  withParams(params: TransitQueryParams): TransitQuery {
    return new TransitQuery(params, this.vias);
  }

  withVias(vias: PlaceId[]): TransitQuery {
    return new TransitQuery(this.params, vias);
  }

  static parseFromQuery(query: LocationQuery): TransitQuery {
    const params: TransitQueryParams = {};

    if (typeof query.searchTime == 'string') {
      params.searchTime = query.searchTime;
    }
    if (typeof query.searchDate == 'string') {
      params.searchDate = query.searchDate;
    }
    if (typeof query.arriveBy == 'string') {
      params.arriveBy = query.arriveBy === 'true';
    }
    if (typeof query.transitWithBicycle == 'string') {
      params.transitWithBicycle = query.transitWithBicycle === 'true';
    }
    const vias =
      typeof query.via == 'string'
        ? query.via
            .split(';')
            .filter((id) => id.length > 0)
            .map(PlaceId.deserialize)
        : [];

    return new TransitQuery(params, vias);
  }
  /// The stops between the trip's start and end.
  async viaPlaces(): Promise<Place[]> {
    return Promise.all(this.vias.map((id) => PlaceStorage.fetchFromId(id)));
  }

  searchQuery(): Record<string, string> {
    const query: Record<string, string> = {};
    if (this.params.searchDate) {
      query['searchDate'] = this.params.searchDate;
    }
    if (this.params.searchTime) {
      query['searchTime'] = this.params.searchTime;
    }
    if (this.params.arriveBy) {
      query['arriveBy'] = this.params.arriveBy.toString();
    }
    if (this.params.transitWithBicycle) {
      query['transitWithBicycle'] = this.params.transitWithBicycle.toString();
    }
    if (this.vias.length) {
      query['via'] = this.vias.map((id) => id.serialized()).join(';');
    }
    return query;
  }
}
