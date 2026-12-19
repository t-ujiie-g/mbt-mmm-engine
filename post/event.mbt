///|
/// The days before an event whose mean variable is a channel's pace (MODEL.md
/// "Evaluation of an event").
pub const EVENT_PACE_DAYS : Int32 = 56

///|
/// The most check windows of an event (MODEL.md "Evaluation of an event").
pub const EVENT_CHECKS : Int32 = 4

///|
/// What an evaluated event gives for one segment of its plan (MODEL.md
/// "Evaluation of an event"): its first day and number of days, the actual
/// KPI over them, and summarised over the draws the baseline (the predicted
/// KPI summed over them) and the uplift (actual minus baseline); and the
/// multiplier (actual over baseline) as `event_multiplier` reads it.
pub struct EventEffect {
  first : Int32
  days : Int32
  actual : Double
  baseline : Summary
  multiplier : Summary
  uplift : Summary
}

///|
/// The pace of a variable before day `start`: its mean over the
/// `EVENT_PACE_DAYS` days before it (all of them when fewer), summed from
/// the first day; 0 with no day before.
pub fn event_pace(x : FixedArray[Double], start : Int32) -> Double {
  let last = if start < x.length() { start } else { x.length() }
  let first = if last - EVENT_PACE_DAYS > 0 {
    last - EVENT_PACE_DAYS
  } else {
    0
  }
  guard last > first else { return 0.0 }
  let mut sum = 0.0
  for t in first..<last {
    sum += x[t]
  }
  sum / (last - first).to_double()
}

///|
/// The first days of the check windows of the event of `length` days from day
/// `start` (MODEL.md "Evaluation of an event"): up to `EVENT_CHECKS`, the
/// latest first, each with at least a year of days before it (`P` the whole
/// periods of `periods_per_year`) and clear of the `declared` periods (first
/// day, number of days). Raises `EventLength` for an event of no days.
pub fn check_windows(
  start : Int32,
  length : Int32,
  declared : Array[(Int32, Int32)],
  periods_per_year : Double,
) -> Array[Int32] raise PlanError {
  guard length >= 1 else { raise EventLength(length~) }
  let whole = periods_per_year.floor().to_int().to_int64()
  let out = []
  // In 64 bits: a declared period near the ends of Int32 must not wrap.
  let mut end = start.to_int64()
  let n = length.to_int64()
  while out.length() < EVENT_CHECKS && end - n >= whole {
    let a = end - n
    let mut clash : Int64? = None
    for period in declared {
      let (first, days) = period
      let f = first.to_int64()
      if f < a + n && a < f + days.to_int64() {
        clash = match clash {
          Some(c) if c <= f => Some(c)
          _ => Some(f)
        }
      }
    }
    match clash {
      Some(c) => end = c
      None => {
        out.push(a.to_int())
        end = a
      }
    }
  }
  out
}

///|
/// The multiplier and the uplift of each segment (first day, number of days)
/// of a plan (MODEL.md "Evaluation of an event"): per draw the predicted KPI
/// of each period as `forecast` draws it with `noise_seed`, summed over the
/// segment, against the `actual` KPI of those periods. The plan is given as
/// for `forecast`. Raises on what `forecast` refuses, on an actual KPI that
/// is not one finite value per period of the plan, and on a segment that is
/// empty or reaches outside it.
pub fn event_effect(
  draws : Array[FixedArray[Double]],
  data : @model.ModelData,
  future_base : Array[FixedArray[Double]],
  media : Array[FixedArray[Double]],
  actual : FixedArray[Double],
  segments : Array[(Int32, Int32)],
  noise_seed : UInt64,
  frequency~ : Array[FixedArray[Double]] = [],
) -> Array[EventEffect] raise {
  let c = data.n_channels()
  let horizon = check_plan(data, future_base, media, frequency)
  guard actual.length() == horizon && actual.iter().all(v => v.is_finite()) else {
    raise ActualKpi
  }
  for segment in segments {
    let (first, days) = segment
    guard days >= 1 && first >= 0 && days <= horizon - first else {
      raise Segment(first~, days~)
    }
  }
  let n = draws.length()
  let scaled = Array::makei(c, i => {
    FixedArray::makei(horizon, h => media[i][h] / data.media_median[i])
  })
  let rng = @num.Rng::new(noise_seed, chain=0)
  let baselines = Array::makei(segments.length(), _ => FixedArray::make(n, 0.0))
  let expected = FixedArray::make(horizon, 0.0)
  let predicted = FixedArray::make(horizon, 0.0)
  for d, theta in draws {
    let params = @model.constrain(theta, data)
    let (baseline, parts) = plan_parts(
      params, data, future_base, scaled, frequency, horizon,
    )
    for h in 0..<horizon {
      expected[h] = baseline[h]
    }
    for i in 0..<c {
      for h in 0..<horizon {
        expected[h] += parts[i][h]
      }
    }
    let noise = params.sigma * data.y_std
    for h in 0..<horizon {
      predicted[h] = expected[h] + noise * rng.normal()
    }
    for j, segment in segments {
      let (first, days) = segment
      let mut sum = 0.0
      for h in first..<(first + days) {
        sum += predicted[h]
      }
      baselines[j][d] = sum
    }
  }
  segments.mapi((j, segment) => {
    let (first, days) = segment
    let mut a = 0.0
    for h in first..<(first + days) {
      a += actual[h]
    }
    let b = baselines[j]
    let baseline = summarize(b)
    {
      first,
      days,
      actual: a,
      baseline,
      multiplier: event_multiplier(a, b, baseline),
      uplift: summarize(FixedArray::makei(n, d => a - b[d])),
    }
  })
}

///|
/// The summary of the multiplier `actual / B` from the draws `b` of the
/// baseline and their summary (MODEL.md "Evaluation of an event"). With the
/// baseline's 5% point above 0, its quantiles are the actual over the
/// baseline's, the other way round, and its mean that over the draws when
/// every draw is above 0. With only the baseline's median above 0 and an
/// actual above 0, its 95% point is infinite. Otherwise it is not a number.
fn event_multiplier(
  actual : Double,
  b : FixedArray[Double],
  baseline : Summary,
) -> Summary {
  let nan = @double.not_a_number
  if baseline.q05 > 0.0 {
    let low = actual / baseline.q95
    let high = actual / baseline.q05
    let mean = if b.iter().all(v => v > 0.0) {
      @num.sum(b.map(v => actual / v)) / b.length().to_double()
    } else {
      nan
    }
    {
      mean,
      q05: if low < high {
        low
      } else {
        high
      },
      q50: actual / baseline.q50,
      q95: if low < high {
        high
      } else {
        low
      },
    }
  } else if baseline.q50 > 0.0 && actual > 0.0 {
    {
      mean: nan,
      q05: actual / baseline.q95,
      q50: actual / baseline.q50,
      q95: @double.infinity,
    }
  } else {
    { mean: nan, q05: nan, q50: nan, q95: nan, }
  }
}
