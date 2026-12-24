///|
/// The inputs that cannot be scaled (MODEL.md "Input errors").
pub suberror ScaleError {
  ConstantKpi
  NoSpend
}

///|
/// The population standard deviation of `xs` around `center`.
fn std(xs : FixedArray[Double], center : Double) -> Double {
  let mut squares = 0.0
  for x in xs {
    squares += (x - center) * (x - center)
  }
  (squares / xs.length().to_double()).sqrt()
}

///|
/// One channel's spend divided by the median of its non-zero values, and that
/// median, over `rows` series of one length laid end to end; the first `history`
/// values of each count in the median, but some spend must come after them. It
/// aborts unless `rows` is from 1 to the number of values.
pub fn scale_media(
  spend : FixedArray[Double],
  history~ : Int32 = 0,
  rows~ : Int32 = 1,
) -> (FixedArray[Double], Double) raise ScaleError {
  let length = spend.length() / rows
  let nonzero = []
  let mut active = false
  for at, x in spend {
    if x > 0.0 {
      nonzero.push(x)
      active = active || at % length >= history
    }
  }
  if !active {
    raise NoSpend
  }
  let median = @num.median(FixedArray::from_array(nonzero))
  (spend.map(x => x / median), median)
}

///|
/// The KPI centred and scaled with its population standard deviation, then its
/// mean and that standard deviation.
pub fn scale_kpi(
  kpi : FixedArray[Double],
) -> (FixedArray[Double], Double, Double) raise ScaleError {
  let center = @num.mean(kpi)
  let spread = std(kpi, center)
  if @num.is_constant(kpi) || spread == 0.0 {
    raise ConstantKpi
  }
  (kpi.map(y => (y - center) / spread), center, spread)
}

///|
/// A control column centred and scaled; a constant column becomes zeros.
pub fn standardize(xs : FixedArray[Double]) -> FixedArray[Double] {
  standardize_like(xs, xs)
}

///|
/// `values` centred and scaled with the mean and population standard deviation
/// of `history`, as `standardize` scales `history` itself; zeros when `history`
/// is constant. Used for the future values of a control.
pub fn standardize_like(
  values : FixedArray[Double],
  history : FixedArray[Double],
) -> FixedArray[Double] {
  let center = @num.mean(history)
  let spread = std(history, center)
  if @num.is_constant(history) || spread == 0.0 {
    FixedArray::make(values.length(), 0.0)
  } else {
    values.map(x => (x - center) / spread)
  }
}
