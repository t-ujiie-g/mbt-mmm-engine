///|
/// The number of pairs the direction is built from. This and the constants
/// below are the settings of the quick estimate (MODEL.md "Sampler").
pub const QUICK_MEMORY : Int32 = 8

///|
/// The most iterations it takes.
pub const QUICK_MAX_ITERATIONS : Int32 = 2000

///|
/// The most halvings of one step.
pub const QUICK_MAX_HALVINGS : Int32 = 40

///|
/// It stops when the largest `|gradient|` is at most this.
pub const QUICK_GRADIENT_TOLERANCE : Double = 1.0e-6

///|
/// It stops when a step improves `-logp` by at most this times `max(1, |logp|)`.
pub const QUICK_IMPROVEMENT_TOLERANCE : Double = 1.0e-12

///|
/// The share of the predicted decrease a step must achieve.
pub const QUICK_ARMIJO : Double = 1.0e-4

///|
/// A pair is kept when `s . y` exceeds this times `|s| |y|`.
pub const QUICK_CURVATURE : Double = 1.0e-10

///|
/// It starts the `ec` of a media channel at `ec_mu`, kept this share of
/// `[EC_LO, EC_HI]` inside its ends.
pub const EC_START_INSET : Double = 0.01

///|
/// Why the quick estimate stopped. `Gradient` and `Improvement` mean it reached
/// the mode; after `LineSearch` or `Iterations` the point is the best it found.
pub(all) enum QuickStop {
  Gradient
  Improvement
  LineSearch
  Iterations
}

///|
/// The posterior mode on the unconstrained scale and how it was reached.
pub struct QuickEstimate {
  theta : FixedArray[Double]
  logp : Double
  iterations : Int32
  evaluations : Int32
  stop : QuickStop
}

///|
/// Where the quick estimate starts: the centre of each prior on the
/// unconstrained scale; for the `ec` of a media channel, `ec_mu` kept inside
/// its range.
pub fn quick_start(data : ModelData) -> FixedArray[Double] {
  let c = data.n_channels()
  let start = FixedArray::make(data.n_params(), 0.0)
  for i in 0..<c {
    start[i] = if data.is_share[i] {
      @num.log(data.share_a[i]) - @num.log(data.share_b[i])
    } else {
      data.roi_mu[i]
    }
    start[c + i] = @num.log(data.alpha_a[i]) - @num.log(data.alpha_b[i])
    if data.is_rf[i] {
      start[2 * c + i] = data.ec_mu[i]
      start[3 * c + data.slope_index[i]] = data.slope_mu[i]
    } else {
      let share = (data.ec_mu[i] - EC_LO) / (EC_HI - EC_LO)
      start[2 * c + i] = logit(
        @num.clamp(share, EC_START_INSET, 1.0 - EC_START_INSET),
      )
    }
  }
  start
}

///|
/// The largest absolute value, or NaN when any value is NaN (as NumPy's `max`).
fn max_abs(xs : FixedArray[Double]) -> Double {
  let mut largest = 0.0
  for x in xs {
    let size = x.abs()
    if size.is_nan() {
      return size
    }
    if size > largest {
      largest = size
    }
  }
  largest
}

///|
/// The L-BFGS direction `-H g` written into `d`, from the pairs `(s, y)` held
/// oldest first. `weights` is scratch of one value per pair.
fn descent_direction(
  g : FixedArray[Double],
  pairs_s : Array[FixedArray[Double]],
  pairs_y : Array[FixedArray[Double]],
  weights : FixedArray[Double],
  d : FixedArray[Double],
) -> Unit {
  let n = g.length()
  let count = pairs_s.length()
  for i in 0..<n {
    d[i] = g[i]
  }
  for back in 0..<count {
    let j = count - 1 - back
    let weight = @num.dot(pairs_s[j], d) / @num.dot(pairs_y[j], pairs_s[j])
    weights[j] = weight
    for i in 0..<n {
      d[i] -= weight * pairs_y[j][i]
    }
  }
  if count > 0 {
    let s = pairs_s[count - 1]
    let y = pairs_y[count - 1]
    let scale = @num.dot(s, y) / @num.dot(y, y)
    for i in 0..<n {
      d[i] *= scale
    }
  }
  for j in 0..<count {
    let correction = weights[j] -
      @num.dot(pairs_y[j], d) / @num.dot(pairs_y[j], pairs_s[j])
    for i in 0..<n {
      d[i] += pairs_s[j][i] * correction
    }
  }
  for i in 0..<n {
    d[i] = -d[i]
  }
}

///|
/// The posterior mode on the unconstrained scale, by L-BFGS on `-logp` from
/// `quick_start` (MODEL.md "Sampler"). It always returns the point it reached,
/// with the reason it stopped. A smaller `max_iterations` stops it early.
pub fn quick_estimate(
  data : ModelData,
  max_iterations~ : Int32 = QUICK_MAX_ITERATIONS,
) -> QuickEstimate {
  let work = Workspace::new(data)
  maximize(quick_start(data), max_iterations, (x, g) => {
    logp_and_grad(x, data, work, g)
  })
}

