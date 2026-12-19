// A port of the NUTS sampler of nuts-rs 0.19.0 (https://github.com/pymc-devs/nuts-rs), commit
// f9a4e84, Copyright (c) 2022 Adrian Seyboldt, MIT License (see NOTICE). The order of arithmetic
// and of random numbers is that of `Chain` in bench/reference/sampler_reference.py.

///|
/// A point of a trajectory. `index` counts the steps from its start, negative
/// backwards. The velocity is that of the scaled space `z = x / scale`, where
/// the kinetic energy is `v . v / 2`.
priv struct State {
  x : FixedArray[Double]
  grad : FixedArray[Double]
  velocity : FixedArray[Double]
  mut logp : Double
  mut kinetic : Double
  mut index : Int32
}

///|
fn State::new(n : Int32) -> State {
  {
    x: FixedArray::make(n, 0.0),
    grad: FixedArray::make(n, 0.0),
    velocity: FixedArray::make(n, 0.0),
    logp: 0.0,
    kinetic: 0.0,
    index: 0,
  }
}

///|
fn State::energy(self : State) -> Double {
  self.kinetic - self.logp
}

///|
fn State::copy_from(self : State, other : State) -> Unit {
  for i in 0..<self.x.length() {
    self.x[i] = other.x[i]
    self.grad[i] = other.grad[i]
    self.velocity[i] = other.velocity[i]
  }
  self.logp = other.logp
  self.kinetic = other.kinetic
  self.index = other.index
}

///|
/// A span of a trajectory: its two ends, the state drawn from it and the log
/// of the sum of its weights. Every tree owns its three states, so a merge
/// exchanges them with the half it takes in and nothing is allocated.
/// `is_main` marks the tree that holds the start of the trajectory.
priv struct Tree {
  mut left : State
  mut right : State
  mut draw : State
  mut depth : Int32
  mut log_size : Double
  is_main : Bool
}

///|
fn Tree::new(n : Int32, is_main : Bool) -> Tree {
  {
    left: State::new(n),
    right: State::new(n),
    draw: State::new(n),
    depth: 0,
    log_size: 0.0,
    is_main,
  }
}

///|
/// Makes the tree the single state `state`, of log weight `log_size`.
fn Tree::set_single(self : Tree, state : State, log_size : Double) -> Unit {
  self.left.copy_from(state)
  self.right.copy_from(state)
  self.draw.copy_from(state)
  self.depth = 0
  self.log_size = log_size
}

///|
/// How the doubling of a tree ended.
priv enum Status {
  Extended
  Turning
  Diverging
}

///|
/// `exp(x)`, infinite from `EXP_LIMIT` on as in the reference.
fn exp_capped(x : Double) -> Double {
  if x < EXP_LIMIT {
    @num.exp(x)
  } else {
    @double.infinity
  }
}

///|
/// `log(exp(a) + exp(b))` without leaving the log scale.
fn logaddexp(a : Double, b : Double) -> Double {
  if a == b {
    return a + @num.LOG_2
  }
  let diff = a - b
  if diff > 0.0 {
    a + @num.log1p(exp_capped(-diff))
  } else if diff < 0.0 {
    b + @num.log1p(exp_capped(diff))
  } else {
    diff
  }
}

///|
/// Whether a step whose energy is `energy_error` above the start of its
/// trajectory diverged: a fall of any size is not a divergence.
fn diverged(energy_error : Double) -> Bool {
  !energy_error.is_finite() || energy_error > SAMPLER_MAX_ENERGY_ERROR
}

///|
/// The acceptance rate of a step whose energy is `energy_error` above the
/// start: `min(1, exp(-energy_error))`.
fn accept_rate(energy_error : Double) -> Double {
  exp_capped(if 0.0 < -energy_error { 0.0 } else { -energy_error })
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
  let accept = accept_rate(energy_error)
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
