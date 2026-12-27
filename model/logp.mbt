///|
let log_ec_range : Double = @num.log(EC_HI - EC_LO)

///|
let log_sigma_sd : Double = @num.log(SIGMA_SD)

///|
/// The likelihood's pull on each coordinate of the channels and of `b`, which
/// `prior_terms` turns into the gradient: `gain (r . q)` for the effect and so
/// for `alpha`, `ec` and the slope, `base^T r` for `b`.
priv struct Pulls {
  effect : FixedArray[Double]
  alpha : FixedArray[Double]
  ec : FixedArray[Double]
  slope : FixedArray[Double]
  base : FixedArray[Double]
}

///|
fn Pulls::new(spec : ModelSpec) -> Pulls {
  let c = spec.n_channels()
  {
    effect: FixedArray::make(c, 0.0),
    alpha: FixedArray::make(c, 0.0),
    ec: FixedArray::make(c, 0.0),
    slope: FixedArray::make(spec.n_rf(), 0.0),
    base: FixedArray::make(spec.n_base(), 0.0),
  }
}

///|
/// The arrays `logp_and_grad` works in, allocated once per model so that a
/// call allocates nothing: one series per channel (`dq_dslope` per
/// reach-and-frequency channel), and `a`, `da`, `ds` as scratch as long as `media`.
struct Workspace {
  mean : FixedArray[Double]
  r : FixedArray[Double]
  a : FixedArray[Double]
  da : FixedArray[Double]
  ds : FixedArray[Double]
  q : Array[FixedArray[Double]]
  dq_dalpha : Array[FixedArray[Double]]
  dq_dec : Array[FixedArray[Double]]
  dq_dslope : Array[FixedArray[Double]]
  pulls : Pulls
}

///|
/// The workspace of `data`, zeroed.
pub fn Workspace::new(data : ModelData) -> Workspace {
  let t = data.n_times()
  let series = () => FixedArray::make(t, 0.0)
  let scratch = () => FixedArray::make(data.spec.history + t, 0.0)
  let per_channel = () => Array::makei(data.n_channels(), _ => series())
  {
    mean: series(),
    r: series(),
    a: scratch(),
    da: scratch(),
    ds: scratch(),
    q: per_channel(),
    dq_dalpha: per_channel(),
    dq_dec: per_channel(),
    dq_dslope: Array::makei(data.spec.n_rf(), _ => series()),
    pulls: Pulls::new(data.spec),
  }
}

///|
/// `log(sigmoid(v))` as NumPy's `-logaddexp(0, -v)` computes it.
fn log_sigmoid(v : Double) -> Double {
  if v < 0.0 {
    v - @num.log1p(@num.exp(v))
  } else {
    -@num.log1p(@num.exp(-v))
  }
}

///|
/// The shape of a channel on its scaled series `x` (MODEL.md "Media transforms")
/// into `h`, with its derivatives by `alpha`, `ec` (0 when `linear`) and, when
/// `frequency` is not empty, the slope; `a`, `da`, `ds` are as long as `x`.
fn shape(
  x : FixedArray[Double],
  frequency : FixedArray[Double],
  log_frequency : FixedArray[Double],
  alpha : Double,
  ec : Double,
  slope : Double,
  linear : Bool,
  max_lag : Int32,
  a : FixedArray[Double],
  da : FixedArray[Double],
  ds : FixedArray[Double],
  h : FixedArray[Double],
  dh_alpha : FixedArray[Double],
  dh_ec : FixedArray[Double],
  dh_slope : FixedArray[Double],
) -> Unit {
  if frequency.length() > 0 {
    let log_ec = @num.log(ec)
    let dg_dec = -slope / ec
    @transform.frequency_hill(frequency, log_frequency, ec, slope, ds)
    for s in 0..<x.length() {
      let g = ds[s]
      let curve = g * (1.0 - g)
      a[s] = x[s] * g
      da[s] = x[s] * (dg_dec * curve)
      ds[s] = x[s] * (curve * (log_frequency[s] - log_ec))
    }
    @transform.adstock_with_dalpha(a, alpha, max_lag, h, dh_alpha)
    @transform.adstock(da, alpha, max_lag, dh_ec)
    @transform.adstock(ds, alpha, max_lag, dh_slope)
  } else {
    @transform.adstock_with_dalpha(x, alpha, max_lag, h, dh_alpha)
    if linear {
      dh_ec.fill(0.0)
      return
    }
    for s in 0..<h.length() {
      let carried = h[s]
      let den = carried + ec
      h[s] = carried / den
      dh_alpha[s] = ec / (den * den) * dh_alpha[s]
      dh_ec[s] = -carried / (den * den)
    }
  }
}

