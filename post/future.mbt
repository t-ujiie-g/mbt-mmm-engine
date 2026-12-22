///|
/// The baseline columns of the `horizon` periods after `n_times` (MODEL.md "Forecast"): the trend
/// at its last knot, the seasonality and weekdays continued, the `planned` controls standardised
/// like their history or 0 (their mean). Also returns the controls assumed at their mean.
pub fn future_base_design(
  n_times : Int32,
  config : @model.Config,
  horizon : Int32,
  controls : Array[FixedArray[Double]],
  planned : Array[FixedArray[Double]?],
) -> (Array[FixedArray[Double]], Array[Int32]) raise PlanError {
  guard horizon >= 0 else { raise Horizon(horizon~) }
  guard planned.length() <= controls.length() else {
    raise ControlPlan(control=controls.length())
  }
  let base : Array[FixedArray[Double]] = []
  for k in 0..<config.n_knots {
    let weight = if k == config.n_knots - 1 { 1.0 } else { 0.0 }
    base.push(FixedArray::make(horizon, weight))
  }
  let n_columns = 2 * config.fourier_order
  let seasons = @transform.fourier_design(
    horizon,
    config.period,
    config.fourier_order,
    first=n_times,
  )
  for column in 0..<n_columns {
    base.push(FixedArray::makei(horizon, h => seasons[h * n_columns + column]))
  }
  let n_weekdays = @transform.weekday_columns(config.first_weekday)
  let weekdays = @transform.weekday_design(
    horizon,
    config.first_weekday,
    first=n_times,
  )
  for column in 0..<n_weekdays {
    base.push(
      FixedArray::makei(horizon, h => weekdays[h * n_weekdays + column]),
    )
  }
  let assumed = []
  for j, history in controls {
    let future = if j < planned.length() { planned[j] } else { None }
    guard future is Some(values) else {
      assumed.push(j)
      base.push(FixedArray::make(horizon, 0.0))
      continue
    }
    guard values.length() == horizon && values.iter().all(v => v.is_finite()) else {
      raise ControlPlan(control=j)
    }
    base.push(@transform.standardize_like(values, history))
  }
  (base, assumed)
}

///|
/// `future_base_design` for the controls of a model of geos: a plan holds one series for the
/// country, so it can plan a national control only, and one with a series per geo stays at its mean
/// (MODEL.md "Results of a geo model"); a plan for it raises `ControlPlan`.
pub fn geo_future_base_design(
  n_times : Int32,
  config : @model.Config,
  horizon : Int32,
  controls : Array[@model.GeoSeries],
  planned : Array[FixedArray[Double]?],
) -> (Array[FixedArray[Double]], Array[Int32]) raise PlanError {
  let histories : Array[FixedArray[Double]] = []
  for j, control in controls {
    match control {
      Nationwide(history) => histories.push(history)
      PerGeo(_) => {
        guard !(planned.get(j) is Some(Some(_))) else {
          raise ControlPlan(control=j)
        }
        histories.push([])
      }
    }
  }
  future_base_design(n_times, config, horizon, histories, planned)
}
