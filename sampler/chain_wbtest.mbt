///|
/// Independent normal distributions with the standard deviations `sd`.
fn gaussian(
  sd : FixedArray[Double],
) -> (FixedArray[Double], FixedArray[Double]) -> Double {
  (x, grad) => {
    let mut logp = 0.0
    for i in 0..<x.length() {
      let z = x[i] / sd[i]
      logp = logp - 0.5 * z * z
      grad[i] = -z / sd[i]
    }
    logp
  }
}

///|
fn gaussian_chain(
  sd : FixedArray[Double],
  seed : UInt64,
  settings : Settings,
) -> Chain {
  let rng = @num.Rng::new(seed)
  let start = FixedArray::makei(sd.length(), i => 0.5 * sd[i])
  Chain::with_density(gaussian(sd), rng, start, settings)
}

///|
fn position(chain : Chain) -> FixedArray[Double] {
  let out = FixedArray::make(chain.n_params(), 0.0)
  chain.write_position(out)
  out
}

///|
test "logaddexp, exp_capped and diverged" {
  assert_true(@num.within(logaddexp(0.3, -1.2), 0.5014132779827524, 1.0e-15))
  assert_true(@num.within(logaddexp(-1.2, 0.3), 0.5014132779827524, 1.0e-15))
  assert_eq(logaddexp(-800.0, 3.0), 3.0)
  assert_true(@num.within(logaddexp(2.0, 2.0), 2.6931471805599454, 1.0e-15))
  assert_eq(exp_capped(0.0), 1.0)
  assert_true(exp_capped(708.9) < @double.infinity)
  assert_eq(exp_capped(709.0), @double.infinity)
  assert_false(diverged(1000.0))
  assert_true(diverged(1000.5))
  assert_false(diverged(-1.0e6))
  assert_true(diverged(@double.infinity))
  assert_true(diverged(@double.neg_infinity))
  assert_true(diverged(@double.not_a_number))
}

///|
test "next_window grows by WINDOW_GROWTH, a half to the even neighbour, at least by one" {
  assert_eq(next_window(80), 120)
  assert_eq(next_window(120), 180)
  assert_eq(next_window(405), 608)
  assert_eq(next_window(7), 10)
  assert_eq(next_window(5), 8)
  assert_eq(next_window(4), 6)
  assert_eq(next_window(3), 4)
  assert_eq(next_window(1), 2)
  assert_eq(next_window(0), 1)
}

///|
test "the dual average follows the reference and keeps its history over a restart" {
  let dual = DualAverage::new(0.1)
  assert_eq(dual.count, 1)
  dual.advance(0.5, 0.95)
  assert_true(@num.within(dual.log_step, -0.8181818181818181, 1.0e-14))
  assert_true(@num.within(dual.hbar, 0.04090909090909091, 1.0e-14))
  dual.advance(0.99, 0.95)
  dual.advance(0.8, 0.95)
  assert_true(@num.within(dual.log_step, -1.49222838805934, 1.0e-14))
  assert_true(@num.within(dual.log_step_adapted, -1.1633420163891377, 1.0e-14))
  assert_true(@num.within(dual.hbar, 0.04307692307692307, 1.0e-14))
  assert_eq(dual.count, 4)
  let hbar = dual.hbar
  dual.restart_at(0.4)
  assert_true(@num.within(dual.log_step, -0.916290731874155, 1.0e-14))
  assert_eq(dual.log_step_adapted, dual.log_step)
  assert_true(@num.within(dual.mu, 1.3862943611198906, 1.0e-14))
  assert_eq(dual.hbar, hbar)
  assert_eq(dual.count, 4)
}

///|
test "the dual average never proposes a step above STEP_MAX" {
  let dual = DualAverage::new(1.0)
  for _ in 0..<50 {
    dual.advance(1.0, 0.8)
  }
  assert_eq(dual.log_step, @num.log(STEP_MAX))
}

