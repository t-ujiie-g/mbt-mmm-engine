///|
test "the multiplier of an event from the quantiles of its baseline" {
  let multiplier = (actual : Double, b : FixedArray[Double]) => {
    event_multiplier(actual, b, summarize(b))
  }
  let quantiles = (m : Summary) => [m.q05, m.q50, m.q95]
  // Every draw above 0: 50, 51, ..., 150.
  let b = FixedArray::makei(101, i => 50.0 + i.to_double())
  let m = multiplier(200.0, b)
  assert_eq(quantiles(m), [200.0 / 145.0, 2.0, 200.0 / 55.0])
  assert_true(
    @num.within(m.mean, @num.sum(b.map(v => 200.0 / v)) / 101.0, 1.0e-14),
  )
  // A negative actual KPI exchanges the ends.
  assert_eq(quantiles(multiplier(-200.0, b)), [
    -200.0 / 55.0,
    -2.0,
    -200.0 / 145.0,
  ])
  let zero = multiplier(0.0, b)
  assert_eq([zero.mean, zero.q05, zero.q50, zero.q95], [0.0, 0.0, 0.0, 0.0])
  // One draw of 101 not above 0: no mean, the quantiles as they are.
  let some = FixedArray::makei(101, i => {
    if i == 0 {
      -5.0
    } else {
      50.0 + i.to_double()
    }
  })
  let m = multiplier(200.0, some)
  assert_true(m.mean.is_nan())
  assert_eq(quantiles(m), [200.0 / 145.0, 2.0, 200.0 / 55.0])
  // The 5% point not above 0, the median above: no upper bound.
  let wide = FixedArray::makei(101, i => -20.0 + 2.0 * i.to_double())
  let m = multiplier(200.0, wide)
  assert_true(m.mean.is_nan())
  assert_eq(quantiles(m), [200.0 / 170.0, 200.0 / 80.0, @double.infinity])
  // Nothing to say: the median not above 0, or an actual KPI not above 0
  // with such a 5% point.
  let below = FixedArray::makei(101, i => -150.0 + 2.0 * i.to_double())
  let around = FixedArray::makei(101, i => -10.0 + 0.2 * i.to_double())
  for case in [(200.0, below), (0.0, wide), (-200.0, wide), (200.0, around)] {
    let m = multiplier(case.0, case.1)
    assert_true(
      m.mean.is_nan() && m.q05.is_nan() && m.q50.is_nan() && m.q95.is_nan(),
    )
  }
}

///|
test "a draw of exactly 0 leaves the multiplier without a mean" {
  let b = FixedArray::makei(101, i => if i == 0 { 0.0 } else { 100.0 })
  let m = event_multiplier(200.0, b, summarize(b))
  assert_true(m.mean.is_nan())
  assert_eq([m.q05, m.q50, m.q95], [2.0, 2.0, 2.0])
}
