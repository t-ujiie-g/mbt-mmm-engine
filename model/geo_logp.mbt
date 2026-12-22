///|
let log_tau_sd : Double = @num.log(TAU_SD)

///|
let log_eta_sd : Double = @num.log(ETA_SD)

///|
let log_xi_sd : Double = @num.log(XI_SD)

///|
/// The arrays `geo_logp_and_grad` works in, allocated once per model so that a
/// call allocates nothing: per geo, per channel and piece (a geo, or the
/// country for a national channel), per channel and geo (ARCHITECTURE.md).
struct GeoWorkspace {
  shared : FixedArray[Double]
  mean : Array[FixedArray[Double]]
  r : Array[FixedArray[Double]]
  rbar : FixedArray[Double]
  a : FixedArray[Double]
  da : FixedArray[Double]
  ds : FixedArray[Double]
  h : Array[Array[FixedArray[Double]]]
  dh_alpha : Array[Array[FixedArray[Double]]]
  dh_ec : Array[Array[FixedArray[Double]]]
  dh_slope : Array[Array[FixedArray[Double]]]
  big_h : Array[FixedArray[Double]]
  w : Array[FixedArray[Double]]
  big_d : FixedArray[Double]
  rh : FixedArray[Double]
  pull_geo : FixedArray[Double]
  u : FixedArray[Double]
  ss : FixedArray[Double]
  none : FixedArray[Double]
  pulls : Pulls
}

///|
/// The workspace of `data`, zeroed.
pub fn GeoWorkspace::new(data : GeoData) -> GeoWorkspace {
  let n_geos = data.n_geos()
  let t = data.n_times()
  let c = data.n_channels()
  let series = () => FixedArray::make(t, 0.0)
  let scratch = () => FixedArray::make(data.model.history + t, 0.0)
  let per_geo = () => Array::makei(n_geos, _ => series())
  let per_piece = (i : Int32) => {
    Array::makei(data.media[i].length(), _ => series())
  }
  let per_channel = () => Array::makei(c, per_piece)
  {
    shared: series(),
    mean: per_geo(),
    r: per_geo(),
    rbar: series(),
    a: scratch(),
    da: scratch(),
    ds: scratch(),
    h: per_channel(),
    dh_alpha: per_channel(),
    dh_ec: per_channel(),
    dh_slope: Array::makei(data.model.n_rf(), j => {
      per_piece(data.model.rf_channels[j])
    }),
    big_h: Array::makei(c, i => FixedArray::make(data.media[i].length(), 0.0)),
    w: Array::makei(c, _ => FixedArray::make(n_geos, 0.0)),
    big_d: FixedArray::make(c, 0.0),
    rh: FixedArray::make(n_geos, 0.0),
    pull_geo: FixedArray::make(n_geos, 0.0),
    u: FixedArray::make(n_geos * data.n_controls(), 0.0),
    ss: FixedArray::make(data.n_sigma(), 0.0),
    none: [],
    pulls: Pulls::new(data.model),
  }
}

///|
/// The baseline of each geo on the scale of the scaled KPI into `mean`:
/// `(B bs)[t] + tau[g] + sum_k xc[g,t,k] gamma[g,k]` (MODEL.md "Geography",
/// "Mean and likelihood"), with `B bs` into `shared`.
fn geo_baseline_into(
  theta : FixedArray[Double],
  data : GeoData,
  shared : FixedArray[Double],
  mean : Array[FixedArray[Double]],
) -> Unit {
  let base = data.model.base
  let first_b = data.model.first_b()
  let ks = data.n_shared
  let kc = data.n_controls()
  let t = data.n_times()
  shared.fill(0.0)
  for j in 0..<ks {
    let column = base[j]
    let b = theta[first_b + j]
    for s in 0..<t {
      shared[s] += b * column[s]
    }
  }
  for g in 0..<data.n_geos() {
    let tau = if g == data.baseline_geo {
      0.0
    } else {
      theta[data.first_tau() + data.tau_index(g)]
    }
    let row = mean[g]
    for s in 0..<t {
      row[s] = shared[s] + tau
    }
  }
  for k in 0..<kc {
    let xi = @num.exp(theta[data.first_xi() + k])
    let b = theta[first_b + ks + k]
    for g in 0..<data.n_geos() {
      let gamma = b + xi * theta[data.first_dev() + g * kc + k]
      let column = data.controls[k][g]
      let row = mean[g]
      for s in 0..<t {
        row[s] += column[s] * gamma
      }
    }
  }
}

