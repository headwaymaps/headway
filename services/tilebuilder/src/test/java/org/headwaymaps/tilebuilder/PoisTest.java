package org.headwaymaps.tilebuilder;

import static org.junit.jupiter.api.Assertions.assertEquals;

import com.onthegomap.planetiler.VectorTile;
import com.onthegomap.planetiler.geo.GeoUtils;
import com.onthegomap.planetiler.reader.SimpleFeature;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import org.junit.jupiter.api.Test;

class PoisTest {

  private static VectorTile.Feature poi(long group, String poiClass, String subclass, String name) {
    Map<String, Object> tags = new HashMap<>(Map.of("class", poiClass, "subclass", subclass));
    if (name != null) {
      tags.put("name", name);
    }
    return new VectorTile.Feature("poi", 1, VectorTile.encodeGeometry(GeoUtils.point(0, 0)), tags, group);
  }

  /** Each place's rank. */
  private static List<Object> ranks(VectorTile.Feature... pois) {
    return new Pois().postProcess(14, List.of(pois)).stream()
      .map(poi -> poi.tags().get("rank")).toList();
  }

  private static SimpleFeature park(double degrees, Map<String, Object> tags) {
    var square = GeoUtils.JTS_FACTORY.createPolygon(
      GeoUtils.coordinateSequence(0, 0, degrees, 0, degrees, degrees, 0, degrees, 0, 0));
    return SimpleFeature.create(square, tags);
  }

  @Test
  void ranksImportantPlacesFirst() {
    assertEquals(List.of(4, 3, 1, 2), ranks(
      poi(1, "bus", "bus_stop", "3rd & Pike"),
      poi(1, "shop", "beauty", "Cute Nails"),
      poi(1, "museum", "museum", "Art Museum"),
      poi(1, "cafe", "cafe", "Coffee")));
  }

  @Test
  void ranksEachNeighborhoodSeparately() {
    assertEquals(List.of(1, 1), ranks(
      poi(1, "museum", "museum", "Art Museum"),
      poi(2, "shop", "beauty", "Cute Nails")));
  }

  @Test
  void ranksHiddenPlacesBehindTheRest() {
    assertEquals(List.of(1002, 1001, 1, 1003), ranks(
      poi(1, "waste_basket", "waste_basket", null),
      poi(1, "post", "post_box", "Mailbox"),
      poi(1, "shop", "beauty", "Cute Nails"),
      poi(1, "pitch", "tennis", null)));
  }

  @Test
  void majorParks() {
    // At the equator, a thousandth of a degree is about 111 m.
    assertEquals(false, Pois.isMajorPark(park(0.001, Map.of("leisure", "park"))));
    assertEquals(true, Pois.isMajorPark(park(0.001, Map.of("leisure", "park", "wikidata", "Q1"))));
    assertEquals(true, Pois.isMajorPark(park(0.003, Map.of("leisure", "park"))));
  }

  @Test
  void mainCuisine() {
    assertEquals("", Pois.mainCuisine(park(0.001, Map.of("amenity", "cafe"))));
    assertEquals("pizza", Pois.mainCuisine(park(0.001, Map.of("cuisine", "pizza"))));
    assertEquals("ice_cream", Pois.mainCuisine(park(0.001, Map.of("cuisine", "Ice_cream ;burger"))));
  }
}