///|
test "the running variance adds the squares of the distance from the last mean" {
  let estimator = RunningVariance::new(2)
  let points : Array[FixedArray[Double]] = [
    [1.0, 2.0],
    [3.0, -2.0],
    [0.5, 7.0],
    [2.25, 0.0],
  ]
  for point in points {
    estimator.add(point)
  }
  assert_eq(estimator.count, 4)
  assert_true(@num.within(estimator.mean[0], 1.6875, 1.0e-15))
  assert_true(@num.within(estimator.mean[1], 1.7499999999999998, 1.0e-15))
  assert_true(@num.within(estimator.squares[0], 6.8125, 1.0e-15))
  assert_true(@num.within(estimator.squares[1], 70.44444444444444, 1.0e-15))
  estimator.reset()
  assert_eq(estimator.count, 0)
  estimator.add([4.0, 5.0])
  assert_eq(estimator.mean, [4.0, 5.0])
  assert_eq(estimator.squares, [0.0, 0.0])
}

///|
test "is_turning: the ends move apart or one of them moves back" {
  let chain = gaussian_chain([1.0, 2.0], 1, Settings::default())
  chain.scale[0] = 1.0
  chain.scale[1] = 2.0
  let a = State::new(2)
  let b = State::new(2)
  a.index = -1
  b.index = 2
  b.x[0] = 1.0
  b.x[1] = 2.0
  a.velocity[0] = 1.0
  b.velocity[1] = 1.0
  assert_false(chain.is_turning(a, b))
  assert_false(chain.is_turning(b, a))
  b.velocity[1] = -1.0
  assert_true(chain.is_turning(a, b))
  assert_true(chain.is_turning(b, a))
  b.velocity[1] = 1.0
  a.velocity[0] = -0.5
  assert_true(chain.is_turning(a, b))
  // The span is measured in the scaled space: with a scale of 2 the second coordinate counts
  // half, so this velocity of the start no longer points back along the span.
  a.velocity[0] = -0.9
  a.velocity[1] = 1.0
  assert_false(chain.is_turning(a, b))
  chain.scale[1] = 4.0
  assert_true(chain.is_turning(a, b))
}

///|
test "grow: from depth 1 a trajectory also turns between the right ends or the left ends of its halves" {
  // Two steps forward, then two more: neither half turns, nor do the ends of the whole.
  let grown = (step : Double, x : FixedArray[Double], v : FixedArray[Double]) => {
    let chain = gaussian_chain([1.0, 2.0], 1, Settings::default())
    chain.scale.fill(1.0)
    chain.step = step
    chain.start.logp = (chain.density)(x, chain.start.grad)
    x.blit_to(chain.start.x, len=2)
    v.blit_to(chain.start.velocity, len=2)
    chain.start.kinetic = 0.5 * @num.dot(v, v)
    chain.initial_energy = chain.start.energy()
    let tree = chain.trees[0]
    tree.set_single(chain.start, 0.0)
    assert_true(chain.grow(0, 1) is Extended)
    let first_right = State::new(2)
    first_right.copy_from(tree.right)
    let status = chain.grow(0, 1)
    assert_eq(tree.depth, 2)
    assert_false(chain.is_turning(tree.left, tree.right))
    (status is Turning, chain.is_turning(first_right, tree.right))
  }
  // Only the right ends turn, only the left ends, neither.
  assert_eq(grown(1.5, [0.5, 2.0], [1.0, -0.5]), (true, true))
  assert_eq(grown(1.25, [1.5, 2.0], [0.5, -0.5]), (true, false))
  assert_eq(grown(1.0, [0.5, 2.0], [2.0, -2.0]), (false, false))
}

///|
test "a draw of a diverged transition counts for the scale beyond the steps MODEL.md says" {
  assert_eq(SCALE_MIN_STEPS_DIVERGED, 4)
}

