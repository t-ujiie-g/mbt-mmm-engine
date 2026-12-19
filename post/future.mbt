///|
/// A plan a forecast cannot be made from (MODEL.md "Forecast"): a control's
/// or a channel's planned series that does not have a value for each period
/// of the plan, or holds one that is not finite (or, for a channel's
/// variable or frequency, negative), or a plan for a control the model does
/// not have; future baseline columns that are not the model's (`BaseColumns`:
/// their number, or the periods of a column that is shorter or longer than the
/// first); a negative number of periods; no draw to read a next move from;
/// for the evaluation of an event, an actual KPI that is not one finite value
/// per period of the plan, a segment that is empty or reaches outside it, an
/// event of no days; for response curves over periods, a set of periods that
/// is empty (`PeriodSet` with -1) or holds a period outside the data, a
/// multiplier below 0 or not finite, and multipliers tried that are not one
/// per channel (`MultiplierCount`).
pub suberror PlanError {
  Horizon(horizon~ : Int32)
  ControlPlan(control~ : Int32)
  MediaPlan(channel~ : Int32)
  FrequencyPlan(channel~ : Int32)
  BaseColumns(expected~ : Int32, got~ : Int32)
  NoDraws
  Replications(replications~ : Int32)
  ActualKpi
  Segment(first~ : Int32, days~ : Int32)
  EventLength(length~ : Int32)
  PeriodSet(period~ : Int32)
  Multiplier(value~ : Double)
  MultiplierCount(expected~ : Int32, got~ : Int32)
}

///|
/// The baseline columns of the `horizon` periods after `n_times` (MODEL.md
/// "Forecast"), one series of `horizon` values per column: the trend held at
/// its last knot, the seasonality and the weekdays continued, and each control's `planned`
/// values standardised with the mean and standard deviation of its history
/// in `controls`, or 0 (its mean) where it has none, `planned` being shorter
/// than `controls` included. Also returns the controls assumed at their mean.
/// Raises on a negative `horizon`, on a plan of a control that does not have
/// `horizon` finite values, and on more plans than controls.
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
