// A port of the NUTS sampler of nuts-rs 0.19.0 (https://github.com/pymc-devs/nuts-rs),
// commit f9a4e84, Copyright (c) 2022 Adrian Seyboldt, MIT License (see NOTICE), reduced to
// what one model with a diagonal mass matrix needs. As there, the state moves in the scaled
// space `z = x / scale` with unit kinetic energy; `scale` is the square root of the diagonal of
// the inverse mass matrix. `Chain` in bench/reference/mmm_reference.py is the definition: the
// order of the arithmetic and of the random numbers drawn here is the one there.

///|
/// What the last transition of a chain did. A chain keeps one of these and
/// overwrites it with every transition.
pub struct Stats {
  /// The log density of the draw.
  mut logp : Double
  /// The energy of the draw: its kinetic energy minus `logp`.
  mut energy : Double
  /// Where on the trajectory the draw lies, in steps from its start.
  mut index : Int32
  /// The doublings of the trajectory.
  mut depth : Int32
  /// The gradients it took.
  mut n_steps : Int32
  /// Whether it ended in a divergent step.
  mut diverging : Bool
  /// Whether it ended because it reached the maximum depth.
  mut max_depth_reached : Bool
  /// The mean over its steps of `min(1, exp(-energy error))`.
  mut accept : Double
  /// The mean over its steps of `2 min(1, e^-d) / (1 + e^-d)`.
  mut accept_sym : Double
  /// The step size it used.
  mut step : Double
  /// Whether it belongs to the warm-up.
  mut warmup : Bool
}

///|
/// One chain of the sampler (MODEL.md "Sampler"). `transition` makes one draw
/// and adapts the step size and the scale during the warm-up. The same data,
/// start, seed, chain and settings give the same draws.
///
/// Of its private fields, `x`, `grad` and `logp` are the current draw.
/// `trees` holds the trajectory of one transition: `trees[0]` contains its
/// start, and the half that doubles `trees[k]` is built in `trees[k + 1]`.
pub struct Chain {
  priv density : (FixedArray[Double], FixedArray[Double]) -> Double
  priv rng : @num.Rng
  priv n : Int32
  priv warmup : Int32
  priv target : Double
  priv max_depth : Int32
  priv scale_from : ScaleFrom
  priv early_end : Int32
  priv step_window_start : Int32
  priv x : FixedArray[Double]
  priv grad : FixedArray[Double]
  priv mut logp : Double
  priv scale : FixedArray[Double]
  priv mut step : Double
  priv dual : DualAverage
  priv mut draws : RunningVariance
  priv mut grads : RunningVariance
  priv mut draws_next : RunningVariance
  priv mut grads_next : RunningVariance
  priv mut window : Int32
  priv mut scale_is_initial : Bool
  priv mut draw_index : Int32
  priv trees : FixedArray[Tree]
  priv start : State
  priv trial : State
  priv mut initial_energy : Double
  priv mut n_steps : Int32
  priv mut accept_sum : Double
  priv mut accept_sym_sum : Double
  priv stats : Stats
}

///|
/// Why a chain cannot start.
pub suberror StartError {
  /// The mode does not have one number per parameter of the model.
  StartLength(expected~ : Int32, got~ : Int32)
}

///|
/// The chain `chain` (from 0) of a run with `seed`, started near `mode`, the
/// posterior mode on the unconstrained scale (`@model.quick_estimate`): each
/// coordinate is moved by a uniform number in
/// [-`SAMPLER_START_JITTER`, `SAMPLER_START_JITTER`) from the chain's stream.
/// Raises when `mode` does not have one number per parameter.
pub fn Chain::new(
  data : @model.ModelData,
  mode : FixedArray[Double],
  seed : UInt64,
  chain : Int32,
  settings~ : Settings = Settings::default(),
) -> Chain raise StartError {
  if mode.length() != data.n_params() {
    raise StartLength(expected=data.n_params(), got=mode.length())
  }
  let workspace = @model.Workspace::new(data)
  let rng = @num.Rng::new(seed, chain~)
  let start = chain_start(mode, rng)
  Chain::with_density(
    (x, grad) => @model.logp_and_grad(x, data, workspace, grad),
    rng,
    start,
    settings,
  )
}

///|
/// `mode` moved by a uniform number in
/// [-`SAMPLER_START_JITTER`, `SAMPLER_START_JITTER`) in every coordinate.
fn chain_start(mode : FixedArray[Double], rng : @num.Rng) -> FixedArray[Double] {
  FixedArray::makei(mode.length(), i => {
    mode[i] + SAMPLER_START_JITTER * (2.0 * rng.uniform() - 1.0)
  })
}

