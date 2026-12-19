///|
/// A baseline that does not fit the data (MODEL.md "Baseline"): fewer than one
/// knot or more knots than periods (`knot_design`), or a negative order of
/// seasonality or more seasonal columns than periods
/// (`check_fourier_order`), or a day of the week of the first period that is
/// not from -1 to 6 (`check_first_weekday`).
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
