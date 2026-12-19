///|
let log_2pi : Double = 1.8378770664093453

///|
let log_ec_range : Double = @num.log(EC_HI - EC_LO)

///|
let log_sigma_sd : Double = @num.log(SIGMA_SD)

///|
let log_2 : Double = @num.log(2.0)

///|
/// The arrays `logp_and_grad` works in, allocated once per model so that a
/// call allocates nothing. `q`, `dq_dalpha` and `dq_dec` hold one series per
/// channel and `dq_dslope` one per reach-and-frequency channel; `a`, `da` and
/// `ds` are scratch of one series.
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
}

///|
/// The workspace of `data`, zeroed.
pub fn Workspace::new(data : ModelData) -> Workspace {
  let t = data.n_times()
  let series = () => FixedArray::make(t, 0.0)
  let per_channel = () => Array::makei(data.n_channels(), _ => series())
  {
    mean: series(),
    r: series(),
    a: series(),
    da: series(),
    ds: series(),
    q: per_channel(),
    dq_dalpha: per_channel(),
    dq_dec: per_channel(),
    dq_dslope: Array::makei(data.n_rf(), _ => series()),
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
/// The log posterior density at `theta` on the unconstrained scale, with every
/// constant, and its gradient written into `grad` (MODEL.md "Log density and
/// gradient"). `theta` and `grad` have `data.n_params()` values and `work`
/// was made for `data`; nothing is allocated.
pub fn logp_and_grad(
  theta : FixedArray[Double],
  data : ModelData,
  work : Workspace,
  grad : FixedArray[Double],
) -> Double {
  let c = data.n_channels()
  let k = data.n_base()
  let t = data.n_times()
  let first_b = 3 * c + data.n_rf()
  let log_sigma = theta[first_b + k]
  let sigma = @num.exp(log_sigma)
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
    let ec = channel_ec(data, i, theta[2 * c + i])
    let gain = channel_effect(data, i, theta[i]) *
      data.effect_scale[i] /
      data.y_std
    let a = work.a
    let da = work.da
    let q = work.q[i]
    let dq_dalpha = work.dq_dalpha[i]
    let dq_dec = work.dq_dec[i]
    let mut total = 0.0
    let mut total_dalpha = 0.0
    let mut total_dec = 0.0
    if data.is_rf[i] {
      let j = data.slope_index[i]
      let slope = @num.exp(theta[3 * c + j])
      let reach = data.media[i]
      let log_f = data.log_frequency[i]
      let log_ec = @num.log(ec)
      let dg_dec = -slope / ec
      let ds = work.ds
      let dq_dslope = work.dq_dslope[j]
      @transform.frequency_hill(data.frequency[i], log_f, ec, slope, ds)
      for s in 0..<t {
        let g = ds[s]
        let curve = g * (1.0 - g)
        a[s] = reach[s] * g
        da[s] = reach[s] * (dg_dec * curve)
        ds[s] = reach[s] * (curve * (log_f[s] - log_ec))
      }
      @transform.adstock_with_dalpha(a, alpha, data.max_lag, q, dq_dalpha)
      @transform.adstock(da, alpha, data.max_lag, dq_dec)
      @transform.adstock(ds, alpha, data.max_lag, dq_dslope)
      let mut total_dslope = 0.0
      for s in 0..<t {
        total += q[s]
        total_dalpha += dq_dalpha[s]
        total_dec += dq_dec[s]
        total_dslope += dq_dslope[s]
      }
      for s in 0..<t {
        dq_dslope[s] = dq_dslope[s] / total -
          q[s] * total_dslope / (total * total)
      }
    } else {
      @transform.adstock_with_dalpha(data.media[i], alpha, data.max_lag, a, da)
      for s in 0..<t {
        let den = a[s] + ec
        let h = a[s] / den
        let dh_dalpha = ec / (den * den) * da[s]
        let dh_dec = -a[s] / (den * den)
        q[s] = h
        dq_dalpha[s] = dh_dalpha
        dq_dec[s] = dh_dec
        total += h
        total_dalpha += dh_dalpha
        total_dec += dh_dec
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
    let resid = data.y[s] - mean[s]
    ss += resid * resid
    r[s] = resid / variance
  }
  let mut lp = 0.0
  for i in 0..<c {
    let effect_raw = theta[i]
    let logit_alpha = theta[c + i]
    let ec_raw = theta[2 * c + i]
    let effect = channel_effect(data, i, effect_raw)
    let alpha = @num.sigmoid(logit_alpha)
    let ec = channel_ec(data, i, ec_raw)
    let gain = effect * data.effect_scale[i] / data.y_std
    let pull = gain * @num.dot(r, work.q[i])
    if data.is_share[i] {
      let share_a = data.share_a[i]
      let share_b = data.share_b[i]
      lp += share_a * log_sigmoid(effect_raw) +
        share_b * log_sigmoid(-effect_raw) -
        data.share_log_beta[i]
      grad[i] = pull * (1.0 - effect) + share_a - (share_a + share_b) * effect
    } else {
      let roi_mu = data.roi_mu[i]
      let roi_sd = data.roi_sd[i]
      if data.pool_of[i] >= 0 {
        grad[i] = pull
      } else {
        let z_roi = (effect_raw - roi_mu) / roi_sd
        lp += -0.5 * z_roi * z_roi - data.log_roi_sd[i] - 0.5 * log_2pi
        grad[i] = pull - (effect_raw - roi_mu) / (roi_sd * roi_sd)
      }
    }
    let alpha_a = data.alpha_a[i]
    let alpha_b = data.alpha_b[i]
    lp += alpha_a * log_sigmoid(logit_alpha) +
      alpha_b * log_sigmoid(-logit_alpha) -
      data.alpha_log_beta[i]
    grad[c + i] = gain * @num.dot(r, work.dq_dalpha[i]) * alpha * (1.0 - alpha) +
      (alpha_a - (alpha_a + alpha_b) * alpha)
    let ec_mu = data.ec_mu[i]
    let ec_sd = data.ec_sd[i]
    let pull_ec = gain * @num.dot(r, work.dq_dec[i])
    if data.is_rf[i] {
      let j = data.slope_index[i]
      let log_slope = theta[3 * c + j]
      let slope_mu = data.slope_mu[i]
      let slope_sd = data.slope_sd[i]
      let z_ec = (ec_raw - ec_mu) / ec_sd
      let z_slope = (log_slope - slope_mu) / slope_sd
      lp += -0.5 * z_ec * z_ec - data.log_ec_sd[i] - 0.5 * log_2pi
      lp += -0.5 * z_slope * z_slope - data.log_slope_sd[i] - 0.5 * log_2pi
      grad[2 * c + i] = pull_ec * (ec - RF_EC_SHIFT) -
        (ec_raw - ec_mu) / (ec_sd * ec_sd)
      grad[3 * c + j] = gain *
        @num.dot(r, work.dq_dslope[j]) *
        @num.exp(log_slope) -
        (log_slope - slope_mu) / (slope_sd * slope_sd)
    } else {
      let ec_frac = @num.sigmoid(ec_raw)
      let z_ec = (ec - ec_mu) / ec_sd
      lp += -0.5 * z_ec * z_ec -
        data.log_ec_sd[i] -
        0.5 * log_2pi -
        data.ec_log_norm[i] +
        log_ec_range +
        log_sigmoid(ec_raw) +
        log_sigmoid(-ec_raw)
      grad[2 * c + i] = (pull_ec - (ec - ec_mu) / (ec_sd * ec_sd)) *
        ((EC_HI - EC_LO) * ec_frac * (1.0 - ec_frac)) +
        (1.0 - 2.0 * ec_frac)
    }
  }
  // The joint prior of the log ROIs of each group (MODEL.md "Groups of media").
  for g in 0..<data.pools.length() {
    let members = data.pools[g]
    let mut sum_z = 0.0
    let mut sum_zz = 0.0
    for m in 0..<members.length() {
      let i = members[m]
      let z = (theta[i] - data.roi_mu[i]) / data.roi_sd[i]
      sum_z += z
      sum_zz += z * z
    }
    let shrink = data.pool_shrink[g]
    let scale = 1.0 / (1.0 - data.group_rho)
    lp += -0.5 * (sum_zz - shrink * sum_z * sum_z) * scale +
      data.pool_log_norm[g]
    for m in 0..<members.length() {
      let i = members[m]
      let z = (theta[i] - data.roi_mu[i]) / data.roi_sd[i]
      grad[i] -= (z - shrink * sum_z) * scale / data.roi_sd[i]
    }
  }
  for j in 0..<k {
    let b = theta[first_b + j]
    let sd = data.coef_sd[j]
    let z = b / sd
    lp += -0.5 * z * z - data.log_coef_sd[j] - 0.5 * log_2pi
    grad[first_b + j] = @num.dot(data.base[j], r) - b / (sd * sd)
  }
  let n = t.to_double()
  lp += log_2 -
    0.5 * variance / (SIGMA_SD * SIGMA_SD) -
    log_sigma_sd -
    0.5 * log_2pi +
    log_sigma
  lp += -0.5 * ss / variance - n * log_sigma - 0.5 * n * log_2pi
  grad[first_b + k] = -n +
    ss / variance -
    variance / (SIGMA_SD * SIGMA_SD) +
    1.0
  lp
}
