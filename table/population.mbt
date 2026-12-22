///|
/// A table of populations as it was read: a geo and its population per row, `None` for a blank.
pub(all) struct Population {
  geos : Array[String]
  values : Array[Double?]
}

///|
/// The mapping of geos to the geo each is put in (FORMATS.md "Geography", "Aggregating geos").
/// Looked up only.
priv struct GeoGroups(Map[String, String])

///|
/// The mapping of the pairs, the first of a geo counting; a blank target is refused.
fn GeoGroups::from_pairs(
  pairs : Array[(String, String)],
) -> GeoGroups raise PrepareError {
  let target : Map[String, String] = Map([])
  for pair in pairs {
    if pair.1 == "" {
      raise refuse(BlankGeo)
    }
    if !target.contains(pair.0) {
      target.set(pair.0, pair.1)
    }
  }
  GeoGroups(target)
}

///|
/// The geo the geo is put in: itself when no pair names it.
fn GeoGroups::of_geo(self : GeoGroups, geo : String) -> String {
  self.0.get(geo).unwrap_or(geo)
}

///|
/// A checked population table: the population of each row, their sums per geo of the project (both
/// looked up only), and the geos of the rows ignored.
priv struct People {
  rows : Map[String, Double]
  sums : Map[String, Double]
  ignored : Array[String]
}

///|
/// Checks the populations of a project whose sources name the geos `named` after the mapping: a
/// row of another geo is ignored, one that is blank, not finite, not above 0 or repeated is refused.
fn People::from_table(
  table : Population,
  groups : GeoGroups,
  named : Array[String],
) -> People raise PrepareError {
  if table.geos.length() != table.values.length() {
    raise refuse(BadPopulation)
  }
  let rows : Map[String, Double] = Map([])
  let sums : Map[String, Double] = Map([])
  let ignored = []
  let bad = []
  let mut total = 0.0
  for i, geo in table.geos {
    let target = groups.of_geo(geo)
    if !named.contains(target) {
      ignored.push(geo)
    } else if table.values[i] is Some(value) &&
      value.is_finite() &&
      value > 0.0 &&
      !rows.contains(geo) {
      rows.set(geo, value)
      sums.set(target, sums.get(target).unwrap_or(0.0) + value)
      total += value
    } else {
      bad.push(geo)
    }
  }
  if bad.length() > 0 || !total.is_finite() {
    raise refuse(BadPopulation, geos=bad)
  }
  { rows, sums, ignored, }
}

///|
/// The population of each geo of the project: the sum of the geos put in it.
fn People::of_project(
  self : People,
  geos : Array[String],
) -> Array[Double] raise PrepareError {
  found(geos, geo => self.sums.get(geo))
}

///|
/// The population of each geo as a file names it: its own row, else the sum of the geos put in it
/// (a file by area beside a table by prefecture).
fn People::of_file(
  self : People,
  geos : Array[String],
) -> Array[Double] raise PrepareError {
  found(geos, geo => {
    if self.rows.contains(geo) {
      self.rows.get(geo)
    } else {
      self.sums.get(geo)
    }
  })
}

///|
/// The population `people` gives each geo, those without one refused (`MissingPopulation`).
fn found(
  geos : Array[String],
  people : (String) -> Double?,
) -> Array[Double] raise PrepareError {
  let missing = geos.filter(geo => people(geo) is None)
  if missing.length() > 0 {
    raise refuse(MissingPopulation, geos=missing)
  }
  geos.map(geo => people(geo).unwrap_or(0.0))
}
