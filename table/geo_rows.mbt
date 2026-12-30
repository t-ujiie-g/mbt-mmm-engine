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
/// The geos of the file put in `target`, or with `None` every geo.
fn GeoSource::members(self : GeoSource, target : String?) -> Array[Int32] {
  let members = []
  for geo, put_in in self.put_in {
    if target is None || target == Some(put_in) {
      members.push(geo)
    }
  }
  members
}

///|
/// The rows of the geos `members` as one source, one row a day (`_join_rows` in
/// `prepare_geo_reference.py`): summed in file order, or for a mean of several geos averaged with their
/// populations. `people` is needed for such a mean only; `gaps` is as in `check_source`.
fn GeoSource::join(
  self : GeoSource,
  members : Array[Int32],
  mean : Bool,
  people : People?,
  gaps~ : Bool = false,
) -> Source raise PrepareError {
  let source = self.source
  let names = members.map(geo => self.geos[geo])
  let by_day = self.rows_by_day(members)
  let lacking = self.check_days(by_day, members, mean, gaps~)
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
  let values = by_day.mapi((at, rows) => {
    if lacking[at] {
      None
    } else {
      self.day_value(rows, weights)
    }
  })
  if source.role.missing() is Some(_) {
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
/// The rows of the geos `members`, in file order.
fn GeoSource::rows_of(self : GeoSource, members : Array[Int32]) -> Array[Int32] {
  let is_member = Array::make(self.geos.length(), false)
  for geo in members {
    is_member[geo] = true
  }
  Array::makei(self.geo_of_row.length(), row => row).filter(row => {
    is_member[self.geo_of_row[row]]
  })
}

///|
/// The rows of the geos `members`, those of one day together in file order, the days ascending.
fn GeoSource::rows_by_day(
  self : GeoSource,
  members : Array[Int32],
) -> Array[Array[Int32]] {
  let days = self.source.days
  let rows = self.rows_of(members)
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
/// mean, a reach, a frequency), and a day some of the geos lack where that is neither zero activity
/// nor, with `gaps`, in a gap of the KPI's record. Gives whether some of them lack each day.
fn GeoSource::check_days(
  self : GeoSource,
  by_day : Array[Array[Int32]],
  members : Array[Int32],
  mean : Bool,
  gaps~ : Bool,
) -> Array[Bool] raise PrepareError {
  let { source, geos, geo_of_row, .. } = self
  // The last day each geo had a row, as an index into `by_day`.
  let seen = Array::make(geos.length(), -1)
  let present = by_day.mapi((at, rows) => {
    let mut present = 0
    for row in rows {
      if seen[geo_of_row[row]] != at {
        seen[geo_of_row[row]] = at
        present += 1
      }
    }
    present
  })
  let days = by_day.map(rows => source.days[rows[0]])
  let repeated = []
  for at, day in days {
    if present[at] < by_day[at].length() {
      repeated.push(day)
    }
  }
  if (mean || source.role is (Reach | Frequency)) && repeated.length() > 0 {
    raise refuse(DuplicateDate, source=source.name, days=repeated)
  }
  guard source.role.missing() is Some(kind) else {
    return Array::make(days.length(), false)
  }
  let lacking = present.map(n => n < members.length())
  let values = by_day.mapi((at, rows) => {
    let blank = rows.iter().any(row => source.values[row] is None)
    if lacking[at] || blank {
      None
    } else {
      Some(0.0)
    }
  })
  let gaps = if gaps && source.role is Kpi {
    kpi_gaps([{ ..source, days, values, }])
  } else {
    []
  }
  let refused = []
  let absent = Array::make(geos.length(), false)
  for at, day in days {
    guard lacking[at] && !gaps.iter().any(gap => gap.0 <= day && day <= gap.1) else {
      continue
    }
    refused.push(day)
    for geo in members {
      if !by_day[at].iter().any(row => geo_of_row[row] == geo) {
        absent[geo] = true
      }
    }
  }
  if refused.length() > 0 {
    let without = members.filter(geo => absent[geo]).map(geo => geos[geo])
    raise refuse(kind, source=source.name, days=refused, geos=without)
  }
  lacking
}

///|
/// The value of the rows of one day: their sum, or with `weights` (one per geo of the file) their
/// weighted mean. Blank rows add nothing to an activity; in another role one blank row makes the
/// day blank.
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
      if self.source.role.missing() is None {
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
