///|
/// How far each channel's spend may move by default in `reallocate`, as a
/// share of its present spend (Meridian's default).
pub const REALLOCATION_RANGE : Double = 0.3

///|
/// The equal steps `reallocate` gives the budget out in.
pub const REALLOCATION_STEPS : Int32 = 1000

///|
/// The most steps `reallocate` takes: each reads a curve in every draw.
pub const MAX_REALLOCATION_STEPS : Int32 = 100_000

///|
/// What `reallocate` cannot use (MODEL.md "Budget reallocation"): bounds that do not have one
/// value per channel, a channel's bounds that are not `0 <= lower <= upper` and finite, a budget
/// that is not finite or is below 0, steps that are not from 1 to `MAX_REALLOCATION_STEPS`.
pub suberror ReallocationError {
  BoundsLength(expected~ : Int32, got~ : Int32)
  Bounds(channel~ : Int32)
  Budget
  Steps(steps~ : Int32)
}

///|
/// The best spend for a budget and what it is expected to give (MODEL.md "Budget reallocation"), per
/// channel and in total. `boundary` is the end of the spend seen as in `PeriodCurve`, 1 over the
/// whole data. `boundary` and `roi_after` are NaN without spend.
pub struct Reallocation {
  budget : Double
  spend_before : FixedArray[Double]
  spend_after : FixedArray[Double]
  steps_taken : FixedArray[Int32]
  boundary : FixedArray[Double]
  contribution_before : Array[Summary]
  contribution_after : Array[Summary]
  roi_after : Array[Summary]
  total_before : Summary
  total_after : Summary
  uplift : Summary
}

///|
/// One path's curve in every draw, kept in the form a step needs: for a media channel `beta` and its
/// adstocked variable, but not with a series per geo, which `add` computes again (too much memory);
/// for a straight line its value at 1 (`beta`).
priv struct Curves {
  draws : Array[Draw]
  channel : Int32
  straight : Bool
  variable : Variable
  adstocked : Array[Variable]
  beta : FixedArray[Double]
}

///|
/// A channel's series split in what a reallocation multiplies and, over a set of periods, the rest:
/// None when all of it is multiplied, the media before the KPI too.
priv struct Variable {
  moved : Array[FixedArray[Double]]
  rest : Array[FixedArray[Double]]?
}

///|
/// `series`, which start `history` periods before the KPI, for the periods `inside` or all of them.
fn Variable::new(
  series : Array[FixedArray[Double]],
  history : Int32,
  inside : FixedArray[Bool]?,
) -> Variable {
  guard inside is Some(inside) else { return { moved: series, rest: None, } }
  let kept = (moved : Bool) => {
    series.map(x => {
      x.mapi((s, v) => {
        if (s >= history && inside[s - history]) == moved {
          v
        } else {
          0.0
        }
      })
    })
  }
  { moved: kept(true), rest: Some(kept(false)), }
}

///|
fn Variable::adstocked(
  self : Variable,
  draw : Draw,
  channel : Int32,
) -> Variable {
  {
    moved: draw.adstocked(channel, self.moved),
    rest: self.rest.map(rest => draw.adstocked(channel, rest)),
  }
}

///|
fn Curves::new(
  funnel : Funnel,
  path : Path,
  read : Array[FunnelDraw],
  inside : FixedArray[Bool]?,
) -> Curves {
  let { part, channel, } = path
  let source = funnel.sources[part]
  let draws = read.map(draw => draw.parts[part])
  let straight = source.spec.is_straight(channel)
  let history = source.spec.history
  let variable = Variable::new(source.media[channel], history, inside)
  let scratch = inside.map(inside => PeriodScratch::new(inside, history, 1))
  let adstocked = []
  let beta = FixedArray::makei(draws.length(), d => {
    let draw = draws[d]
    if straight {
      guard scratch is Some(w) else { return draw.channel_total(channel) }
      period_draw(draw, channel, [1.0], w)
      w.curve[0]
    } else {
      let a = variable.adstocked(draw, channel)
      if source.is_nationwide(channel) {
        adstocked.push(a)
      }
      let whole = if a.rest is None {
        a.moved
      } else {
        draw.adstocked(channel, source.media[channel])
      }
      draw.beta(channel, whole)
    }
  })
  { draws, channel, straight, variable, adstocked, beta, }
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
    self.variable.adstocked(draw, self.channel)
  } else {
    self.adstocked[d]
  }
  for k, m in multipliers {
    out[k] += beta *
      (match a.rest {
        None => draw.saturated(self.channel, a.moved, m)
        Some(rest) => draw.saturated_over(self.channel, a.moved, rest, m)
      })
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
  guard steps >= 1 && steps <= MAX_REALLOCATION_STEPS else {
    raise Steps(steps~)
  }
}