///|
/// `sum_g sum_t r dq/dtheta` of a shape parameter of channel `i` whose
/// derivative of `h` is `dh`, one per piece: `A1 / D - A0 dD / D^2` (MODEL.md
/// "Geography", "Log density and gradient").
fn shape_pull(
  data : GeoData,
  work : GeoWorkspace,
  i : Int32,
  dh : Array[FixedArray[Double]],
  a0 : Double,
) -> Double {
  let w = work.w[i]
  let big_d = work.big_d[i]
  let mut a1 = 0.0
  let mut d_big_d = 0.0
  for g in 0..<data.n_geos() {
    let piece = dh[data.piece(i, g)]
    a1 += w[g] * @num.dot(work.r[g], piece)
    d_big_d += data.population[g] * w[g] * @num.sum(piece)
  }
  a1 / big_d - a0 * d_big_d / (big_d * big_d)
}

///|
/// The log posterior density of a geo model at `theta`, unconstrained, with
/// every constant, and its gradient into `grad` (MODEL.md "Geography", "Log
/// density and gradient"); `work` was made for `data`. Allocates nothing.
pub fn geo_logp_and_grad(
  theta : FixedArray[Double],
  data : GeoData,
  work : GeoWorkspace,
  grad : FixedArray[Double],
) -> Double {
  let m = data.model
  let c = m.n_channels()
  let n_geos = data.n_geos()
  let t = data.n_times()
  let ks = data.n_shared
  let kc = data.n_controls()
  let first_eta = data.first_eta()
  let first_z = data.first_z()
  let first_dev = data.first_dev()
  let pop = data.population
  geo_baseline_into(theta, data, work.shared, work.mean)
  for i in 0..<c {
    let alpha = @num.sigmoid(theta[c + i])
    let ec = channel_ec(m, i, theta[2 * c + i])
    let j = m.slope_index[i]
    let rf = m.is_rf[i]
    let slope = if rf { @num.exp(theta[3 * c + j]) } else { 1.0 }
    let big_h = work.big_h[i]
    for p in 0..<data.media[i].length() {
      let h = work.h[i][p]
      shape(
        data.media[i][p],
        if rf {
          data.frequency[i][p]
        } else {
          work.none
        },
        if rf {
          data.log_frequency[i][p]
        } else {
          work.none
        },
        alpha,
        ec,
        slope,
        m.max_lag,
        work.a,
        work.da,
        work.ds,
        h,
        work.dh_alpha[i][p],
        work.dh_ec[i][p],
        if rf {
          work.dh_slope[j][p]
        } else {
          work.ds
        },
      )
      big_h[p] = @num.sum(h)
    }
    let eta = @num.exp(theta[first_eta + i])
    let w = work.w[i]
    let mut big_d = 0.0
    for g in 0..<n_geos {
      w[g] = @num.exp(eta * theta[first_z + g * c + i])
      big_d += pop[g] * w[g] * big_h[data.piece(i, g)]
    }
    work.big_d[i] = big_d
    let gain = channel_effect(m, i, theta[i]) * m.effect_scale[i] / m.y_std
    for g in 0..<n_geos {
      let h = work.h[i][data.piece(i, g)]
      let weight = w[g]
      let row = work.mean[g]
      for s in 0..<t {
        row[s] += gain * (weight * h[s] / big_d)
      }
    }
  }
  work.ss.fill(0.0)
  work.rbar.fill(0.0)
  for g in 0..<n_geos {
    let at = if data.sigma_per_geo { g } else { 0 }
    let sigma = @num.exp(theta[data.first_sigma() + at])
    let variance = sigma * sigma
    let row = work.mean[g]
    let r = work.r[g]
    let y = data.y[g]
    let mut ss = 0.0
    for s in 0..<t {
      let resid = y[s] - row[s]
      ss += resid * resid
      r[s] = resid / variance
      work.rbar[s] += r[s]
    }
    work.ss[at] += ss
  }
  let pulls = work.pulls
  for i in 0..<c {
    let gain = channel_effect(m, i, theta[i]) * m.effect_scale[i] / m.y_std
    let eta = @num.exp(theta[first_eta + i])
    let w = work.w[i]
    let big_d = work.big_d[i]
    let big_h = work.big_h[i]
    let mut pull = 0.0
    let mut a0 = 0.0
    for g in 0..<n_geos {
      let rh = @num.dot(work.r[g], work.h[i][data.piece(i, g)])
      work.rh[g] = rh
      work.pull_geo[g] = gain * (w[g] * rh / big_d)
      pull += work.pull_geo[g]
      a0 += w[g] * rh
    }
    pulls.effect[i] = pull
    let mut spread = 0.0
    for g in 0..<n_geos {
      let part = pop[g] * w[g] * big_h[data.piece(i, g)] / big_d
      let excess = work.pull_geo[g] - part * pull
      let z = theta[first_z + g * c + i]
      grad[first_z + g * c + i] = eta * excess - z
      spread += z * excess
    }
    grad[first_eta + i] = eta * spread - eta * eta / (ETA_SD * ETA_SD) + 1.0
    pulls.alpha[i] = gain * shape_pull(data, work, i, work.dh_alpha[i], a0)
    pulls.ec[i] = gain * shape_pull(data, work, i, work.dh_ec[i], a0)
    if m.is_rf[i] {
      let j = m.slope_index[i]
      pulls.slope[j] = gain * shape_pull(data, work, i, work.dh_slope[j], a0)
    }
  }
  for j in 0..<ks {
    pulls.base[j] = @num.dot(m.base[j], work.rbar)
  }
  for k in 0..<kc {
    let mut total = 0.0
    for g in 0..<n_geos {
      let u = @num.dot(data.controls[k][g], work.r[g])
      work.u[g * kc + k] = u
      total += u
    }
    pulls.base[ks + k] = total
  }
  let mut lp = prior_terms(theta, m, pulls, grad)
  let first_sigma = data.first_sigma()
  let n = (if data.sigma_per_geo { t } else { n_geos * t }).to_double()
  for at in 0..<data.n_sigma() {
    let log_sigma = theta[first_sigma + at]
    let sigma = @num.exp(log_sigma)
    let variance = sigma * sigma
    let ss = work.ss[at]
    lp += @num.LOG_2 -
      0.5 * variance / (SIGMA_SD * SIGMA_SD) -
      log_sigma_sd -
      @num.LOG_SQRT_2PI +
      log_sigma
    lp += -0.5 * ss / variance - n * log_sigma - n * @num.LOG_SQRT_2PI
    grad[first_sigma + at] = -n +
      ss / variance -
      variance / (SIGMA_SD * SIGMA_SD) +
      1.0
  }
  for i in 0..<c {
    let log_eta = theta[first_eta + i]
    let eta = @num.exp(log_eta)
    lp += @num.LOG_2 -
      @num.LOG_SQRT_2PI -
      log_eta_sd -
      0.5 * (eta / ETA_SD) * (eta / ETA_SD) +
      log_eta
  }
  for at in first_z..<(first_z + n_geos * c) {
    lp += -0.5 * theta[at] * theta[at] - @num.LOG_SQRT_2PI
  }
  for g in 0..<n_geos {
    if g != data.baseline_geo {
      let at = data.first_tau() + data.tau_index(g)
      let tau = theta[at]
      lp += -0.5 * (tau / TAU_SD) * (tau / TAU_SD) -
        log_tau_sd -
        @num.LOG_SQRT_2PI
      grad[at] = @num.sum(work.r[g]) - tau / (TAU_SD * TAU_SD)
    }
  }
  for k in 0..<kc {
    let log_xi = theta[data.first_xi() + k]
    let xi = @num.exp(log_xi)
    lp += @num.LOG_2 -
      @num.LOG_SQRT_2PI -
      log_xi_sd -
      0.5 * (xi / XI_SD) * (xi / XI_SD) +
      log_xi
    let mut spread = 0.0
    for g in 0..<n_geos {
      let at = first_dev + g * kc + k
      let dev = theta[at]
      let u = work.u[g * kc + k]
      lp += -0.5 * dev * dev - @num.LOG_SQRT_2PI
      grad[at] = xi * u - dev
      spread += dev * u
    }
    grad[data.first_xi() + k] = xi * spread - xi * xi / (XI_SD * XI_SD) + 1.0
  }
  lp
}
