///|
/// A source with a `geo` column: its distinct geos, the index of each row's geo among them, and the
/// geo of the project each of them is put in.
priv struct GeoSource {
  source : Source
  geos : Array[String]
  geo_of_row : Array[Int32]
  put_in : Array[String]
}

///|
/// Reads the geo column `cells` of a source; a shape that is no rows, a blank geo and more geos
/// than can be listed are refused.
fn GeoSource::read(
  source : Source,
  cells : Array[String],
  groups : GeoGroups,
) -> GeoSource raise PrepareError {
  check_shape(source)
  if cells.length() != source.days.length() {
    raise refuse(BadSource, source=source.name)
  }
  let blank = []
  for row, cell in cells {
    if cell == "" {
      blank.push(source.days[row])
    }
  }
  if blank.length() > 0 {
    raise refuse(BlankGeo, source=source.name, days=blank)
  }
  let (geos, geo_of_row) = read_geos(cells) catch {
    error => raise refuse(error.kind(), source=source.name)
  }
  { source, geos, geo_of_row, put_in: geos.map(geo => groups.of_geo(geo)), }
}

///|
/// The rows of the geos put in `target` as one source (`join`).
fn GeoSource::of_geo(
  self : GeoSource,
  target : String,
  mean : Bool,
  people : People?,
) -> Source raise PrepareError {
  let members = []
  for geo, put_in in self.put_in {
    if put_in == target {
      members.push(geo)
    }
  }
  self.join(members, mean, people)
}

///|
/// The rows of every geo as one source (`join`).
fn GeoSource::of_country(
  self : GeoSource,
  mean : Bool,
  people : People?,
) -> Source raise PrepareError {
  self.join(Array::makei(self.geos.length(), geo => geo), mean, people)
}

///|
/// The rows of the geos `members` as one source, one row a day (`_join_rows` in
/// `prepare_reference.py`): summed in file order, or for a mean of several geos averaged with their
/// populations. `people` is needed for such a mean only.
fn GeoSource::join(
  self : GeoSource,
  members : Array[Int32],
  mean : Bool,
  people : People?,
) -> Source raise PrepareError {
  let source = self.source
  let names = members.map(geo => self.geos[geo])
  if source.role is (Reach | Frequency) && members.length() > 1 {
    raise refuse(ReachOverGeos, source=source.name, geos=names)
  }
  let by_day = self.rows_by_day(members)
  self.check_days(by_day, members, mean)
  let weights : Array[Double] = if mean && members.length() > 1 {
    guard people is Some(people) else {
      raise refuse(MissingPopulation, geos=names)
    }
    let weights = Array::make(self.geos.length(), 0.0)
    for i, population in people.of_file(names) {
      weights[members[i]] = population
    }
    weights
  } else {
    []
  }
  let days = by_day.map(rows => source.days[rows[0]])
  let values = by_day.map(rows => self.day_value(rows, weights))
  if !is_activity(source.role) {
    return { ..source, days, values, }
  }
  // As in a split, a date of the file at which these geos have no row is a blank one.
  let every_day = distinct_sorted(source.days)
  let filled : Array[Double?] = Array::make(every_day.length(), None)
  for i, day in days {
    filled[every_day.binary_search(day).unwrap_or(0)] = values[i]
  }
  { ..source, days: every_day, values: filled, }
}

///|
/// Whether a blank or missing row of the role is zero activity (FORMATS.md "Data preparation", 7).
fn is_activity(role : Role) -> Bool {
  role is (Spend | Media | Reach | Frequency)
}

///|
/// The rows of the geos `members`, those of one day together in file order, the days ascending.
fn GeoSource::rows_by_day(
  self : GeoSource,
  members : Array[Int32],
) -> Array[Array[Int32]] {
  let is_member = Array::make(self.geos.length(), false)
  for geo in members {
    is_member[geo] = true
  }
  let days = self.source.days
  let rows = Array::makei(days.length(), row => row).filter(row => {
    is_member[self.geo_of_row[row]]
  })
  rows.sort_by((a, b) => {
    if days[a] != days[b] {
      days[a].compare(days[b])
    } else {
      a.compare(b)
    }
  })
  let by_day : Array[Array[Int32]] = []
  for row in rows {
    let last = by_day.length() - 1
    if last >= 0 && days[by_day[last][0]] == days[row] {
      by_day[last].push(row)
    } else {
      by_day.push([row])
    }
  }
  by_day
}

///|
/// Refuses days that cannot be joined: two rows of one geo and day where rows are not summed (a
/// mean, a reach, a frequency), and for the KPI and a control a day some of the geos have no row.
fn GeoSource::check_days(
  self : GeoSource,
  by_day : Array[Array[Int32]],
  members : Array[Int32],
  mean : Bool,
) -> Unit raise PrepareError {
  let { source, geos, geo_of_row, .. } = self
  // The last day each geo had a row, as an index into `by_day`.
  let seen = Array::make(geos.length(), -1)
  let absent = Array::make(geos.length(), false)
  let repeated = []
  let gaps = []
  for at, rows in by_day {
    let mut present = 0
    for row in rows {
      if seen[geo_of_row[row]] != at {
        seen[geo_of_row[row]] = at
        present += 1
      }
    }
    if present < rows.length() {
      repeated.push(source.days[rows[0]])
    }
    if present < members.length() {
      gaps.push(source.days[rows[0]])
      for geo in members {
        if seen[geo] != at {
          absent[geo] = true
        }
      }
    }
  }
  if (mean || source.role is (Reach | Frequency)) && repeated.length() > 0 {
    raise refuse(DuplicateDate, source=source.name, days=repeated)
  }
  if !is_activity(source.role) && gaps.length() > 0 {
    let kind = if source.role is Kpi { MissingKpi } else { MissingControl }
    let without = members.filter(geo => absent[geo]).map(geo => geos[geo])
    raise refuse(kind, source=source.name, days=gaps, geos=without)
  }
}

///|
/// The value of the rows of one day: their sum, or with `weights` (one per geo of the file) their
/// weighted mean. Blank rows add nothing to an activity; in the KPI or a control one blank row
/// makes the day blank.
fn GeoSource::day_value(
  self : GeoSource,
  rows : Array[Int32],
  weights : Array[Double],
) -> Double? {
  let averaged = weights.length() > 0
  let mut total : Double? = None
  let mut weight = 0.0
  for row in rows {
    guard self.source.values[row] is Some(value) else {
      if is_activity(self.source.role) {
        continue
      }
      return None
    }
    let value = if averaged {
      let population = weights[self.geo_of_row[row]]
      weight += population
      population * value
    } else {
      value
    }
    total = match total {
      Some(sum) => Some(sum + value)
      None => Some(value)
    }
  }
  if averaged {
    total.map(sum => sum / weight)
  } else {
    total
  }
}
