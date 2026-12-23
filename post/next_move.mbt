///|
/// The KPIs simulated per plan in a next move (MODEL.md "Next move").
pub const NEXT_MOVE_REPLICATIONS : Int32 = 30

///|
/// How much the interval of each channel's effect would narrow if a plan's periods were observed
/// (MODEL.md "Next move"): per channel the ratio of the widths on the log scale after to before
/// (NaN when the width before is 0), in a full funnel of the total effect and of its direct part
/// (empty without mediators), and the median effective number of draws.
pub struct NextMove {
  ratio : FixedArray[Double]
  direct_ratio : FixedArray[Double]
  effective_draws : Double
  draws : Int32
}

///|
/// The quantile `p` of the ascending `x` whose cumulative weights at their
/// midpoints are `c` (MODEL.md "Next move").
fn weighted_quantile(
  x : FixedArray[Double],
  c : FixedArray[Double],
  p : Double,
) -> Double {
  if p <= c[0] {
    return x[0]
  }
  for j in 1..<x.length() {
    if c[j] >= p {
      return x[j - 1] + (x[j] - x[j - 1]) * (p - c[j - 1]) / (c[j] - c[j - 1])
    }
  }
  x[x.length() - 1]
}

///|
/// The ascending order of `values`, ties in the order of their indices.
fn ascending(values : FixedArray[Double]) -> FixedArray[Int32] {
  let order = Array::makei(values.length(), i => i)
  order.sort_by((a, b) => {
    let by_value = values[a].compare(values[b])
    if by_value != 0 {
      by_value
    } else {
      a.compare(b)
    }
  })
  FixedArray::from_array(order)
}

///|
/// q(HIGH_QUANTILE) - q(LOW_QUANTILE) of `log_values` under `weights`, both read in `order`, the
/// ascending order of the values (MODEL.md "Next move").
fn weighted_log_width(
  log_values : FixedArray[Double],
  weights : FixedArray[Double],
  order : FixedArray[Int32],
) -> Double {
  let n = order.length()
  let mut total = 0.0
  for i in order {
    total += weights[i]
  }
  let x = FixedArray::make(n, 0.0)
  let c = FixedArray::make(n, 0.0)
  let mut run = 0.0
  for s, i in order {
    let w = weights[i] / total
    run += w
    x[s] = log_values[i]
    c[s] = run - 0.5 * w
  }
  weighted_quantile(x, c, HIGH_QUANTILE) - weighted_quantile(x, c, LOW_QUANTILE)
}

///|
/// One draw of a run over a plan (MODEL.md "Next move"): the KPI expected without what the plan's
/// mediators bring, its noise, and the mediators of a full funnel.
priv struct MoveDraw {
  rest : FixedArray[Double]
  noise : Double
  mediators : Array[MoveMediator]
}

///|
/// A mediator of a `MoveDraw` in its own units: its expected values and noise by its own model, and
/// how it goes on to the KPI, what one unit is `worth` and the `alpha` of its adstock.
priv struct MoveMediator {
  expected : FixedArray[Double]
  noise : Double
  worth : Double
  alpha : Double
}

///|
fn MoveDraw::new(
  funnel : Funnel,
  draw : FunnelDraw,
  d : Int32,
  later : Array[Later],
) -> MoveDraw raise @model.ParamsError {
  let outcome = draw.parts[0]
  let { baseline: rest, contributions, } = outcome.later_parts(later[0])
  let horizon = rest.length()
  let mediators = []
  for j, mediator in funnel.mediators {
    let own = funnel.sources[j].draw(mediator.draws[d])
    let (expected, _) = own.later_mediator(later[1 + j])
    let i = funnel.n_channels() + j
    mediators.push({
      expected,
      noise: own.noise[0],
      worth: outcome.worth(i)[0],
      alpha: outcome.alpha[i],
    })
    // What the mediator of the data's last periods still brings in the plan's.
    let left = FixedArray::make(horizon, 0.0)
    let nothing = FixedArray::make(horizon, 0.0)
    outcome.carry(i, joined(outcome.incoming(i), nothing), left)
    contributions.push(left)
  }
  for series in contributions {
    for h, x in series {
      rest[h] += x
    }
  }
  { rest, noise: outcome.noise[0], mediators, }
}

///|
/// The KPI this draw expects over the plan when the mediators are `simulated`,
/// in `out` unless there are none.
fn MoveDraw::expected(
  self : MoveDraw,
  simulated : Array[FixedArray[Double]],
  max_lag : Int32,
  brought : FixedArray[Double],
  out : FixedArray[Double],
) -> FixedArray[Double] {
  if simulated.is_empty() {
    return self.rest
  }
  self.rest.blit_to(out, len=out.length())
  for j, series in simulated {
    let { alpha, worth, .. } = self.mediators[j]
    @transform.adstock(series, alpha, max_lag, brought)
    for h, x in brought {
      out[h] += worth * x
    }
  }
  out
}

///|
/// The normal log density of `y` around `mean`, without its constant.
fn log_likelihood(
  y : FixedArray[Double],
  mean : FixedArray[Double],
  noise : Double,
) -> Double {
  let mut ss = 0.0
  for h, value in y {
    let z = (value - mean[h]) / noise
    ss += z * z
  }
  -0.5 * ss - y.length().to_double() * @num.log(noise)
}

