// A port of the NUTS sampler of nuts-rs 0.19.0 (https://github.com/pymc-devs/nuts-rs), commit
// f9a4e84, Copyright (c) 2022 Adrian Seyboldt, MIT License (see NOTICE). The order of arithmetic
// and of random numbers is that of `Chain` in bench/reference/sampler_reference.py.

///|
/// The step size by dual averaging, as nuts-rs has it: `log_step` is the one
/// to try next, `log_step_adapted` the average a chain samples with after its
/// warm-up.
priv struct DualAverage {
  mut log_step : Double
  mut log_step_adapted : Double
  mut hbar : Double
  mut mu : Double
  mut count : Int32
}

///|
fn DualAverage::new(step : Double) -> DualAverage {
  {
    log_step: @num.log(step),
    log_step_adapted: @num.log(step),
    hbar: 0.0,
    mu: @num.log(10.0 * step),
    count: 1,
  }
}

///|
/// Takes in the acceptance rate of one transition.
fn DualAverage::advance(
  self : DualAverage,
  accept : Double,
  target : Double,
) -> Unit {
  let count = self.count.to_double()
  let w = 1.0 / (count + DUAL_AVERAGE_T0)
  self.hbar = (1.0 - w) * self.hbar + w * (target - accept)
  let log_step = self.mu - self.hbar * count.sqrt() / DUAL_AVERAGE_GAMMA
  let log_max = @num.log(STEP_MAX)
  self.log_step = if log_max < log_step { log_max } else { log_step }
  let mk = @num.pow(count, -DUAL_AVERAGE_K)
  self.log_step_adapted = mk * self.log_step +
    (1.0 - mk) * self.log_step_adapted
  self.count += 1
}

///|
/// A new step size to adapt from; `hbar` and `count` carry on.
fn DualAverage::restart_at(self : DualAverage, step : Double) -> Unit {
  self.log_step = @num.log(step)
  self.log_step_adapted = @num.log(step)
  self.mu = @num.log(10.0 * step)
}

///|
/// The running mean of the vectors added and the sum of
/// `(x_n - mean_(n-1))^2`, which is what nuts-rs accumulates; it is not the
/// usual sum of squared deviations.
priv struct RunningVariance {
  mean : FixedArray[Double]
  squares : FixedArray[Double]
  mut count : Int32
}

///|
fn RunningVariance::new(n : Int32) -> RunningVariance {
  {
    mean: FixedArray::make(n, 0.0),
    squares: FixedArray::make(n, 0.0),
    count: 0,
  }
}

///|
fn RunningVariance::add(self : RunningVariance, x : FixedArray[Double]) -> Unit {
  self.count += 1
  if self.count == 1 {
    for i in 0..<x.length() {
      self.mean[i] = x[i]
    }
  } else {
    let weight = 1.0 / self.count.to_double()
    for i in 0..<x.length() {
      let diff = x[i] - self.mean[i]
      self.mean[i] = self.mean[i] + diff * weight
      self.squares[i] = self.squares[i] + diff * diff
    }
  }
}

///|
fn RunningVariance::reset(self : RunningVariance) -> Unit {
  self.mean.fill(0.0)
  self.squares.fill(0.0)
  self.count = 0
}

///|
/// The window after one of `window` draws: `WINDOW_GROWTH` times it, a half
/// rounded to the even neighbour as the reference rounds, and at least one
/// more.
fn next_window(window : Int32) -> Int32 {
  let grown = WINDOW_GROWTH * window.to_double()
  let below = grown.floor()
  let rounded = if grown - below > 0.5 ||
    (grown - below == 0.5 && below.to_int() % 2 == 1) {
    below.to_int() + 1
  } else {
    below.to_int()
  }
  if rounded > window + 1 {
    rounded
  } else {
    window + 1
  }
}

///|
/// The acceptance rate of one step of size `step` from `self.start`.
fn Chain::first_step_accept(
  self : Chain,
  step : Double,
  direction : Int32,
) -> Double {
  self.leapfrog(self.start, self.trial, direction, step)
  let energy_error = self.trial.energy() - self.start.energy()
  if diverged(energy_error) {
    0.0
  } else {
    accept_rate(energy_error)
  }
}