///|
test "a leapfrog step back undoes a step forward and a small step keeps the energy" {
  let chain = gaussian_chain([0.5, 3.0, 20.0], 3, Settings::default())
  chain.momentum()
  let forward = State::new(3)
  let back = State::new(3)
  chain.leapfrog(chain.start, forward, 1, 0.01)
  assert_eq(forward.index, 1)
  assert_true(
    (forward.energy() - chain.start.energy()).abs() <
    1.0e-4 * chain.start.energy().abs(),
  )
  chain.leapfrog(forward, back, -1, 0.01)
  assert_eq(back.index, 0)
  for i in 0..<3 {
    assert_true(@num.within(back.x[i], chain.start.x[i], 1.0e-12))
    assert_true(@num.within(back.velocity[i], chain.start.velocity[i], 1.0e-12))
  }
  assert_true(@num.within(back.logp, chain.start.logp, 1.0e-12))
}

///|
test "a chain starts with scale^2 = 1 / |gradient| and a step size found by the search" {
  let chain = gaussian_chain([0.5, 3.0], 5, Settings::default())
  // The gradient at 0.5 sd is -0.5 / sd.
  assert_true(@num.within(chain.scale[0], 1.0, 1.0e-15))
  assert_true(@num.within(chain.scale[1], 6.0.sqrt(), 1.0e-15))
  assert_true(chain.step() > 0.0)
  assert_eq(chain.dual.log_step, @num.log(chain.step()))
  assert_eq(chain.dual.mu, @num.log(10.0 * chain.step()))
}

///|
test "a tiny step runs to the maximum depth and takes 2^depth - 1 gradients" {
  let settings = { ..Settings::default(), warmup: 0, max_depth: 3, }
  let chain = gaussian_chain([1.0, 1.0], 7, settings)
  chain.step = 1.0e-6
  chain.transition()
  let stats = chain.stats()
  assert_true(stats.max_depth_reached)
  assert_false(stats.diverging)
  assert_eq(stats.depth, 3)
  assert_eq(stats.n_steps, 7)
  assert_eq(stats.step, 1.0e-6)
  assert_false(stats.warmup)
  assert_true(stats.accept > 0.999999 && stats.accept <= 1.0)
  assert_true(stats.accept_sym > 0.999999 && stats.accept_sym <= 1.0)
  assert_true(stats.index >= -7 && stats.index <= 7)
}

///|
test "a step far up in energy diverges and the chain stays where it was" {
  let settings = { ..Settings::default(), warmup: 0, }
  let chain = gaussian_chain([1.0, 1.0], 7, settings)
  let before = position(chain)
  chain.step = 1.0e4
  chain.transition()
  let stats = chain.stats()
  assert_true(stats.diverging)
  assert_false(stats.max_depth_reached)
  assert_eq(stats.n_steps, 1)
  assert_eq(stats.depth, 0)
  assert_eq(stats.index, 0)
  assert_eq(stats.accept, 0.0)
  assert_eq(position(chain), before)
}

///|
test "a density that is not a number diverges" {
  let settings = { ..Settings::default(), warmup: 0, }
  let rng = @num.Rng::new(11)
  let chain = Chain::with_density(
    (x, grad) => {
      grad[0] = -x[0]
      if x[0].abs() > 1.0 {
        @double.not_a_number
      } else {
        -0.5 * x[0] * x[0]
      }
    },
    rng,
    [0.0],
    settings,
  )
  chain.step = 50.0
  chain.transition()
  assert_true(chain.stats().diverging)
  assert_eq(position(chain), [0.0])
}

///|
test "settings out of range: a negative warm-up is none and the depth is at least 1" {
  let settings = { ..Settings::default(), warmup: -5, max_depth: 0, }
  let chain = gaussian_chain([1.0], 2, settings)
  chain.transition()
  let stats = chain.stats()
  assert_false(stats.warmup)
  assert_eq(stats.depth, 1)
  assert_eq(stats.n_steps, 1)
}

///|
test "settings out of range: a maximum depth above MAX_DEPTH_LIMIT is the limit" {
  let settings = { ..Settings::default(), max_depth: 1_000_000_000, }
  let chain = gaussian_chain([1.0], 2, settings)
  assert_eq(chain.max_depth, 20)
  assert_eq(chain.trees.length(), 21)
}