///|
/// The logs of an effect of each channel, channel by draw, in the order of their
/// values, with the width of each channel's interval before the plan.
priv struct MoveEffect {
  logs : Array[FixedArray[Double]]
  orders : Array[FixedArray[Int32]]
  before : Array[Double]
  sums : FixedArray[Double]
}

///|
fn MoveEffect::new(logs : Array[FixedArray[Double]]) -> MoveEffect {
  let orders = logs.map(ascending)
  let before = logs.mapi((i, x) => {
    let equal = FixedArray::make(x.length(), 1.0 / x.length().to_double())
    weighted_log_width(x, equal, orders[i])
  })
  { logs, orders, before, sums: FixedArray::make(logs.length(), 0.0), }
}

///|
/// Adds the ratio of each channel's width under `weights` to the width before.
fn MoveEffect::add(self : MoveEffect, weights : FixedArray[Double]) -> Unit {
  for i, x in self.logs {
    self.sums[i] += if self.before[i] > 0.0 {
      weighted_log_width(x, weights, self.orders[i]) / self.before[i]
    } else {
      @double.not_a_number
    }
  }
}

///|
/// The `NextMove` of a plan given as for `forecast`, from the unconstrained `draws` of a model of
/// `data`, never of geos (MODEL.md "Next move", "Next move of a full funnel"); `seed` drives the
/// `replications` KPIs, and `mediators`, simulated for it.
pub fn next_move(
  draws : Array[FixedArray[Double]],
  data : @model.ModelData,
  future_base : Array[FixedArray[Double]],
  media : Array[FixedArray[Double]],
  frequency~ : Array[FixedArray[Double]] = [],
  seed~ : UInt64,
  replications~ : Int32 = NEXT_MOVE_REPLICATIONS,
  mediators~ : Array[Mediator] = [],
) -> NextMove raise {
  let funnel = Funnel::new(draws, National(data), mediators)
  let later = funnel.planned(future_base, media, frequency)
  let horizon = later[0].horizon
  let n = draws.length()
  guard n > 0 else { raise NoDraws }
  guard replications >= 1 else { raise Replications(replications~) }
  let c = funnel.n_channels()
  let j_all = mediators.length()
  let logs = () => Array::makei(c, _ => FixedArray::make(n, 0.0))
  let log_totals = logs()
  let log_direct = if j_all > 0 { logs() } else { [] }
  let read = []
  for d in 0..<n {
    let draw = funnel.draw(d)
    for i in 0..<c {
      log_totals[i][d] = @num.log(draw.channel_total(i))
    }
    for i, x in log_direct {
      x[d] = @num.log(draw.parts[0].channel_total(i))
    }
    read.push(MoveDraw::new(funnel, draw, d, later))
  }
  let total = MoveEffect::new(log_totals)
  let direct = MoveEffect::new(log_direct)
  let rng = @num.Rng::new(seed, chain=0)
  let ess = FixedArray::make(replications, 0.0)
  let log_lik = FixedArray::make(n, 0.0)
  let weights = FixedArray::make(n, 0.0)
  let scratch = FixedArray::make(horizon, 0.0)
  let brought = FixedArray::make(horizon, 0.0)
  let max_lag = data.spec.max_lag
  let y = FixedArray::make(horizon, 0.0)
  let simulated = Array::makei(j_all, _ => FixedArray::make(horizon, 0.0))
  let simulate = (
    mean : FixedArray[Double],
    noise : Double,
    out : FixedArray[Double],
  ) => {
    for h in 0..<horizon {
      out[h] = mean[h] + noise * rng.normal()
    }
  }
  let cap_scale = n.to_double().sqrt()
  for r in 0..<replications {
    let pick = (rng.uniform() * n.to_double()).to_int()
    let k = if pick < n { pick } else { n - 1 }
    for j, mediator in read[k].mediators {
      simulate(mediator.expected, mediator.noise, simulated[j])
    }
    simulate(
      read[k].expected(simulated, max_lag, brought, scratch),
      read[k].noise,
      y,
    )
    for d, draw in read {
      let expected = draw.expected(simulated, max_lag, brought, scratch)
      let mut sum = log_likelihood(y, expected, draw.noise)
      for j, mediator in draw.mediators {
        sum += log_likelihood(simulated[j], mediator.expected, mediator.noise)
      }
      log_lik[d] = sum
    }
    ess[r] = capped_weights(log_lik, cap_scale, weights)
    total.add(weights)
    direct.add(weights)
  }
  let mean = (sum : Double) => sum / replications.to_double()
  {
    ratio: total.sums.map(mean),
    direct_ratio: direct.sums.map(mean),
    effective_draws: @num.median(ess),
    draws: n,
  }
}

///|
/// The weights of the draws from their log likelihoods, none above `cap_scale` times their mean,
/// into `weights`; returns the effective number of draws (MODEL.md "Next move").
fn capped_weights(
  log_lik : FixedArray[Double],
  cap_scale : Double,
  weights : FixedArray[Double],
) -> Double {
  let mut top = log_lik[0]
  for value in log_lik {
    if value > top {
      top = value
    }
  }
  for d, value in log_lik {
    weights[d] = @num.exp(value - top)
  }
  let cap = @num.sum(weights) / weights.length().to_double() * cap_scale
  for d in 0..<weights.length() {
    if weights[d] > cap {
      weights[d] = cap
    }
  }
  let total = @num.sum(weights)
  let mut squares = 0.0
  for w in weights {
    squares += w * w
  }
  total * total / squares
}
