///|
/// A `split` column with more distinct values than this is refused as a split.
pub const MAX_SPLIT_CHANNELS : Int32 = 50

///|
/// A `split` column with more distinct values than this cannot be listed for grouping.
pub const MAX_SPLIT_VALUES : Int32 = 1000

///|
/// The distinct values of a `split` column in order of appearance, each with its total of one
/// numeric column summed in file order, for a screen to group them (`split_values` in
/// `prepare_reference.py`). Arrays of different lengths are an error of the caller (`BadSource`).
pub fn split_values(
  keys : Array[String],
  values : Array[Double?],
) -> (Array[String], Array[Double]) raise PrepareError {
  if keys.length() != values.length() {
    raise refuse(BadSource)
  }
  let names : Array[String] = []
  let totals : Array[Double] = []
  // Looked up only: the order comes from `names`.
  let index : Map[String, Int32] = Map([])
  for row, key in keys {
    if key == "" {
      raise refuse(BlankSplitValue)
    }
    let at = match index.get(key) {
      Some(i) => i
      None => {
        if names.length() == MAX_SPLIT_VALUES {
          raise refuse(TooManySplitValues)
        }
        index.set(key, names.length())
        names.push(key)
        totals.push(0.0)
        names.length() - 1
      }
    }
    if values[row] is Some(value) {
      totals[at] += value
    }
  }
  (names, totals)
}

///|
/// The cells of a `split` column with each value `groups` names replaced by its channel, the
/// first pair of a value counting, so that several campaigns make one channel (`group_keys` in
/// `prepare_reference.py`).
pub fn group_keys(
  keys : Array[String],
  groups : Array[(String, String)],
) -> Array[String] raise PrepareError {
  let target : Map[String, String] = Map([])
  for group in groups {
    if group.1 == "" {
      raise refuse(BlankSplitValue)
    }
    if !target.contains(group.0) {
      target.set(group.0, group.1)
    }
  }
  keys.map(key => target.get(key).unwrap_or(key))
}

///|
/// The long rows of a `split` column as one series per value (FORMATS.md "Column roles"; `split_sum`
/// in `prepare_reference.py`): the values in order of appearance, the distinct days ascending and
/// each value's sums in file order, 0 where it has no row.
pub fn split_sum(
  days : Array[Int32],
  keys : Array[String],
  values : Array[Double?],
) -> (Array[String], Array[Int32], Array[Array[Double]]) raise PrepareError {
  if days.length() != keys.length() || days.length() != values.length() {
    raise refuse(BadSource)
  }
  let (names, index_of_row) = split_names(keys)
  let distinct = distinct_sorted(days)
  let series = Array::makei(names.length(), _ => {
    Array::make(distinct.length(), 0.0)
  })
  for row, day in days {
    if values[row] is Some(value) {
      let at = distinct.binary_search(day).unwrap_or(0)
      series[index_of_row[row]][at] += value
    }
  }
  (names, distinct, series)
}

///|
/// The distinct values of a `split` column in order of appearance, at most `MAX_SPLIT_CHANNELS`,
/// and the index of each row's value among them.
fn split_names(
  keys : Array[String],
) -> (Array[String], Array[Int32]) raise PrepareError {
  let names : Array[String] = []
  let index_of_row = Array::make(keys.length(), 0)
  for row, key in keys {
    if key == "" {
      raise refuse(BlankSplitValue)
    }
    let mut found = -1
    for i, name in names {
      if name == key {
        found = i
        break
      }
    }
    if found < 0 {
      if names.length() == MAX_SPLIT_CHANNELS {
        raise refuse(TooManySplitValues)
      }
      found = names.length()
      names.push(key)
    }
    index_of_row[row] = found
  }
  (names, index_of_row)
}