///|
/// The spend per channel that gives the most KPI for a `budget` (the present total by default), each
/// within `lower` to `upper` times its present spend scaled to it, in `steps` steps (MODEL.md
/// "Budget reallocation"). Raises `ReallocationError`, `ParamsError`, `FunnelError` and `NoDraws`.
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
  let { spec, .. } = funnel.sources[0]
  let c = funnel.n_channels()
  let boundary = FixedArray::makei(c, i => {
    if spec.spend_total[i] > 0.0 {
      1.0
    } else {
      @double.not_a_number
    }
  })
  let spend = FixedArray::makei(c, i => spec.spend_total[i])
  funnel.reallocate(spend, boundary, None, budget, lower, upper, steps)
}

///|
/// `reallocate` over the set `periods` alone, the spend outside it as it was (MODEL.md "Budget
/// reallocation", "Over a set of periods"). `spend` is each channel's in the country, as the data has
/// it. Raises also `PeriodSet` (-1 for an empty set, else one outside the data or given twice), `SeriesLength`.
pub fn reallocate_periods(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  spend : Array[FixedArray[Double]],
  periods : Array[Int32],
  budget? : Double,
  lower? : FixedArray[Double],
  upper? : FixedArray[Double],
  steps~ : Int32 = REALLOCATION_STEPS,
  mediators~ : Array[Mediator] = [],
) -> Reallocation raise {
  let funnel = Funnel::new(draws, model, mediators)
  let inside = period_set(funnel.sources[0].n_times, periods, [])
  let given = FixedArray::make(inside.length(), false)
  for p in periods {
    guard !given[p] else { raise PeriodSet(period=p) }
    given[p] = true
  }
  let spent = FixedArray::make(funnel.n_channels(), 0.0)
  let boundary = FixedArray::make(funnel.n_channels(), @double.not_a_number)
  for channel in funnel.paid(spend, inside) {
    spent[channel.0] = channel.1
    boundary[channel.0] = channel.2
  }
  funnel.reallocate(spent, boundary, Some(inside), budget, lower, upper, steps)
}

///|
/// The reallocation of the spend `spend` of the channels, in the periods `inside` or the whole data.
fn Funnel::reallocate(
  self : Funnel,
  spend : FixedArray[Double],
  boundary : FixedArray[Double],
  inside : FixedArray[Bool]?,
  budget : Double?,
  lower : FixedArray[Double]?,
  upper : FixedArray[Double]?,
  steps : Int32,
) -> Reallocation raise {
  let kpi_value = self.sources[0].spec.kpi_value
  let c = spend.length()
  let n = self.draws.length()
  let lower = lower.unwrap_or(FixedArray::make(c, 1.0 - REALLOCATION_RANGE))
  let upper = upper.unwrap_or(FixedArray::make(c, 1.0 + REALLOCATION_RANGE))
  check_reallocation(c, lower, upper, budget, steps)
  guard n > 0 else { raise NoDraws }
  let read = self.read()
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
    let curves = self
      .paths(i)
      .map(path => Curves::new(self, path, read, inside))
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
  let at_multiplier = (climb : Climb, m : Double) => {
    let values = FixedArray::make(n, 0.0)
    climb.each_draw([m], (d, curve) => values[d] = curve[0])
    values
  }
  let before = climbs.mapi((i, climb) => {
    match (inside, climb) {
      (None, _) => FixedArray::makei(n, d => read[d].channel_total(i))
      (_, Some(climb)) => at_multiplier(climb, 1.0)
      (_, None) => FixedArray::make(n, 0.0)
    }
  })
  let after = climbs.mapi((i, climb) => {
    guard climb is Some(climb) else { return before[i] }
    at_multiplier(climb, (climb.multiplier)(taken[i]))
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
    boundary,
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
