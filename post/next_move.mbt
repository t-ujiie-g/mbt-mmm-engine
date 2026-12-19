///|
/// The KPIs simulated per plan in a next move (MODEL.md "Next move").
pub const NEXT_MOVE_REPLICATIONS : Int32 = 30

///|
/// The quantiles whose distance on the log scale is the width of an interval
/// in a next move.
const NEXT_MOVE_LOW : Double = 0.05

///|
const NEXT_MOVE_HIGH : Double = 0.95

///|
/// How much the interval of each channel's effect would narrow if a plan's
/// periods were observed (MODEL.md "Next move"): per channel the ratio of
/// the width of the interval after to before, on the log scale (NaN when the
/// width before is 0); the median over the replications of the effective
/// number of draws; and the number of draws.
pub struct NextMove {
  ratio : FixedArray[Double]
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
/// q(0.95) - q(0.05) of `log_values` under `weights`, both read in `order`,
/// the ascending order of the values (MODEL.md "Next move").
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
  weighted_quantile(x, c, NEXT_MOVE_HIGH) -
  weighted_quantile(x, c, NEXT_MOVE_LOW)
}

///|
/// How much the interval of each channel's effect would narrow if the
/// periods of a plan were observed, from the unconstrained `draws` of a model
/// of `data` (MODEL.md "Next move"). The plan is given as for `forecast`;
/// `seed` drives the KPIs simulated for it, `replications` of them. Raises on
/// what `forecast` refuses, on no draw and on fewer than one replication.
pub fn next_move(
  draws : Array[FixedArray[Double]],
  data : @model.ModelData,
  future_base : Array[FixedArray[Double]],
  media : Array[FixedArray[Double]],
  frequency~ : Array[FixedArray[Double]] = [],
  seed~ : UInt64,
  replications~ : Int32 = NEXT_MOVE_REPLICATIONS,
) -> NextMove raise {
  let horizon = check_plan(data, future_base, media, frequency)
  let n = draws.length()
  guard n > 0 else { raise NoDraws }
  guard replications >= 1 else { raise Replications(replications~) }
  let c = data.n_channels()
  let t = data.n_times()
  let scaled = Array::makei(c, i => {
    FixedArray::makei(horizon, h => media[i][h] / data.media_median[i])
  })
  let means = Array::makei(n, _ => FixedArray::make(horizon, 0.0))
  let noise = FixedArray::make(n, 0.0)
  let log_totals = Array::makei(c, _ => FixedArray::make(n, 0.0))
  for d, theta in draws {
    let params = @model.constrain(theta, data)
    let channels = Array::makei(horizon, _ => FixedArray::make(c, 0.0))
    for i in 0..<c {
      let frequency_i = if data.is_rf[i] { frequency[i] } else { [] }
      let shape = extended_shape(params, data, i, scaled[i], frequency_i)
      let past = @num.sum(FixedArray::makei(t, s => shape[s]))
      let total = channel_total(params, data, i)
      log_totals[i][d] = @num.log(total)
      for h in 0..<horizon {
        channels[h][i] = total * shape[t + h] / past
      }
    }
    for h in 0..<horizon {
      let mut fit = 0.0
      for j, column in future_base {
        fit += column[h] * params.b[j]
      }
      means[d][h] = fit * data.y_std + data.y_mean + @num.sum(channels[h])
    }
    noise[d] = params.sigma * data.y_std
  }
  let orders = log_totals.map(ascending)
  let equal = FixedArray::make(n, 1.0 / n.to_double())
  let before = FixedArray::makei(c, i => {
    weighted_log_width(log_totals[i], equal, orders[i])
  })
  let rng = @num.Rng::new(seed, chain=0)
  let sums = FixedArray::make(c, 0.0)
  let ess = FixedArray::make(replications, 0.0)
  let log_lik = FixedArray::make(n, 0.0)
  let weights = FixedArray::make(n, 0.0)
  let y = FixedArray::make(horizon, 0.0)
  let cap_scale = n.to_double().sqrt()
  for r in 0..<replications {
    let pick = (rng.uniform() * n.to_double()).to_int()
    let k = if pick < n { pick } else { n - 1 }
    for h in 0..<horizon {
      y[h] = means[k][h] + noise[k] * rng.normal()
    }
    for d in 0..<n {
      let mut ss = 0.0
      for h in 0..<horizon {
        let z = (y[h] - means[d][h]) / noise[d]
        ss += z * z
      }
      log_lik[d] = -0.5 * ss - horizon.to_double() * @num.log(noise[d])
    }
    let mut top = log_lik[0]
    for value in log_lik {
      if value > top {
        top = value
      }
    }
    for d in 0..<n {
      weights[d] = @num.exp(log_lik[d] - top)
    }
    let cap = @num.sum(weights) / n.to_double() * cap_scale
    for d in 0..<n {
      if weights[d] > cap {
        weights[d] = cap
      }
    }
    let total = @num.sum(weights)
    let mut squares = 0.0
    for w in weights {
      squares += w * w
    }
    ess[r] = total * total / squares
    for i in 0..<c {
      sums[i] += if before[i] > 0.0 {
        weighted_log_width(log_totals[i], weights, orders[i]) / before[i]
      } else {
        0.0 / 0.0
      }
    }
  }
  {
    ratio: FixedArray::makei(c, i => sums[i] / replications.to_double()),
    effective_draws: @num.median(ess),
    draws: n,
  }
}
