package org.headwaymaps.tilebuilder;

import com.onthegomap.planetiler.FeatureCollector;
import com.onthegomap.planetiler.ForwardingProfile;
import com.onthegomap.planetiler.VectorTile;
import com.onthegomap.planetiler.geo.Unit;
import com.onthegomap.planetiler.reader.SourceFeature;
import java.util.Comparator;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.stream.Collectors;
import org.openmaptiles.generated.OpenMapTilesSchema.Poi;

/** Ranks places against their neighbors, in place of OpenMapTiles' ranking. */
class Pois implements ForwardingProfile.LayerPostProcessor {

  /** Places drawn only when asked for rank from here, behind the rest. */
  static final int HIDDEN_RANK = 1001;
  /** Set on the parks that are large or well known. */
  static final String MAJOR = "major";
  /** The main thing a place serves, like "pizza". */
  static final String CUISINE = "cuisine";

  private static final double MAJOR_PARK_HECTARES = 5;

  /** The classes and subclasses worth drawing ahead of the rest, most important first. A subclass outweighs its class. */
  private static final List<Set<String>> IMPORTANCE = List.of(
    Set.of("hospital", "railway", "bus_station", "ferry_terminal", "college", "stadium"),
    Set.of("museum", "zoo", "aquarium", "theme_park", "mall"),
    Set.of("library", "townhall", "courthouse", "theatre", "attraction", "castle", "golf", "cemetery", "harbor"),
    Set.of("lodging", "school", "cinema", "supermarket", "department_store", "police", "fire_station", "campsite",
      "arts_centre", "community_centre", "sports_centre"),
    Set.of("restaurant", "cafe", "bar", "beer", "fast_food", "bakery", "ice_cream", "pharmacy", "fuel", "grocery",
      "post_office", "place_of_worship", "park", "viewpoint", "gallery", "marketplace"),
    Set.of("bank", "books", "clinic", "shop", "clothing_store", "bicycle", "alcohol_shop", "music", "ice_rink",
      "playground", "dog_park", "swimming_area", "kindergarten")
  );
  private static final int MAJOR_PARK_IMPORTANCE = 1;
  private static final Set<String> LEAST_IMPORTANT =
    Set.of("parking", "bus_stop", "entrance", "toilets", "drinking_water", "shelter", "picnic_site", "atm");
  private static final int UNNAMED_PENALTY = 100;

  private static final Set<String> HIDDEN = Set.of(
    "waste_basket", "recycling", "post_box", "parcel_locker", "telephone", "information", "office",
    "gate", "bollard", "lift_gate", "cycle_barrier", "stile", "sally_port", "toll_booth", "border_control",
    "enclosure", "brownfield", "basin", "reservoir", "bicycle_parking", "motorcycle_parking", "bbq");
  private static final Set<String> HIDDEN_UNNAMED = Set.of(
    "pitch", "park", "garden", "art_gallery", "attraction", "swimming_pool", "castle", "shelter",
    "running", "athletics", "tennis", "multi", "chess");

  @Override
  public String name() {
    return Poi.LAYER_NAME;
  }

  /** Tags the features of a large or well known park as major. */
  static void tagMajorParks(SourceFeature source, FeatureCollector features) {
    if (!source.hasTag("leisure", "park") || !isMajorPark(source)) {
      return;
    }
    for (var feature : features) {
      if (Poi.LAYER_NAME.equals(feature.getLayer())) {
        feature.setAttr(MAJOR, 1);
      }
    }
  }

  /** Tags the places that serve food with their main cuisine. */
  static void tagCuisine(SourceFeature source, FeatureCollector features) {
    String cuisine = mainCuisine(source);
    if (cuisine.isEmpty()) {
      return;
    }
    for (var feature : features) {
      if (Poi.LAYER_NAME.equals(feature.getLayer())) {
        feature.setAttr(CUISINE, cuisine);
      }
    }
  }

  /** The first of the cuisines listed, or an empty string. */
  static String mainCuisine(SourceFeature source) {
    return source.getString(CUISINE, "").split(";", 2)[0].strip().toLowerCase(Locale.ROOT);
  }

  static boolean isMajorPark(SourceFeature park) {
    return park.hasTag("wikidata") || (park.canBePolygon() && park.area(Unit.Area.HECTARE) >= MAJOR_PARK_HECTARES);
  }

  @Override
  public List<VectorTile.Feature> postProcess(int zoom, List<VectorTile.Feature> items) {
    var byHidden = items.stream()
      .sorted(Comparator.comparingInt(Pois::importance))
      .collect(Collectors.partitioningBy(Pois::isHidden));
    rank(byHidden.get(false), 1);
    rank(byHidden.get(true), HIDDEN_RANK);
    return items;
  }

  private static void rank(List<VectorTile.Feature> items, int first) {
    Map<Long, Integer> next = new HashMap<>();
    for (var item : items) {
      int rank = next.getOrDefault(item.group(), first);
      item.tags().put(Poi.Fields.RANK, rank);
      next.put(item.group(), rank + 1);
    }
  }

  private static boolean isHidden(VectorTile.Feature item) {
    return isAny(item, HIDDEN) || (!isNamed(item) && isAny(item, HIDDEN_UNNAMED));
  }

  /** How many kinds of place matter more than {@code item}. */
  private static int importance(VectorTile.Feature item) {
    int unnamed = isNamed(item) ? 0 : UNNAMED_PENALTY;
    if (item.tags().containsKey(MAJOR)) {
      return MAJOR_PARK_IMPORTANCE + unnamed;
    }
    if (isAny(item, LEAST_IMPORTANT)) {
      return IMPORTANCE.size() + 1 + unnamed;
    }
    return unnamed + tier(item, Poi.Fields.SUBCLASS, tier(item, Poi.Fields.CLASS, IMPORTANCE.size()));
  }

  private static int tier(VectorTile.Feature item, String field, int otherwise) {
    for (int i = 0; i < IMPORTANCE.size(); i++) {
      if (item.tags().get(field) instanceof String kind && IMPORTANCE.get(i).contains(kind)) {
        return i;
      }
    }
    return otherwise;
  }

  private static boolean isAny(VectorTile.Feature item, Set<String> kinds) {
    return (item.tags().get(Poi.Fields.CLASS) instanceof String kind && kinds.contains(kind)) ||
      (item.tags().get(Poi.Fields.SUBCLASS) instanceof String subkind && kinds.contains(subkind));
  }

  private static boolean isNamed(VectorTile.Feature item) {
    return item.tags().containsKey("name");
  }
}
