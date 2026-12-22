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
  let (names, index_of_row) = split_names(keys, MAX_SPLIT_VALUES)
  let totals = Array::make(names.length(), 0.0)
  for row, value in values {
    if value is Some(value) {
      totals[index_of_row[row]] += value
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
  let targets = targets_of(groups, blank=BlankSplitValue)
  keys.map(key => targets.get(key).unwrap_or(key))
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
  let (names, index_of_row) = split_names(keys, MAX_SPLIT_CHANNELS)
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
/// The distinct values of a `split` column in order of appearance, at most `most`, and the index of
/// each row's value among them.
fn split_names(
  keys : Array[String],
  most : Int32,
) -> (Array[String], Array[Int32]) raise PrepareError {
  index_names(keys, most~, blank=BlankSplitValue, too_many=TooManySplitValues)
}
