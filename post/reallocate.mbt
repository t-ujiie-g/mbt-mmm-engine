///|
/// How far each channel's spend may move by default in `reallocate`, as a
/// share of its present spend (Meridian's default).
pub const REALLOCATION_RANGE : Double = 0.3

///|
/// The equal steps `reallocate` gives the budget out in.
pub const REALLOCATION_STEPS : Int32 = 1000

///|
/// What `reallocate` cannot use (MODEL.md "Budget reallocation"): bounds
/// that do not have one value per channel, a channel's bounds that are not
/// `0 <= lower <= upper` and finite, a budget that is not finite or is below
/// 0, fewer than one step.
pub suberror ReallocationError {
  BoundsLength(expected~ : Int32, got~ : Int32)
  Bounds(channel~ : Int32)
  Budget
  Steps(steps~ : Int32)
}

///|
/// The best spend for a budget and what it is expected to give (MODEL.md
/// "Budget reallocation"): the budget used, each channel's spend before and
/// after and the steps it took, and summarised over the draws each channel's
/// contribution before and after, its ROI after (NaN without spend), and the
/// total contribution of all channels before and after and their difference.
pub struct Reallocation {
  budget : Double
  spend_before : FixedArray[Double]
  spend_after : FixedArray[Double]
  steps_taken : FixedArray[Int32]
  contribution_before : Array[Summary]
  contribution_after : Array[Summary]
  roi_after : Array[Summary]
  total_before : Summary
  total_after : Summary
  uplift : Summary
}

///|
/// One channel's response curve in every draw, kept in the form a step
/// needs: for a media channel its adstocked variable, `ec` and `beta`; for
/// reach and frequency only its total (`beta`), the curve being `m total`.
priv struct Curves {
  rf : Bool
  adstocked : Array[FixedArray[Double]]
  ec : FixedArray[Double]
  beta : FixedArray[Double]
}

///|
fn Curves::new(
  params : Array[@model.Params],
  data : @model.ModelData,
  channel : Int32,
) -> Curves {
  let rf = data.is_rf[channel]
  let n = params.length()
  let ec = FixedArray::make(n, 0.0)
  let beta = FixedArray::make(n, 0.0)
  let adstocked : Array[FixedArray[Double]] = []
  for d, p in params {
    if rf {
      beta[d] = channel_total(p, data, channel)
    } else {
      let (a, scale) = media_scale(p, data, channel)
      adstocked.push(a)
      ec[d] = p.ec[channel]
      beta[d] = scale
    }
  }
  { rf, adstocked, ec, beta, }
}

///|
/// The curve at multiplier `m` in each draw, written into `out`.
fn Curves::values(self : Curves, m : Double, out : FixedArray[Double]) -> Unit {
  for d in 0..<out.length() {
    if self.rf {
      out[d] = self.beta[d] * m
    } else {
      out[d] = self.beta[d] * saturated_sum(self.adstocked[d], m, self.ec[d])
    }
  }
}

