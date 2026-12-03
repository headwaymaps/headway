import Place from 'src/models/Place';

/// A row in a trip's list of stops, which stays the same row as its place is picked or changed.
export default class TripStop {
  private static nextKey = 0;

  constructor(
    readonly place?: Place,
    readonly key: number = TripStop.nextKey++,
  ) {}

  withPlace(place?: Place): TripStop {
    return new TripStop(place, this.key);
  }
}
