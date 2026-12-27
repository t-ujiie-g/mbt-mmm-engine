///|
/// One period in `HOLDOUT_DIVISOR`, rounded up, is held out at the end of the
/// data to measure how well a model predicts (MODEL.md "Model comparison").
pub const HOLDOUT_DIVISOR : Int32 = 10

///|
/// A KPI and a fitted series of different lengths.
pub suberror FitError {
  FitLength(expected~ : Int32, got~ : Int32)
}

///|
/// How close a fitted series is to the KPI, as fractions (MODEL.md "Model comparison"): `r2`,
/// `mape` over the periods where the KPI is not 0, the number of periods it leaves out, and
/// `wmape`. Each is NaN when it has nothing to divide by.
#derive(Debug)
pub struct FitMetrics {
  r2 : Double
  mape : Double
  mape_excluded : Int32
  wmape : Double
}

///|
/// The number of last periods held out: they hold `ceil(T_R / HOLDOUT_DIVISOR)` of the `T_R` periods
/// `recorded`, and start with one of them. 0 without any.
pub fn holdout_length(recorded : FixedArray[Bool]) -> Int32 {
  let n_recorded = recorded.iter().filter(known => known).count()
  let mut left = (n_recorded + HOLDOUT_DIVISOR - 1) / HOLDOUT_DIVISOR
  let mut length = 0
  while left > 0 {
    length += 1
    if recorded[recorded.length() - length] {
      left -= 1
    }
  }
  length
}

///|
/// In each period the mean over the unconstrained `draws` of the expected KPI of the country,
/// baseline plus contributions. Raises `ParamsError` for draws of another length.
pub fn fitted(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
) -> FixedArray[Double] raise {
  let source = Source::new(model)
  let t = source.n_times
  let fits = Array::makei(t, _ => FixedArray::make(draws.length(), 0.0))
  for d, theta in draws {
    for s, fit in source.draw(theta).decompose().expected() {
      fits[s][d] = fit
    }
  }
  FixedArray::makei(t, s => summarize(fits[s]).mean)
}

///|
/// R², MAPE and wMAPE of `fitted` against the KPI `actual`, sums taken from
/// the first period (MODEL.md "Model comparison"). Raises when the two do
/// not have the same length.
pub fn fit_metrics(
  actual : FixedArray[Double],
  fitted : FixedArray[Double],
) -> FitMetrics raise FitError {
  let n = actual.length()
  guard fitted.length() == n else {
    raise FitLength(expected=n, got=fitted.length())
  }
  let mean = @num.mean(actual)
  let mut residual = 0.0
  let mut spread = 0.0
  let mut relative = 0.0
  let mut counted = 0
  let mut absolute_error = 0.0
  let mut absolute = 0.0
  for t in 0..<n {
    let y = actual[t]
    let error = y - fitted[t]
    residual += error * error
    spread += (y - mean) * (y - mean)
    if y != 0.0 {
      relative += error.abs() / y.abs()
      counted += 1
    }
    absolute_error += error.abs()
    absolute += y.abs()
  }
  {
    r2: if spread > 0.0 && !@num.is_constant(actual) {
      1.0 - residual / spread
    } else {
      @double.not_a_number
    },
    mape: if counted > 0 {
      relative / counted.to_double()
    } else {
      @double.not_a_number
    },
    mape_excluded: n - counted,
    wmape: if absolute > 0.0 {
      absolute_error / absolute
    } else {
      @double.not_a_number
    },
  }
}
