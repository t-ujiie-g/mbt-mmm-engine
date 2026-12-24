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
/// Adds the curve of draw `d` at each of the `multipliers` to `out`.
fn Curves::add(
  self : Curves,
  d : Int32,
  multipliers : FixedArray[Double],
  out : FixedArray[Double],
) -> Unit {
  let draw = self.draws[d]
  let beta = self.beta[d]
  if self.straight {
    for k, m in multipliers {
      out[k] += beta * m
    }
    return
  }
  let a = if self.adstocked.is_empty() {
    draw.adstocked(self.channel)
  } else {
    self.adstocked[d]
  }
  for k, m in multipliers {
    out[k] += beta * draw.saturated(self.channel, a, m)
  }
}

///|
/// How many steps of a channel are computed at once when its adstocked variable is not kept: it is
/// then computed once for all of them. The steps the channel does not take are computed for nothing.
const STEPS_AT_ONCE : Int32 = 32

///|
/// The curve of a channel along its steps, the sum of those of its paths: `multiplier(k)` after `k`
/// steps, at most `limit` of them. `gains` holds what each step from `from` on adds, averaged over the
/// draws, and `reached` the curve in each draw after the last of these.
priv struct Climb {
  curves : Array[Curves]
  multiplier : (Int32) -> Double
  limit : Int32
  at_once : Int32
  reached : FixedArray[Double]
  mut from : Int32
  mut gains : FixedArray[Double]
}

///|
fn Climb::new(
  curves : Array[Curves],
  n : Int32,
  limit : Int32,
  multiplier : (Int32) -> Double,
) -> Climb {
  let kept = curves.all(curve => curve.straight || !curve.adstocked.is_empty())
  let climb = {
    curves,
    multiplier,
    limit,
    at_once: if kept {
      1
    } else {
      STEPS_AT_ONCE
    },
    reached: FixedArray::make(n, 0.0),
    from: 0,
    gains: [],
  }
  climb.each_draw([multiplier(0)], (d, curve) => climb.reached[d] = curve[0])
  climb
}

///|
/// Calls `f` with each draw and its curve at the `multipliers`, in an array used again for the next.
fn Climb::each_draw(
  self : Climb,
  multipliers : FixedArray[Double],
  f : (Int32, FixedArray[Double]) -> Unit,
) -> Unit {
  let curve = FixedArray::make(multipliers.length(), 0.0)
  for d in 0..<self.reached.length() {
    curve.fill(0.0)
    for path in self.curves {
      path.add(d, multipliers, curve)
    }
    f(d, curve)
  }
}

///|
/// Computes the next gains, from step `from` on, where `reached` stands: below the limit.
fn Climb::go_on(self : Climb, from : Int32) -> Unit {
  let left = self.limit - from
  let count = if left < self.at_once { left } else { self.at_once }
  self.from = from
  self.gains = FixedArray::make(count, 0.0)
  let multipliers = FixedArray::makei(count, k => {
    (self.multiplier)(from + k + 1)
  })
  self.each_draw(multipliers, (d, curve) => {
    let mut before = self.reached[d]
    for k, value in curve {
      self.gains[k] += value - before
      before = value
    }
    self.reached[d] = before
  })
  let n = self.reached.length().to_double()
  for k in 0..<count {
    self.gains[k] /= n
  }
}

///|
/// What the step after `taken` adds, which has to be within the limit.
fn Climb::gain(self : Climb, taken : Int32) -> Double {
  if taken - self.from == self.gains.length() {
    self.go_on(taken)
  }
  self.gains[taken - self.from]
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
/// The spend per channel that gives the most KPI for a `budget` (the present total by default), each
/// within `lower` to `upper` times its present spend scaled to it, in `steps` steps (MODEL.md
/// "Budget reallocation"). Raises `ReallocationError`, `ParamsError`, `FunnelError`.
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
  // Only the channels in `moving` have a climb.
  let climbs = Array::makei(c, i => {
    if !(spend[i] > 0.0) {
      return None
    }
    // The steps within the upper bound.
    let mut limit = 0
    while step > 0.0 && limit < steps && at(i, limit + 1) <= high[i] {
      limit += 1
    }
    let curves = funnel.paths(i).map(path => Curves::new(funnel, path, read))
    Some(Climb::new(curves, n, limit, k => at(i, k) / spend[i]))
  })
  for _ in 0..<steps {
    let mut best = -1
    let mut most = 0.0
    for i, climb in climbs {
      if climb is Some(climb) && taken[i] < climb.limit {
        let gain = climb.gain(taken[i])
        if best < 0 || gain > most {
          best = i
          most = gain
        }
      }
    }
    if best < 0 {
      break
    }
    taken[best] += 1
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
  let after = climbs.mapi((i, climb) => {
    guard climb is Some(climb) else { return before[i] }
    let values = FixedArray::make(n, 0.0)
    climb.each_draw([(climb.multiplier)(taken[i])], (d, curve) => {
      values[d] = curve[0]
    })
    values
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
