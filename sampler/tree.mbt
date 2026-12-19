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
priv struct Tree {
  mut left : State
  mut right : State
  mut draw : State
  mut depth : Int32
  mut log_size : Double
  /// The tree that holds the start of the trajectory.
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
    return a + @num.log(2.0)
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
