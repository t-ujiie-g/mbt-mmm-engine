///|
/// The days of a week: a model of days has `WEEKDAYS - 1` weekday columns
/// (MODEL.md "Baseline").
pub const WEEKDAYS : Int32 = 7

///|
/// The `first_weekday` of a model without weekday columns (MODEL.md "Defaults").
pub const NO_WEEKDAY : Int32 = -1

///|
/// A baseline that does not fit the data (MODEL.md "Baseline"): a number of
/// knots (`knot_design`), an order of seasonality (`check_fourier_order`) or a
/// day of the week of the first period (`check_first_weekday`) out of range.
pub suberror BaselineError {
  KnotCount(n_times~ : Int32, n_knots~ : Int32)
  FourierOrder(n_times~ : Int32, order~ : Int32)
  FirstWeekday(first_weekday~ : Int32)
}

///|
/// Weights of the time-varying intercept (MODEL.md "Baseline"), `n_times` rows of
/// `n_knots` columns stored row by row. Row `t` interpolates linearly between the
/// two knots around it; one knot is a constant intercept.
pub fn knot_design(
  n_times : Int32,
  n_knots : Int32,
) -> FixedArray[Double] raise BaselineError {
  if n_knots < 1 || n_knots > n_times {
    raise KnotCount(n_times~, n_knots~)
  }
  if n_knots == 1 {
    return FixedArray::make(n_times, 1.0)
  }
  let weights = FixedArray::make(n_times * n_knots, 0.0)
  let step = (n_times - 1).to_double() / (n_knots - 1).to_double()
  for t in 0..<n_times {
    let pos = t.to_double() / step
    // The last period sits on the last knot: it belongs to the segment before it.
    let segment = pos.to_int()
    let k = if segment > n_knots - 2 { n_knots - 2 } else { segment }
    let frac = pos - k.to_double()
    weights[t * n_knots + k] = 1.0 - frac
    weights[t * n_knots + k + 1] = frac
  }
  weights
}

///|
/// The seasonality columns of the baseline (MODEL.md "Baseline"), `n_times`
/// rows stored row by row: `sin(2 pi k t / period)` then `cos(2 pi k t / period)`
/// for `k = 1..order`, with `t` counted from `first` (later than 0 for the
/// periods after the data).
pub fn fourier_design(
  n_times : Int32,
  period : Double,
  order : Int32,
  first~ : Int32 = 0,
) -> FixedArray[Double] {
  let n_columns = 2 * order
  let design = FixedArray::make(n_times * n_columns, 0.0)
  for t in 0..<n_times {
    for k in 1..<=order {
      let angle = 2.0 *
        @math.PI *
        k.to_double() *
        (first + t).to_double() /
        period
      design[t * n_columns + 2 * (k - 1)] = @num.sin(angle)
      design[t * n_columns + 2 * (k - 1) + 1] = @num.cos(angle)
    }
  }
  design
}

///|
/// Raises `FourierOrder` for a negative `order` or for more seasonal columns
/// (`2 order`) than the `n_times` periods of the data (MODEL.md "Baseline").
pub fn check_fourier_order(
  n_times : Int32,
  order : Int32,
) -> Unit raise BaselineError {
  if order < 0 || order > n_times / 2 {
    raise FourierOrder(n_times~, order~)
  }
}

///|
/// The weekday columns of the baseline (MODEL.md "Baseline"), `n_times` rows
/// stored row by row: column `j - 1` is 1 in the periods whose day of the week
/// `(first_weekday + t) mod WEEKDAYS` is `j`, Monday (0) being the reference;
/// `t` counts from `first` (later than 0 for the periods after the data). No
/// columns for `NO_WEEKDAY`. It expects a day `check_first_weekday` accepts.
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
