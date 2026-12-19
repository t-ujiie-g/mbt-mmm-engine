///|
/// A value over the draws: its mean and its 5%, 50% and 95% quantiles
/// (MODEL.md "Results").
#derive(Debug)
pub(all) struct Summary {
  mean : Double
  q05 : Double
  q50 : Double
  q95 : Double
}

///|
/// The quantiles of a summary's interval, also those of a next move's interval.
const LOW_QUANTILE : Double = 0.05

///|
const HIGH_QUANTILE : Double = 0.95

///|
/// The summary of a value with no draw, or NaN in some draw: every part NaN.
pub fn Summary::missing() -> Summary {
  {
    mean: @double.not_a_number,
    q05: @double.not_a_number,
    q50: @double.not_a_number,
    q95: @double.not_a_number,
  }
}

///|
/// The quantile `q` of the values `sorted`, in ascending order, as NumPy's default computes it: at
/// position `q (n - 1)`, between the order statistics around it, from the lower one below halfway
/// and from the upper one from halfway on.
fn quantile(sorted : FixedArray[Double], q : Double) -> Double {
  let n = sorted.length()
  let position = (n - 1).to_double() * q
  let below = position.floor()
  let i = below.to_int()
  let next = if i + 1 < n { i + 1 } else { n - 1 }
  let gamma = position - below
  let a = sorted[i]
  let b = sorted[next]
  let diff = b - a
  if gamma >= 0.5 {
    b - diff * (1.0 - gamma)
  } else {
    a + diff * gamma
  }
}

///|
/// The summary of `values`, one per draw: the mean (their sum from the first,
/// divided by their number) and the quantiles of `quantile`. Every part is
/// NaN when there is no value or any value is NaN.
pub fn summarize(values : FixedArray[Double]) -> Summary {
  let n = values.length()
  guard n > 0 else { return Summary::missing() }
  for x in values {
    guard !x.is_nan() else { return Summary::missing() }
  }
  let sorted = values.copy()
  sorted.sort()
  {
    mean: @num.sum(values) / n.to_double(),
    q05: quantile(sorted, LOW_QUANTILE),
    q50: quantile(sorted, 0.5),
    q95: quantile(sorted, HIGH_QUANTILE),
  }
}