///|
/// A step size whose first step is accepted about as often as the target, by
/// doubling or halving from `STEP_INITIAL`; the dual average restarts from it.
fn Chain::find_step(self : Chain) -> Double {
  self.momentum()
  let mut step = STEP_INITIAL
  let direction = if self.first_step_accept(step, 1) > self.target {
    1
  } else {
    -1
  }
  for _ in 0..<STEP_SEARCH_ITERATIONS {
    let rate = self.first_step_accept(step, direction)
    if direction > 0 {
      if rate <= self.target || step > STEP_SEARCH_MAX {
        self.dual.restart_at(step)
        return step
      }
      step = step * 2.0
    } else {
      if rate >= self.target || step < STEP_SEARCH_MIN {
        self.dual.restart_at(step)
        return step
      }
      step = step / 2.0
    }
  }
  STEP_INITIAL
}

///|
/// `step` times a uniform number in [1 - `STEP_JITTER`, 1 + `STEP_JITTER`).
fn Chain::jittered(self : Chain, step : Double) -> Double {
  step * (1.0 - STEP_JITTER + 2.0 * STEP_JITTER * self.rng.uniform())
}

///|
/// Recomputes the scale from the estimator in use. False while it holds too
/// few draws.
fn Chain::update_scale(self : Chain) -> Bool {
  if self.draws.count < SCALE_MIN_SAMPLES {
    return false
  }
  for i in 0..<self.n {
    let value = match self.scale_from {
      Draws => self.draws.squares[i] / self.draws.count.to_double()
      DrawsAndGradients =>
        if self.grads.squares[i] > 0.0 {
          (self.draws.squares[i] / self.grads.squares[i]).sqrt()
        } else {
          @double.infinity
        }
    }
    if value.is_finite() && value != 0.0 {
      self.scale[i] = @num.clamp(value, SCALE_LOWER, SCALE_UPPER).sqrt()
    }
  }
  true
}

///|
/// The adaptation after transition `self.draw_index` (MODEL.md "Sampler",
/// warm-up): `accept` and `accept_sym` are its acceptance statistics and
/// `moved` says whether its draw counts for the scale.
fn Chain::adapt(
  self : Chain,
  accept : Double,
  accept_sym : Double,
  moved : Bool,
) -> Unit {
  let draw = self.draw_index
  if draw >= self.warmup {
    self.step = self.jittered(@num.exp(self.dual.log_step_adapted))
    return
  }
  if draw >= self.step_window_start {
    self.dual.advance(accept_sym, self.target)
    let log_step = if draw == self.warmup - 1 {
      self.dual.log_step_adapted
    } else {
      self.dual.log_step
    }
    self.step = self.jittered(@num.exp(log_step))
    return
  }
  let early = draw < self.early_end
  if draw == self.early_end && self.draws_next.count > self.window {
    self.window = self.draws_next.count
  }
  let switch_at = if early { WINDOW_EARLY } else { self.window }
  if moved {
    self.draws.add(self.x)
    self.draws_next.add(self.x)
    self.grads.add(self.grad)
    self.grads_next.add(self.grad)
  }
  let next = if early { WINDOW_EARLY } else { next_window(self.window) }
  let late = next + draw > self.step_window_start
  if self.draws_next.count >= switch_at && !late {
    let draws = self.draws
    let grads = self.grads
    self.draws = self.draws_next
    self.grads = self.grads_next
    draws.reset()
    grads.reset()
    self.draws_next = draws
    self.grads_next = grads
    if !early {
      self.window = next
    }
  }
  let changed = self.update_scale()
  self.dual.advance(if late { accept_sym } else { accept }, self.target)
  if changed && self.scale_is_initial {
    self.scale_is_initial = false
    self.step = self.find_step()
  } else {
    self.step = self.jittered(@num.exp(self.dual.log_step))
  }
}
