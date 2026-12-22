///|
test "adstock and its derivative match transforms.json within 1e-12" {
  let cases = golden().adstock
  assert_eq(cases.length(), 4)
  for case_ in cases {
    let out = FixedArray::make(case_.x.length(), 0.0)
    let dalpha = FixedArray::make(case_.x.length(), 0.0)
    @transform.adstock(case_.x, case_.alpha, case_.max_lag, out)
    assert_true(@testdata.all_within(out, case_.out, 1.0e-12))
    out.fill(0.0)
    @transform.adstock_with_dalpha(
      case_.x,
      case_.alpha,
      case_.max_lag,
      out,
      dalpha,
    )
    assert_true(@testdata.all_within(out, case_.out, 1.0e-12))
    assert_true(@testdata.all_within(dalpha, case_.dalpha, 1.0e-12))
  }
}

///|
test "adstock with alpha 0 leaves the series as it is" {
  let x : FixedArray[Double] = [3.0, 0.0, 5.0, 1.0]
  let out = FixedArray::make(4, -1.0)
  @transform.adstock(x, 0.0, 8, out)
  assert_eq(out, x)
}

///|
test "adstock carries spend over max_lag periods and no further" {
  let x : FixedArray[Double] = [7.0, 0.0, 0.0, 0.0]
  let out = FixedArray::make(4, -1.0)
  @transform.adstock(x, 0.5, 2, out)
  assert_eq(out, [4.0, 2.0, 1.0, 0.0])
}

///|
test "adstock_with_dalpha gives adstock and its slope" {
  let x : FixedArray[Double] = [7.0, 0.0, 0.0, 0.0]
  let out = FixedArray::make(4, -1.0)
  let dalpha = FixedArray::make(4, -1.0)
  @transform.adstock_with_dalpha(x, 0.5, 2, out, dalpha)
  assert_eq(out, [4.0, 2.0, 1.0, 0.0])
  // adstock is 7 alpha^t / (1 + alpha + alpha^2) for t <= 2.
  assert_true(
    @testdata.all_within(
      dalpha,
      [-32.0 / 7.0, 12.0 / 7.0, 20.0 / 7.0, 0.0],
      1.0e-15,
    ),
  )
}

///|
test "a longer series carries over into the periods written" {
  let x : FixedArray[Double] = [9.0, 7.0, 0.0, 0.0, 0.0]
  let out = FixedArray::make(3, -1.0)
  @transform.adstock(x, 0.5, 2, out)
  assert_eq(out, [(0.5 * 7.0 + 0.25 * 9.0) / 1.75, 1.0, 0.0])
  let again = FixedArray::make(3, -1.0)
  let dalpha = FixedArray::make(3, -1.0)
  @transform.adstock_with_dalpha(x, 0.5, 2, again, dalpha)
  assert_eq(again, out)
  let whole = FixedArray::make(5, -1.0)
  let whole_dalpha = FixedArray::make(5, -1.0)
  @transform.adstock_with_dalpha(x, 0.5, 2, whole, whole_dalpha)
  assert_eq(dalpha, FixedArray::makei(3, t => whole_dalpha[2 + t]))
}

///|
test "hill matches transforms.json within 1e-12" {
  let cases = golden().hill
  assert_eq(cases.length(), 3)
  for case_ in cases {
    let out = FixedArray::make(case_.a.length(), 0.0)
    @transform.hill(case_.a, case_.ec, out)
    assert_true(@testdata.all_within(out, case_.out, 1.0e-12))
  }
}

///|
test "hill is 0 without spend and a half at ec" {
  let out = FixedArray::make(3, -1.0)
  @transform.hill([0.0, 0.5, 1.5], 0.5, out)
  assert_eq(out, [0.0, 0.5, 0.75])
}

///|
test "frequency_hill is a half at ec and 0 without delivery" {
  let f : FixedArray[Double] = [0.0, 1.0, 2.0, 4.0]
  let out = FixedArray::make(4, -1.0)
  @transform.frequency_hill(f, @transform.log_frequency(f), 2.0, 3.0, out)
  let expected = [0.0, 1.0 / 9.0, 0.5, 8.0 / 9.0]
  assert_eq(out[0], 0.0)
  for t, value in expected {
    assert_true(@num.within(out[t], value, 1.0e-14))
  }
}

///|
test "frequency_hill with slope 1 is f / (f + ec)" {
  let f : FixedArray[Double] = [1.0, 3.0]
  let out = FixedArray::make(2, 0.0)
  @transform.frequency_hill(f, @transform.log_frequency(f), 1.5, 1.0, out)
  assert_true(@num.within(out[0], 1.0 / 2.5, 1.0e-14))
  assert_true(@num.within(out[1], 3.0 / 4.5, 1.0e-14))
}

///|
test "log_frequency is the logarithm, and 0 where there is no frequency" {
  let logs = @transform.log_frequency([0.0, 1.0, 2.5])
  assert_eq(logs[0], 0.0)
  assert_eq(logs[1], 0.0)
  assert_eq(logs[2], @num.log(2.5))
}