///|
/// A chain on any log density: `density(x, grad)` returns it at `x` and
/// writes its gradient to `grad`. The tests use it on distributions with a
/// known answer.
fn Chain::with_density(
  density : (FixedArray[Double], FixedArray[Double]) -> Double,
  rng : @num.Rng,
  start : FixedArray[Double],
  settings : Settings,
) -> Chain {
  let n = start.length()
  let warmup = if settings.warmup > 0 { settings.warmup } else { 0 }
  let max_depth = if settings.max_depth < 1 {
    1
  } else if settings.max_depth > MAX_DEPTH_LIMIT {
    MAX_DEPTH_LIMIT
  } else {
    settings.max_depth
  }
  let x = FixedArray::makei(n, i => start[i])
  let grad = FixedArray::make(n, 0.0)
  let logp = density(x, grad)
  let chain = {
    density,
    rng,
    n,
    warmup,
    target: settings.target_accept,
    max_depth,
    scale_from: settings.scale_from,
    early_end: (WARMUP_EARLY_SHARE * warmup.to_double()).to_int(),
    step_window_start: warmup -
    (WARMUP_STEP_SHARE * warmup.to_double()).to_int(),
    x,
    grad,
    logp,
    scale: FixedArray::makei(n, i => {
      (1.0 / @num.clamp(grad[i].abs(), SCALE_LOWER, SCALE_UPPER)).sqrt()
    }),
    step: STEP_INITIAL,
    dual: DualAverage::new(STEP_INITIAL),
    draws: RunningVariance::new(n),
    grads: RunningVariance::new(n),
    draws_next: RunningVariance::new(n),
    grads_next: RunningVariance::new(n),
    window: WINDOW_FIRST,
    scale_is_initial: true,
    draw_index: 0,
    trees: FixedArray::makei(max_depth + 1, level => Tree::new(n, level == 0)),
    start: State::new(n),
    trial: State::new(n),
    initial_energy: 0.0,
    n_steps: 0,
    accept_sum: 0.0,
    accept_sym_sum: 0.0,
    stats: {
      logp,
      energy: 0.0,
      index: 0,
      depth: 0,
      n_steps: 0,
      diverging: false,
      max_depth_reached: false,
      accept: 0.0,
      accept_sym: 0.0,
      step: 0.0,
      warmup: false,
    },
  }
  chain.draws.add(x)
  chain.draws_next.add(x)
  chain.grads.add(grad)
  chain.grads_next.add(grad)
  chain.step = chain.find_step()
  chain
}

///|
/// The number of parameters.
pub fn Chain::n_params(self : Chain) -> Int32 {
  self.n
}

///|
/// Copies the current draw, on the unconstrained scale, into `out`.
pub fn Chain::write_position(self : Chain, out : FixedArray[Double]) -> Unit {
  for i in 0..<self.n {
    out[i] = self.x[i]
  }
}

///|
/// Copies the scale of each parameter, the square root of the diagonal of the
/// inverse mass matrix, into `out`.
pub fn Chain::write_scale(self : Chain, out : FixedArray[Double]) -> Unit {
  for i in 0..<self.n {
    out[i] = self.scale[i]
  }
}

///|
/// The step size of the next transition.
pub fn Chain::step(self : Chain) -> Double {
  self.step
}

///|
/// What the last transition did. The chain overwrites it with the next one.
pub fn Chain::stats(self : Chain) -> Stats {
  self.stats
}

///|
/// Puts the current draw with a new velocity of standard normal numbers into
/// `self.start`.
fn Chain::momentum(self : Chain) -> Unit {
  let start = self.start
  for i in 0..<self.n {
    start.x[i] = self.x[i]
    start.grad[i] = self.grad[i]
    start.velocity[i] = self.rng.normal()
  }
  start.logp = self.logp
  start.kinetic = 0.5 * @num.dot(start.velocity, start.velocity)
  start.index = 0
}

///|
/// One leapfrog step of size `step` from `start` in `direction` (1 or -1),
/// written to `end`.
fn Chain::leapfrog(
  self : Chain,
  start : State,
  end : State,
  direction : Int32,
  step : Double,
) -> Unit {
  let eps = direction.to_double() * step
  let half = 0.5 * eps
  let scale = self.scale
  for i in 0..<self.n {
    let velocity = start.velocity[i] + half * (start.grad[i] * scale[i])
    end.velocity[i] = velocity
    end.x[i] = start.x[i] + eps * (velocity * scale[i])
  }
  end.logp = (self.density)(end.x, end.grad)
  for i in 0..<self.n {
    end.velocity[i] = end.velocity[i] + half * (end.grad[i] * scale[i])
  }
  end.kinetic = 0.5 * @num.dot(end.velocity, end.velocity)
  end.index = start.index + direction
}

///|
/// The U-turn criterion between two states of a trajectory, in either order.
fn Chain::is_turning(self : Chain, a : State, b : State) -> Bool {
  let forward = a.index < b.index
  let start = if forward { a } else { b }
  let end = if forward { b } else { a }
  let mut along_start = 0.0
  let mut along_end = 0.0
  for i in 0..<self.n {
    let span = (end.x[i] - start.x[i]) / self.scale[i]
    along_start = along_start + span * start.velocity[i]
    along_end = along_end + span * end.velocity[i]
  }
  along_start < 0.0 || along_end < 0.0
}

