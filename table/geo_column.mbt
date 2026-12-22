// The `geo` column of a long file (FORMATS.md "Geography"): its distinct geos, and its rows by
// geo when the file has a `split` column too.

///|
/// The distinct geos of a `geo` column in order of appearance and the index of each row's geo
/// among them (`read_geos` in `prepare_reference.py`). A blank geo and more than
/// `MAX_SPLIT_VALUES` geos are refused, the count kept before anything is made per geo.
pub fn read_geos(
  cells : Array[String],
) -> (Array[String], Array[Int32]) raise PrepareError {
  let names : Array[String] = []
  // Looked up only: the order comes from `names`.
  let index : Map[String, Int32] = Map([])
  let index_of_row = Array::make(cells.length(), 0)
  for row, cell in cells {
    if cell == "" {
      raise refuse(BlankGeo)
    }
    index_of_row[row] = match index.get(cell) {
      Some(at) => at
      None => {
        if names.length() == MAX_SPLIT_VALUES {
          raise refuse(TooManyGeos)
        }
        index.set(cell, names.length())
        names.push(cell)
        names.length() - 1
      }
    }
  }
  (names, index_of_row)
}

///|
/// The rows of one value of a `split` column, one per day and geo, by day then geo: `geos` holds
/// indices into the file's geos, a value is `None` when every cell summed into it is blank.
pub struct GeoRows {
  days : Array[Int32]
  geos : Array[Int32]
  values : Array[Double?]
}

///|
/// The long rows of a file with a `split` column (`keys`) and a `geo` column (`cells`) by value
/// of the split: the names, the geos and each name's rows (`split_geos` in
/// `prepare_reference.py`). A day of the file without a row is a blank row of the name's first geo.
pub fn split_geos(
  days : Array[Int32],
  keys : Array[String],
  cells : Array[String],
  values : Array[Double?],
) -> (Array[String], Array[String], Array[GeoRows]) raise PrepareError {
  let n = days.length()
  if keys.length() != n || cells.length() != n || values.length() != n {
    raise refuse(BadSource)
  }
  let (names, name_of) = split_names(keys)
  let (geos, geo_of) = read_geos(cells)
  let rows_of_name : Array[Array[Int32]] = Array::makei(names.length(), _ => [])
  for row, name in name_of {
    rows_of_name[name].push(row)
  }
  let distinct = distinct_sorted(days)
  let parts = rows_of_name.map(rows => {
    summed_by_geo(rows, distinct, days, geo_of, values)
  })
  (names, geos, parts)
}

///|
/// The rows `rows` (in file order) with those of one day and geo summed, every day of `distinct`
/// given a row.
fn summed_by_geo(
  rows : Array[Int32],
  distinct : Array[Int32],
  days : Array[Int32],
  geo_of : Array[Int32],
  values : Array[Double?],
) -> GeoRows {
  let first_geo = geo_of[rows[0]]
  let sorted = rows.copy()
  sorted.sort_by((a, b) => {
    if days[a] != days[b] {
      days[a].compare(days[b])
    } else if geo_of[a] != geo_of[b] {
      geo_of[a].compare(geo_of[b])
    } else {
      a.compare(b)
    }
  })
  let out : GeoRows = { days: [], geos: [], values: [], }
  let mut next = 0
  for day in distinct {
    if next == sorted.length() || days[sorted[next]] != day {
      out.days.push(day)
      out.geos.push(first_geo)
      out.values.push(None)
      continue
    }
    while next < sorted.length() && days[sorted[next]] == day {
      let geo = geo_of[sorted[next]]
      let mut total : Double? = None
      while next < sorted.length() &&
            days[sorted[next]] == day &&
            geo_of[sorted[next]] == geo {
        total = match (total, values[sorted[next]]) {
          (Some(sum), Some(value)) => Some(sum + value)
          (sum, None) => sum
          (None, value) => value
        }
        next += 1
      }
      out.days.push(day)
      out.geos.push(geo)
      out.values.push(total)
    }
  }
  out
}