///|
/// The L-BFGS of `quick_estimate` from `start` on any `density` that returns
/// the log density at `x` and writes its gradient into `g`.
fn maximize(
  start : FixedArray[Double],
  max_iterations : Int32,
  density : (FixedArray[Double], FixedArray[Double]) -> Double,
) -> QuickEstimate {
  let n = start.length()
  let objective = (x : FixedArray[Double], g : FixedArray[Double]) => {
    let logp = density(x, g)
    for i in 0..<g.length() {
      g[i] = -g[i]
    }
    -logp
  }
  let mut x = start
  let mut g = FixedArray::make(n, 0.0)
  let mut fx = objective(x, g)
  let mut x_new = FixedArray::make(n, 0.0)
  let mut g_new = FixedArray::make(n, 0.0)
  let d = FixedArray::make(n, 0.0)
  let weights = FixedArray::make(QUICK_MEMORY, 0.0)
  let pairs_s : Array[FixedArray[Double]] = []
  let pairs_y : Array[FixedArray[Double]] = []
  let mut evaluations = 1
  for iterations in 0..<max_iterations {
    if max_abs(g) <= QUICK_GRADIENT_TOLERANCE {
      return { theta: x, logp: -fx, iterations, evaluations, stop: Gradient, }
    }
    descent_direction(g, pairs_s, pairs_y, weights, d)
    let mut slope = @num.dot(g, d)
    if slope >= 0.0 {
      for i in 0..<n {
        d[i] = -g[i]
      }
      slope = @num.dot(g, d)
      pairs_s.clear()
      pairs_y.clear()
    }
    let mut step = if pairs_s.is_empty() {
      let unit = 1.0 / @num.dot(g, g).sqrt()
      if unit < 1.0 {
        unit
      } else {
        1.0
      }
    } else {
      1.0
    }
    let mut f_new = fx
    let mut accepted = false
    for _ in 0..<QUICK_MAX_HALVINGS {
      for i in 0..<n {
        x_new[i] = x[i] + step * d[i]
      }
      f_new = objective(x_new, g_new)
      evaluations += 1
      let finite = f_new.is_finite()
      if finite && f_new <= fx + QUICK_ARMIJO * step * slope {
        accepted = true
        break
      }
      step *= 0.5
    }
    if !accepted {
      return { theta: x, logp: -fx, iterations, evaluations, stop: LineSearch, }
    }
    let s = FixedArray::makei(n, i => x_new[i] - x[i])
    let y = FixedArray::makei(n, i => g_new[i] - g[i])
    if @num.dot(s, y) >
      QUICK_CURVATURE * (@num.dot(s, s) * @num.dot(y, y)).sqrt() {
      pairs_s.push(s)
      pairs_y.push(y)
      if pairs_s.length() > QUICK_MEMORY {
        ignore(pairs_s.remove(0))
        ignore(pairs_y.remove(0))
      }
    }
    let improvement = fx - f_new
    // The arrays of the point just left become the scratch of the next step.
    let previous_x = x
    let previous_g = g
    x = x_new
    g = g_new
    fx = f_new
    x_new = previous_x
    g_new = previous_g
    let magnitude = if fx.abs() > 1.0 { fx.abs() } else { 1.0 }
    if improvement <= QUICK_IMPROVEMENT_TOLERANCE * magnitude {
      return {
        theta: x,
        logp: -fx,
        iterations: iterations + 1,
        evaluations,
        stop: Improvement,
      }
    }
  }
  {
    theta: x,
    logp: -fx,
    iterations: max_iterations,
    evaluations,
    stop: Iterations,
  }
}

///|
/// Where the quick estimate of a geo model starts: `quick_start` of its
/// channels and baseline, then every `log_sigma` and the hierarchy's blocks at
/// 0 (MODEL.md "Geography", "Quick estimate and sampler").
pub fn geo_quick_start(data : GeoData) -> FixedArray[Double] {
  let national = quick_start(data.model)
  FixedArray::makei(data.n_params(), at => {
    if at < data.first_sigma() {
      national[at]
    } else {
      0.0
    }
  })
}

///|
/// The posterior mode of a geo model on the unconstrained scale, by the L-BFGS
/// of `quick_estimate` from `geo_quick_start`.
pub fn geo_quick_estimate(
  data : GeoData,
  max_iterations~ : Int32 = QUICK_MAX_ITERATIONS,
) -> QuickEstimate {
  let work = GeoWorkspace::new(data)
  maximize(geo_quick_start(data), max_iterations, (x, g) => {
    geo_logp_and_grad(x, data, work, g)
  })
}