///|
/// Makes `other` the single step beyond `tree` in `direction`. False when the
/// step diverged.
fn Chain::single_step(
  self : Chain,
  tree : Tree,
  other : Tree,
  direction : Int32,
) -> Bool {
  let start = if direction > 0 { tree.right } else { tree.left }
  let end = other.left
  self.leapfrog(start, end, direction, self.step)
  let energy_error = end.energy() - self.initial_energy
  self.n_steps += 1
  if diverged(energy_error) {
    return false
  }
  let accept = exp_capped(if 0.0 < -energy_error { 0.0 } else { -energy_error })
  self.accept_sum = self.accept_sum + accept
  self.accept_sym_sum = self.accept_sym_sum +
    2.0 * accept / (1.0 + exp_capped(-energy_error))
  other.right.copy_from(end)
  other.draw.copy_from(end)
  other.depth = 0
  other.log_size = -energy_error
  true
}

///|
/// Doubles `trees[level]` in `direction`. Unless it returns `Extended` the
/// trajectory ends; the new half has been merged into the tree only when the
/// U-turn is between the two halves themselves.
fn Chain::grow(self : Chain, level : Int32, direction : Int32) -> Status {
  let tree = self.trees[level]
  let other = self.trees[level + 1]
  if !self.single_step(tree, other, direction) {
    return Diverging
  }
  while other.depth < tree.depth {
    let status = self.grow(level + 1, direction)
    if !(status is Extended) {
      return status
    }
  }
  let mut turning = if direction > 0 {
    self.is_turning(tree.left, other.right)
  } else {
    self.is_turning(other.left, tree.right)
  }
  if tree.depth > 0 {
    turning = turning ||
      self.is_turning(tree.right, other.right) ||
      self.is_turning(tree.left, other.left)
  }
  self.merge(tree, other, direction)
  if turning {
    Turning
  } else {
    Extended
  }
}

///|
/// Takes the half `other` into `tree`. The states are exchanged, not copied:
/// `other` is rebuilt from a single step before it is read again.
fn Chain::merge(
  self : Chain,
  tree : Tree,
  other : Tree,
  direction : Int32,
) -> Unit {
  if direction > 0 {
    let end = tree.right
    tree.right = other.right
    other.right = end
  } else {
    let end = tree.left
    tree.left = other.left
    other.left = end
  }
  let log_size = logaddexp(tree.log_size, other.log_size)
  // The tree that holds the start prefers the new half (biased progressive sampling); inside
  // a half the draw is chosen by weight.
  let own = if tree.is_main { tree.log_size } else { log_size }
  if other.log_size >= own ||
    self.rng.uniform() < exp_capped(other.log_size - own) {
    let draw = tree.draw
    tree.draw = other.draw
    other.draw = draw
  }
  tree.depth += 1
  tree.log_size = log_size
}

///|
/// Makes one draw: a new velocity, a trajectory doubled until it turns,
/// diverges or reaches the maximum depth, a state drawn from it, and during
/// the warm-up the adaptation. `stats` then describes it and
/// `write_position` gives the draw.
pub fn Chain::transition(self : Chain) -> Unit {
  self.momentum()
  self.initial_energy = self.start.energy()
  self.n_steps = 0
  self.accept_sum = 0.0
  self.accept_sym_sum = 0.0
  let tree = self.trees[0]
  tree.set_single(self.start, 0.0)
  let mut status = Extended
  while tree.depth < self.max_depth {
    let direction = if self.rng.next_u64() >> 63 == 1UL { 1 } else { -1 }
    status = self.grow(0, direction)
    if !(status is Extended) {
      break
    }
  }
  let draw = tree.draw
  for i in 0..<self.n {
    self.x[i] = draw.x[i]
    self.grad[i] = draw.grad[i]
  }
  self.logp = draw.logp
  let diverging = status is Diverging
  let steps = self.n_steps.to_double()
  let accept = self.accept_sum / steps
  let accept_sym = self.accept_sym_sum / steps
  let moved = if diverging {
    draw.index.abs() > SCALE_MIN_STEPS_DIVERGED
  } else {
    draw.index != 0
  }
  let stats = self.stats
  stats.logp = draw.logp
  stats.energy = draw.energy()
  stats.index = draw.index
  stats.depth = tree.depth
  stats.n_steps = self.n_steps
  stats.diverging = diverging
  stats.max_depth_reached = status is Extended
  stats.accept = accept
  stats.accept_sym = accept_sym
  stats.step = self.step
  self.adapt(accept, accept_sym, moved)
  self.draw_index += 1
  stats.warmup = self.draw_index <= self.warmup
}
