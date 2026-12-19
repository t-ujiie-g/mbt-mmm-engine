// A port of the NUTS sampler of nuts-rs 0.19.0 (https://github.com/pymc-devs/nuts-rs), commit
// f9a4e84, Copyright (c) 2022 Adrian Seyboldt, MIT License (see NOTICE). The order of arithmetic
// and of random numbers is that of `Chain` in bench/reference/sampler_reference.py.

///|
/// What the last transition of a chain did. A chain keeps one of these and
/// overwrites it with every transition. `logp` and `energy` (kinetic energy
/// minus `logp`) are those of the draw, `index` where it lies on the
/// trajectory in steps from its start; `depth` counts the doublings and
/// `n_steps` the gradients taken. `diverging` and `max_depth_reached` say how
/// the trajectory ended. `accept` is the mean over its steps of
/// `min(1, e^-d)` and `accept_sym` that of `2 min(1, e^-d) / (1 + e^-d)`, `d`
/// being the energy error. `step` is the step size used, and `warmup` whether
/// the transition belongs to the warm-up.
pub struct Stats {
  mut logp : Double
  mut energy : Double
  mut index : Int32
  mut depth : Int32
  mut n_steps : Int32
  mut diverging : Bool
  mut max_depth_reached : Bool
  mut accept : Double
  mut accept_sym : Double
  mut step : Double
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
/// Why a chain cannot start: `StartLength` when the mode does not have one
/// number per parameter of the model.
pub suberror StartError {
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