///|
/// The log posterior density at `theta`, unconstrained, with every constant, and
/// its gradient into `grad` (MODEL.md "Log density and gradient"); `work` was
/// made for `data`. Allocates nothing.
pub fn logp_and_grad(
  theta : FixedArray[Double],
  data : ModelData,
  work : Workspace,
  grad : FixedArray[Double],
) -> Double {
  let spec = data.spec
  let c = spec.n_channels()
  let k = spec.n_base()
  let t = data.n_times()
  let first_b = spec.first_b()
  let sigma = @num.exp(theta[spec.first_sigma()])
  let variance = sigma * sigma
  let mean = work.mean
  mean.fill(0.0)
  for j in 0..<k {
    let column = data.base[j]
    let b = theta[first_b + j]
    for s in 0..<t {
      mean[s] += b * column[s]
    }
  }
  for i in 0..<c {
    let alpha = @num.sigmoid(theta[c + i])
    let ec = channel_ec(spec, i, theta)
    let gain = channel_effect(spec, i, theta[i]) *
      spec.effect_scale[i] /
      spec.y_std
    let q = work.q[i]
    let dq_dalpha = work.dq_dalpha[i]
    let dq_dec = work.dq_dec[i]
    let j = spec.slope_index[i]
    let rf = spec.is_rf[i]
    let slope = if rf { @num.exp(theta[spec.slope_at(i)]) } else { 1.0 }
    let dq_dslope = if rf { work.dq_dslope[j] } else { work.ds }
    shape(
      data.media[i],
      data.frequency[i],
      data.log_frequency[i],
      alpha,
      ec,
      slope,
      spec.is_linear[i],
      spec.max_lag,
      work.a,
      work.da,
      work.ds,
      q,
      dq_dalpha,
      dq_dec,
      dq_dslope,
    )
    let mut total = 0.0
    let mut total_dalpha = 0.0
    let mut total_dec = 0.0
    for s in 0..<t {
      total += q[s]
      total_dalpha += dq_dalpha[s]
      total_dec += dq_dec[s]
    }
    if rf {
      let mut total_dslope = 0.0
      for s in 0..<t {
        total_dslope += dq_dslope[s]
      }
      for s in 0..<t {
        dq_dslope[s] = dq_dslope[s] / total -
          q[s] * total_dslope / (total * total)
      }
    }
    for s in 0..<t {
      let h = q[s]
      q[s] = h / total
      dq_dalpha[s] = dq_dalpha[s] / total - h * total_dalpha / (total * total)
      dq_dec[s] = dq_dec[s] / total - h * total_dec / (total * total)
      mean[s] += gain * q[s]
    }
  }
  let r = work.r
  let mut ss = 0.0
  for s in 0..<t {
    let resid = if data.recorded[s] { data.y[s] - mean[s] } else { 0.0 }
    ss += resid * resid
    r[s] = resid / variance
  }
  let pulls = work.pulls
  for i in 0..<c {
    let gain = channel_effect(spec, i, theta[i]) *
      spec.effect_scale[i] /
      spec.y_std
    pulls.effect[i] = gain * @num.dot(r, work.q[i])
    pulls.alpha[i] = gain * @num.dot(r, work.dq_dalpha[i])
    pulls.ec[i] = gain * @num.dot(r, work.dq_dec[i])
    if spec.is_rf[i] {
      let j = spec.slope_index[i]
      pulls.slope[j] = gain * @num.dot(r, work.dq_dslope[j])
    }
  }
  for j in 0..<k {
    pulls.base[j] = @num.dot(data.base[j], r)
  }
  let lp = prior_terms(theta, spec, pulls, grad)
  add_sigma_terms(
    lp,
    theta,
    spec.first_sigma(),
    ss,
    data.n_recorded.to_double(),
    grad,
  )
}

///|
/// `lp` plus the log prior of the `sigma` whose logarithm is `theta[at]` and the
/// log likelihood of the `n` values it covers, `ss` the sum of their squared
/// residuals; the gradient goes to `grad[at]`.
fn add_sigma_terms(
  lp : Double,
  theta : FixedArray[Double],
  at : Int32,
  ss : Double,
  n : Double,
  grad : FixedArray[Double],
) -> Double {
  let log_sigma = theta[at]
  let sigma = @num.exp(log_sigma)
  let variance = sigma * sigma
  let log_prior = @num.LOG_2 -
    0.5 * variance / (SIGMA_SD * SIGMA_SD) -
    log_sigma_sd -
    @num.LOG_SQRT_2PI +
    log_sigma
  let log_likelihood = -0.5 * ss / variance -
    n * log_sigma -
    n * @num.LOG_SQRT_2PI
  grad[at] = -n + ss / variance - variance / (SIGMA_SD * SIGMA_SD) + 1.0
  lp + log_prior + log_likelihood
}