///|
test "every tree keeps three states of its own through the exchanges of a run" {
  let settings = { ..Settings::default(), warmup: 30, }
  let chain = gaussian_chain([0.1, 1.0, 10.0], 9, settings)
  for _ in 0..<60 {
    chain.transition()
  }
  let states = []
  for tree in chain.trees {
    states.push(tree.left)
    states.push(tree.right)
    states.push(tree.draw)
  }
  assert_eq(states.length(), 3 * (SAMPLER_MAX_DEPTH + 1))
  for i in 0..<states.length() {
    for j in 0..<i {
      assert_false(physical_equal(states[i], states[j]))
      assert_false(physical_equal(states[i].x, states[j].x))
      assert_false(physical_equal(states[i].grad, states[j].grad))
      assert_false(physical_equal(states[i].velocity, states[j].velocity))
    }
  }
}

///|
test "the warm-up schedule: early switches every 10 draws, then growing windows, then the step size only" {
  let settings = { ..Settings::default(), warmup: 1000, }
  let chain = gaussian_chain([0.1, 1.0, 10.0], 13, settings)
  assert_eq(chain.early_end, 300)
  assert_eq(chain.step_window_start, 850)
  let counted = []
  let mut since = 0
  let mut last = chain.draws_next.count
  let scale = FixedArray::make(3, 0.0)
  let fixed = FixedArray::make(3, 0.0)
  for draw in 0..<1100 {
    chain.transition()
    let stats = chain.stats()
    assert_eq(stats.warmup, draw < 1000)
    assert_false(stats.diverging)
    if draw < 850 && stats.index != 0 {
      since += 1
    }
    if chain.draws_next.count < last {
      counted.push(since)
      since = 0
    }
    last = chain.draws_next.count
    if draw == 849 {
      chain.write_scale(fixed)
    }
    if draw >= 849 {
      chain.write_scale(scale)
      assert_eq(scale, fixed)
    }
  }
  // The draws that moved between two switches. The estimators start with the starting point,
  // hence 9 before the first; then 10 while early; then windows of 80 and 120. The window
  // of 180 is never closed: the one after it, 270, would not fit before transition 850.
  let switches = counted.length()
  assert_true(switches > 20)
  assert_eq(counted[0], 9)
  for i in 1..<(switches - 2) {
    assert_eq(counted[i], 10)
  }
  assert_eq(counted[switches - 2], 80)
  assert_eq(counted[switches - 1], 120)
  assert_eq(chain.window, 180)
}

///|
test "on normal distributions the scale, the mean and the spread come out right" {
  let sd : FixedArray[Double] = [0.01, 1.0, 100.0]
  let settings = { ..Settings::default(), warmup: 600, }
  let chain = gaussian_chain(sd, 20261205, settings)
  for _ in 0..<600 {
    chain.transition()
  }
  let scale = FixedArray::make(3, 0.0)
  chain.write_scale(scale)
  for i in 0..<3 {
    assert_true(scale[i] > 0.8 * sd[i] && scale[i] < 1.25 * sd[i])
  }
  let draws = 2000
  let sum = FixedArray::make(3, 0.0)
  let squares = FixedArray::make(3, 0.0)
  let x = FixedArray::make(3, 0.0)
  let mut divergent = 0
  for _ in 0..<draws {
    chain.transition()
    if chain.stats().diverging {
      divergent += 1
    }
    chain.write_position(x)
    for i in 0..<3 {
      sum[i] = sum[i] + x[i]
      squares[i] = squares[i] + x[i] * x[i]
    }
  }
  assert_eq(divergent, 0)
  for i in 0..<3 {
    let mean = sum[i] / draws.to_double()
    let spread = (squares[i] / draws.to_double() - mean * mean).sqrt()
    // 2,000 nearly independent draws: the mean is within 0.1 sd and the spread within 10%
    // with a wide margin (their standard errors are about 0.022 sd and 1.6%).
    assert_true(mean.abs() < 0.1 * sd[i])
    assert_true(spread > 0.9 * sd[i] && spread < 1.1 * sd[i])
  }
}