///|
/// The spend of each channel with spend that gives the most KPI, on average
/// over the unconstrained `draws` of a model of `data`, for a total `budget`
/// (by default the present total), each channel between `lower` and `upper`
/// times its present spend scaled to the budget (by default `1 -` and
/// `1 + REALLOCATION_RANGE`; Meridian's bounds), found in `steps` equal steps
/// (MODEL.md "Budget reallocation"). A budget the bounds leave out is brought
/// to the nearer end. Raises on bounds, a
/// budget or steps it cannot use (`ReallocationError`), and when a draw does
/// not have `data.n_params()` values.
pub fn reallocate(
  draws : Array[FixedArray[Double]],
  data : @model.ModelData,
  budget? : Double,
  lower? : FixedArray[Double],
  upper? : FixedArray[Double],
  steps~ : Int32 = REALLOCATION_STEPS,
) -> Reallocation raise {
  let c = data.n_channels()
  let n = draws.length()
  let lower = lower.unwrap_or(FixedArray::make(c, 1.0 - REALLOCATION_RANGE))
  let upper = upper.unwrap_or(FixedArray::make(c, 1.0 + REALLOCATION_RANGE))
  for bound in [lower, upper] {
    guard bound.length() == c else {
      raise BoundsLength(expected=c, got=bound.length())
    }
  }
  for i in 0..<c {
    guard 0.0 <= lower[i] && lower[i] <= upper[i] && upper[i].is_finite() else {
      raise Bounds(channel=i)
    }
  }
  if budget is Some(value) && !(value.is_finite() && value >= 0.0) {
    raise Budget
  }
  guard steps >= 1 else { raise Steps(steps~) }
  let params = draws.map(theta => @model.constrain(theta, data))
  let spend = data.spend_total
  let moving = Array::makei(c, i => i).filter(i => spend[i] > 0.0)
  let mut present = 0.0
  for i in moving {
    present += spend[i]
  }
  let asked = budget.unwrap_or(present)
  // The present spend scaled to the budget: each channel's bounds follow it.
  let g = if present > 0.0 { asked / present } else { 1.0 }
  let low = FixedArray::makei(c, i => lower[i] * (g * spend[i]))
  let high = FixedArray::makei(c, i => upper[i] * (g * spend[i]))
  let mut low_total = 0.0
  let mut high_total = 0.0
  for i in moving {
    low_total += low[i]
    high_total += high[i]
  }
  let used = if asked < low_total {
    low_total
  } else if asked > high_total {
    high_total
  } else {
    asked
  }
  let step = (used - low_total) / steps.to_double()
  let taken = FixedArray::make(c, 0)
  let at = (i : Int32, k : Int32) => low[i] + k.to_double() * step
  let curves : Array[Curves?] = Array::makei(c, i => {
    if spend[i] > 0.0 {
      Some(Curves::new(params, data, i))
    } else {
      None
    }
  })
  // Only the channels in `moving` have curves and are evaluated.
  let curve_at = (i : Int32, k : Int32, out : FixedArray[Double]) => {
    if curves[i] is Some(curve) {
      curve.values(at(i, k) / spend[i], out)
    }
  }
  // `current[i]` is channel i's curve at its steps taken, `ahead[i]` one step
  // further: a step taken moves `ahead` into `current` without computing it again.
  let current = Array::makei(c, _ => FixedArray::make(n, 0.0))
  let ahead = Array::makei(c, _ => FixedArray::make(n, 0.0))
  let gains = FixedArray::make(c, 0.0)
  let gain = (i : Int32) => {
    curve_at(i, taken[i] + 1, ahead[i])
    let mut total = 0.0
    for d in 0..<n {
      total += ahead[i][d] - current[i][d]
    }
    gains[i] = total / n.to_double()
  }
  for i in moving {
    curve_at(i, 0, current[i])
    gain(i)
  }
  if step > 0.0 {
    for _ in 0..<steps {
      let mut best = -1
      for i in moving {
        if at(i, taken[i] + 1) > high[i] {
          continue
        }
        if best < 0 || gains[i] > gains[best] {
          best = i
        }
      }
      if best < 0 {
        break
      }
      taken[best] += 1
      let done = current[best]
      current[best] = ahead[best]
      ahead[best] = done
      gain(best)
    }
  }
  let spend_after = FixedArray::makei(c, i => {
    if spend[i] > 0.0 {
      at(i, taken[i])
    } else {
      0.0
    }
  })
  let before = Array::makei(c, i => {
    FixedArray::makei(n, d => channel_total(params[d], data, i))
  })
  let after = Array::makei(c, i => {
    if spend[i] > 0.0 {
      current[i]
    } else {
      before[i]
    }
  })
  let roi_after = Array::makei(c, i => {
    FixedArray::makei(n, d => {
      if spend_after[i] > 0.0 {
        after[i][d] * data.kpi_value / spend_after[i]
      } else {
        @double.not_a_number
      }
    })
  })
  let sum_over_channels = (series : Array[FixedArray[Double]]) => {
    FixedArray::makei(n, d => {
      let mut total = 0.0
      for i in 0..<c {
        total += series[i][d]
      }
      total
    })
  }
  let total_before = sum_over_channels(before)
  let total_after = sum_over_channels(after)
  {
    budget: used,
    spend_before: spend.copy(),
    spend_after,
    steps_taken: taken,
    contribution_before: before.map(summarize),
    contribution_after: after.map(summarize),
    roi_after: roi_after.map(summarize),
    total_before: summarize(total_before),
    total_after: summarize(total_after),
    uplift: summarize(
      FixedArray::makei(n, d => total_after[d] - total_before[d]),
    ),
  }
}