///|
/// The log density of the priors of the channels, of the groups and of `b`,
/// with their gradient into `grad`, given the likelihood's pull on each
/// (MODEL.md "Log density and gradient"; a geo model's pulls in "Geography").
fn prior_terms(
  theta : FixedArray[Double],
  spec : ModelSpec,
  pulls : Pulls,
  grad : FixedArray[Double],
) -> Double {
  let c = spec.n_channels()
  let k = spec.n_base()
  let first_b = spec.first_b()
  let mut lp = 0.0
  for i in 0..<c {
    let effect_raw = theta[i]
    let logit_alpha = theta[c + i]
    let effect = channel_effect(spec, i, effect_raw)
    let alpha = @num.sigmoid(logit_alpha)
    let pull = pulls.effect[i]
    if spec.is_share[i] {
      let share_a = spec.share_a[i]
      let share_b = spec.share_b[i]
      lp += share_a * log_sigmoid(effect_raw) +
        share_b * log_sigmoid(-effect_raw) -
        spec.share_log_beta[i]
      grad[i] = pull * (1.0 - effect) + share_a - (share_a + share_b) * effect
    } else {
      let roi_mu = spec.roi_mu[i]
      let roi_sd = spec.roi_sd[i]
      if spec.pool_of[i] >= 0 {
        grad[i] = pull
      } else {
        let z_roi = (effect_raw - roi_mu) / roi_sd
        lp += -0.5 * z_roi * z_roi - spec.log_roi_sd[i] - @num.LOG_SQRT_2PI
        grad[i] = pull - (effect_raw - roi_mu) / (roi_sd * roi_sd)
      }
    }
    let alpha_a = spec.alpha_a[i]
    let alpha_b = spec.alpha_b[i]
    lp += alpha_a * log_sigmoid(logit_alpha) +
      alpha_b * log_sigmoid(-logit_alpha) -
      spec.alpha_log_beta[i]
    grad[c + i] = pulls.alpha[i] * alpha * (1.0 - alpha) +
      (alpha_a - (alpha_a + alpha_b) * alpha)
    if spec.is_linear[i] {
      continue
    }
    let ec_at = spec.ec_at(i)
    let ec_raw = theta[ec_at]
    let ec = channel_ec(spec, i, theta)
    let ec_mu = spec.ec_mu[i]
    let ec_sd = spec.ec_sd[i]
    let pull_ec = pulls.ec[i]
    if spec.is_rf[i] {
      let slope_at = spec.slope_at(i)
      let log_slope = theta[slope_at]
      let slope_mu = spec.slope_mu[i]
      let slope_sd = spec.slope_sd[i]
      let z_ec = (ec_raw - ec_mu) / ec_sd
      let z_slope = (log_slope - slope_mu) / slope_sd
      lp += -0.5 * z_ec * z_ec - spec.log_ec_sd[i] - @num.LOG_SQRT_2PI
      lp += -0.5 * z_slope * z_slope - spec.log_slope_sd[i] - @num.LOG_SQRT_2PI
      grad[ec_at] = pull_ec * (ec - RF_EC_SHIFT) -
        (ec_raw - ec_mu) / (ec_sd * ec_sd)
      grad[slope_at] = pulls.slope[spec.slope_index[i]] * @num.exp(log_slope) -
        (log_slope - slope_mu) / (slope_sd * slope_sd)
    } else {
      let ec_frac = @num.sigmoid(ec_raw)
      let z_ec = (ec - ec_mu) / ec_sd
      lp += -0.5 * z_ec * z_ec -
        spec.log_ec_sd[i] -
        @num.LOG_SQRT_2PI -
        spec.ec_log_norm[i] +
        log_ec_range +
        log_sigmoid(ec_raw) +
        log_sigmoid(-ec_raw)
      grad[ec_at] = (pull_ec - (ec - ec_mu) / (ec_sd * ec_sd)) *
        ((EC_HI - EC_LO) * ec_frac * (1.0 - ec_frac)) +
        (1.0 - 2.0 * ec_frac)
    }
  }
  // The joint prior of the log ROIs of each group (MODEL.md "Groups of media").
  for g in 0..<spec.pools.length() {
    let members = spec.pools[g]
    let mut sum_z = 0.0
    let mut sum_zz = 0.0
    for m in 0..<members.length() {
      let i = members[m]
      let z = (theta[i] - spec.roi_mu[i]) / spec.roi_sd[i]
      sum_z += z
      sum_zz += z * z
    }
    let shrink = spec.pool_shrink[g]
    let scale = 1.0 / (1.0 - spec.group_rho)
    lp += -0.5 * (sum_zz - shrink * sum_z * sum_z) * scale +
      spec.pool_log_norm[g]
    for m in 0..<members.length() {
      let i = members[m]
      let z = (theta[i] - spec.roi_mu[i]) / spec.roi_sd[i]
      grad[i] -= (z - shrink * sum_z) * scale / spec.roi_sd[i]
    }
  }
  for j in 0..<k {
    let b = theta[first_b + j]
    let sd = spec.coef_sd[j]
    let z = b / sd
    lp += -0.5 * z * z - spec.log_coef_sd[j] - @num.LOG_SQRT_2PI
    grad[first_b + j] = pulls.base[j] - b / (sd * sd)
  }
  lp
}