///|
test "the search for the first step halves a step that is too long" {
  let chain = gaussian_chain([0.001], 5, Settings::default())
  chain.scale[0] = 1.0
  let step = chain.find_step()
  assert_true(step < STEP_INITIAL)
  assert_true(chain.first_step_accept(step, -1) >= chain.target)
  assert_true(chain.first_step_accept(2.0 * step, -1) < chain.target)
  assert_eq(chain.dual.log_step, @num.log(step))
}

///|
test "the search for the first step doubles a step that is too short" {
  let chain = gaussian_chain([1000.0], 5, Settings::default())
  chain.scale[0] = 1.0
  let step = chain.find_step()
  assert_true(step > STEP_INITIAL)
  assert_true(chain.first_step_accept(step, 1) <= chain.target)
  assert_true(chain.first_step_accept(step / 2.0, 1) > chain.target)
  assert_eq(chain.dual.log_step, @num.log(step))
}

///|
/// A chain at 0 on a density that is 0 there and `elsewhere` at any other point.
fn flat_chain(elsewhere : Double) -> Chain {
  let density = (x : FixedArray[Double], grad : FixedArray[Double]) => {
    grad[0] = 0.0
    if x[0] == 0.0 {
      0.0
    } else {
      elsewhere
    }
  }
  Chain::with_density(density, @num.Rng::new(5), [0.0], Settings::default())
}

///|
test "the search for the first step stops doubling above STEP_SEARCH_MAX when every step is accepted" {
  let chain = flat_chain(0.0)
  // 0.1 doubled 20 times is the first step above 1e5.
  assert_eq(STEP_SEARCH_MAX, 1.0e5)
  assert_eq(chain.find_step(), 0.1 * 1048576.0)
  assert_eq(chain.dual.log_step, @num.log(0.1 * 1048576.0))
}

///|
test "the search for the first step stops halving below STEP_SEARCH_MIN when no step is accepted" {
  let chain = flat_chain(@double.neg_infinity)
  // 0.1 halved 30 times is the first step below 1e-10.
  assert_eq(STEP_SEARCH_MIN, 1.0e-10)
  assert_eq(chain.find_step(), 0.1 / 1073741824.0)
  assert_eq(chain.dual.log_step, @num.log(0.1 / 1073741824.0))
}

///|
test "update_scale waits for 3 draws and keeps the scale where the estimate is 0 or not finite" {
  let chain = gaussian_chain([1.0, 1.0, 1.0], 5, Settings::default())
  for i in 0..<3 {
    chain.scale[i] = 7.0
  }
  chain.draws.squares[0] = 0.0
  chain.draws.squares[1] = @double.infinity
  chain.draws.squares[2] = 12.0
  chain.draws.count = 2
  assert_false(chain.update_scale())
  assert_eq(chain.scale[2], 7.0)
  chain.draws.count = 3
  assert_true(chain.update_scale())
  assert_eq(chain.scale[0], 7.0)
  assert_eq(chain.scale[1], 7.0)
  assert_eq(chain.scale[2], 2.0)
}

///|
test "update_scale from draws and gradients keeps the scale where the gradients did not vary" {
  let settings = { ..Settings::default(), scale_from: DrawsAndGradients, }
  let chain = gaussian_chain([1.0, 1.0], 5, settings)
  chain.scale[0] = 7.0
  chain.scale[1] = 7.0
  chain.draws.squares[0] = 12.0
  chain.draws.squares[1] = 32.0
  chain.grads.squares[0] = 0.0
  chain.grads.squares[1] = 2.0
  chain.draws.count = 3
  assert_true(chain.update_scale())
  assert_eq(chain.scale[0], 7.0)
  assert_eq(chain.scale[1], 2.0)
}
