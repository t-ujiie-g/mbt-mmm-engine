///|
fn two_chains() -> Array[FixedArray[Double]] {
  [
    [1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0],
    [2.0, 4.0, 1.0, 3.0, 8.0, 6.0, 5.0, 7.0],
  ]
}

///|
fn rescaled(chains : Array[FixedArray[Double]]) -> Array[FixedArray[Double]] {
  chains.map(chain => {
    FixedArray::makei(chain.length(), i => 2.0 * chain[i] + 1.0)
  })
}

///|
test "rhat of two short chains is the reference's" {
  assert_true(
    @num.within(@diagnostics.rhat(two_chains()), 1.7419404051555687, 1.0e-10),
  )
}

///|
test "rhat and ess_bulk depend on the ranks only" {
  let chains = two_chains()
  assert_eq(@diagnostics.rhat(rescaled(chains)), @diagnostics.rhat(chains))
  assert_eq(
    @diagnostics.ess_bulk(rescaled(chains)),
    @diagnostics.ess_bulk(chains),
  )
}

///|
test "rhat drops the middle draw of an odd count" {
  let even : Array[FixedArray[Double]] = [
    [0.0, 1.0, 2.0, 3.0],
    [4.0, 5.0, 6.0, 7.0],
  ]
  let odd : Array[FixedArray[Double]] = [
    [0.0, 1.0, 9.0, 2.0, 3.0],
    [4.0, 5.0, -9.0, 6.0, 7.0],
  ]
  assert_eq(@diagnostics.rhat(odd), @diagnostics.rhat(even))
  assert_eq(@diagnostics.ess_bulk(odd), @diagnostics.ess_bulk(even))
  assert_true(@num.within(@diagnostics.rhat(even), 2.99942077093797, 1.0e-10))
  assert_true(
    @num.within(@diagnostics.ess_bulk(even), 7.224719895935548, 1.0e-8),
  )
}

///|
test "rhat of equal draws is NaN" {
  let chains = Array::makei(2, _ => FixedArray::make(50, 1.5))
  assert_true(@diagnostics.rhat(chains).is_nan())
}

///|
test "ess_bulk of equal draws is n log10(n)" {
  let chains = Array::makei(2, _ => FixedArray::make(50, 1.5))
  assert_true(@num.within(@diagnostics.ess_bulk(chains), 200.0, 1.0e-12))
}

///|
test "ess_bulk is capped at n log10(n) when draws alternate" {
  let chains = Array::makei(2, _ => {
    FixedArray::makei(50, i => if i % 2 == 0 { 1.0 } else { -1.0 })
  })
  assert_true(@num.within(@diagnostics.ess_bulk(chains), 200.0, 1.0e-12))
}

///|
test "rhat and ess_bulk are NaN without chains or with fewer than 4 draws" {
  let none : Array[FixedArray[Double]] = []
  let short : Array[FixedArray[Double]] = [[1.0, 2.0, 3.0], [3.0, 1.0, 2.0]]
  assert_true(@diagnostics.rhat(none).is_nan())
  assert_true(@diagnostics.ess_bulk(none).is_nan())
  assert_true(@diagnostics.rhat(short).is_nan())
  assert_true(@diagnostics.ess_bulk(short).is_nan())
}

///|
test "a NaN draw gives the reference's value" {
  let chains = two_chains()
  chains[0][3] = @double.not_a_number
  assert_true(
    @num.within(@diagnostics.rhat(chains), 3.089380003516444, 1.0e-10),
  )
  assert_true(
    @num.within(@diagnostics.ess_bulk(chains), 19.265919722494797, 1.0e-8),
  )
}

///|
test "rhat and ess_bulk are NaN for chains of different lengths" {
  let chains : Array[FixedArray[Double]] = [
    [1.0, 2.0, 3.0, 4.0, 5.0, 6.0],
    [3.0, 1.0, 2.0, 5.0],
  ]
  assert_true(@diagnostics.rhat(chains).is_nan())
  assert_true(@diagnostics.ess_bulk(chains).is_nan())
  let longer_second : Array[FixedArray[Double]] = [
    [3.0, 1.0, 2.0, 5.0],
    [1.0, 2.0, 3.0, 4.0, 5.0, 6.0],
  ]
  assert_true(@diagnostics.rhat(longer_second).is_nan())
  assert_true(@diagnostics.ess_bulk(longer_second).is_nan())
}

///|
fn wave() -> FixedArray[Double] {
  [
    0.1, 0.4, 0.9, 1.3, 1.1, 0.6, 0.2, -0.3, -0.8, -1.2, -0.9, -0.5, 0.0, 0.5, 1.0,
    1.4, 0.8, 0.3, -0.2, -0.7, -1.1, -0.6, -0.1, 0.45,
  ]
}

///|
test "one chain of dependent draws gives the reference's values" {
  let chains = [wave()]
  assert_true(
    @num.within(@diagnostics.rhat(chains), 0.9625898801616234, 1.0e-10),
  )
  assert_true(
    @num.within(@diagnostics.ess_bulk(chains), 8.723865226778273, 1.0e-8),
  )
}

///|
test "rhat of chains that differ in spread only is the folded value" {
  let chains : Array[FixedArray[Double]] = [
    [0.1, -0.2, 0.15, -0.05, 0.2, -0.1, 0.05, -0.15, 0.12, -0.08],
    [3.0, -4.0, 2.5, -1.5, 5.0, -3.5, 1.0, -2.0, 4.5, -5.5],
  ]
  assert_true(
    @num.within(@diagnostics.rhat(chains), 1.777855344929969, 1.0e-10),
  )
}
