///|
/// How far each channel's spend may move by default in `reallocate`, as a
/// share of its present spend (Meridian's default).
pub const REALLOCATION_RANGE : Double = 0.3

///|
/// The equal steps `reallocate` gives the budget out in.
pub const REALLOCATION_STEPS : Int32 = 1000

///|
/// What `reallocate` cannot use (MODEL.md "Budget reallocation"): bounds that do not have one
/// value per channel, a channel's bounds that are not `0 <= lower <= upper` and finite, a budget
/// that is not finite or is below 0, fewer than one step.
pub suberror ReallocationError {
  BoundsLength(expected~ : Int32, got~ : Int32)
  Bounds(channel~ : Int32)
  Budget
  Steps(steps~ : Int32)
}

///|
/// The best spend for a budget and what it is expected to give (MODEL.md "Budget reallocation"):
/// each channel's spend and contribution before and after, its ROI after (NaN without spend), and
/// the total contribution before and after and their difference.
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
/// One path's response curve in every draw, kept in the form a step needs: for a media channel
/// `beta` and its adstocked variable, but not with a series per geo, which `values` computes again
/// (too much memory); for a straight line its total (`beta`), the curve being `m total`.
priv struct Curves {
  draws : Array[Draw]
  channel : Int32
  straight : Bool
  adstocked : Array[Array[FixedArray[Double]]]
  beta : FixedArray[Double]
}

///|
fn Curves::new(
  funnel : Funnel,
  path : Path,
  read : Array[FunnelDraw],
) -> Curves {
  let { part, channel, } = path
  let source = funnel.sources[part]
  let draws = read.map(draw => draw.parts[part])
  let straight = source.spec.is_straight(channel)
  let adstocked = []
  let beta = FixedArray::makei(draws.length(), d => {
    let draw = draws[d]
    if straight {
      draw.channel_total(channel)
    } else {
      let a = draw.adstocked(channel)
      if source.is_nationwide(channel) {
        adstocked.push(a)
      }
      draw.beta(channel, a)
    }
  })
  { draws, channel, straight, adstocked, beta, }
}

///|
/// Adds the curve at multiplier `m` in each draw to `out`.
fn Curves::add(self : Curves, m : Double, out : FixedArray[Double]) -> Unit {
  for d, draw in self.draws {
    out[d] += if self.straight {
      self.beta[d] * m
    } else {
      let a = if self.adstocked.is_empty() {
        draw.adstocked(self.channel)
      } else {
        self.adstocked[d]
      }
      self.beta[d] * draw.saturated(self.channel, a, m)
    }
  }
}

///|
fn check_reallocation(
  c : Int32,
  lower : FixedArray[Double],
  upper : FixedArray[Double],
  budget : Double?,
  steps : Int32,
) -> Unit raise ReallocationError {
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
}

///|
/// The spend of each channel that gives the most KPI over the unconstrained `draws` for a `budget`
/// (the present total by default, brought within the bounds), each within `lower` to `upper` times
/// its present spend scaled to the budget, in `steps` equal steps (MODEL.md "Budget reallocation"),
/// by the total effects with the `mediators` of a full funnel.
pub fn reallocate(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  budget? : Double,
  lower? : FixedArray[Double],
  upper? : FixedArray[Double],
  steps~ : Int32 = REALLOCATION_STEPS,
  mediators~ : Array[Mediator] = [],
) -> Reallocation raise {
  let funnel = Funnel::new(draws, model, mediators)
  let { spend_total, kpi_value, .. } = funnel.sources[0].spec
  let c = funnel.n_channels()
  let spend = FixedArray::makei(c, i => spend_total[i])
  let n = draws.length()
  let lower = lower.unwrap_or(FixedArray::make(c, 1.0 - REALLOCATION_RANGE))
  let upper = upper.unwrap_or(FixedArray::make(c, 1.0 + REALLOCATION_RANGE))
  check_reallocation(c, lower, upper, budget, steps)
  let read = funnel.read()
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
  // Only the channels in `moving` have curves and are evaluated.
  let curves = Array::makei(c, i => {
    if spend[i] > 0.0 {
      funnel.paths(i).map(path => Curves::new(funnel, path, read))
    } else {
      []
    }
  })
  let curve_at = (i : Int32, k : Int32, out : FixedArray[Double]) => {
    out.fill(0.0)
    for curve in curves[i] {
      curve.add(at(i, k) / spend[i], out)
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
    FixedArray::makei(n, d => read[d].channel_total(i))
  })
  let after = Array::makei(c, i => {
    if spend[i] > 0.0 {
      current[i]
    } else {
      before[i]
    }
  })
  let roi_after = Array::makei(c, i => {
    returns(after[i], kpi_value, spend_after[i])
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
    spend_before: spend,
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
