///|
/// The days of a week: a model of days has `WEEKDAYS - 1` weekday columns
/// (MODEL.md "Baseline").
pub const WEEKDAYS : Int32 = 7

///|
/// The `first_weekday` of a model without weekday columns (MODEL.md "Defaults").
pub const NO_WEEKDAY : Int32 = -1

///|
/// The weekday columns of the baseline (MODEL.md "Baseline"), `n_times` rows
/// stored row by row: column `j - 1` is 1 in the periods whose day of the week
/// `(first_weekday + t) mod 7` is `j`, for `j = 1..6` (Tuesday to Sunday; Monday
/// is the reference), with `t` counted from `first` (later than 0 for the
/// periods after the data). No columns for `NO_WEEKDAY`. It expects a
/// `first_weekday` that `check_first_weekday` accepts; with another, every row
/// is zeros.
pub fn weekday_design(
  n_times : Int32,
  first_weekday : Int32,
  first~ : Int32 = 0,
) -> FixedArray[Double] {
  if first_weekday == NO_WEEKDAY {
    return []
  }
  let n_columns = WEEKDAYS - 1
  let design = FixedArray::make(n_times * n_columns, 0.0)
  for t in 0..<n_times {
    let day = (first_weekday + first + t) % WEEKDAYS
    if day > 0 {
      design[t * n_columns + day - 1] = 1.0
    }
  }
  design
}

///|
/// The number of weekday columns of a baseline whose first period falls on
/// `first_weekday` (MODEL.md "Baseline").
pub fn weekday_columns(first_weekday : Int32) -> Int32 {
  if first_weekday == NO_WEEKDAY {
    0
  } else {
    WEEKDAYS - 1
  }
}

///|
/// Raises `FirstWeekday` for a `first_weekday` that is not a whole number from
/// -1 to 6 (MODEL.md "Input errors").
pub fn check_first_weekday(first_weekday : Int32) -> Unit raise BaselineError {
  if first_weekday < NO_WEEKDAY || first_weekday >= WEEKDAYS {
    raise FirstWeekday(first_weekday~)
  }
}
