///|
test "fourier_design matches transforms.json within 1e-12" {
  let cases = golden().fourier_design
  assert_eq(cases.length(), 1)
  for case_ in cases {
    let design = @transform.fourier_design(
      case_.n_times,
      case_.period,
      case_.order,
    )
    assert_true(rows_match(design, case_.rows))
  }
}

///|
test "fourier_design of order 0 has no columns" {
  assert_eq(@transform.fourier_design(10, 52.0, 0).length(), 0)
}

///|
test "fourier_design from a later first period is the tail of a longer design" {
  let whole = @transform.fourier_design(12, 52.0, 2)
  let tail = @transform.fourier_design(4, 52.0, 2, first=8)
  for i in 0..<tail.length() {
    assert_eq(tail[i], whole[8 * 4 + i])
  }
}

///|
test "check_fourier_order allows at most as many seasonal columns as periods" {
  @transform.check_fourier_order(8, 0)
  @transform.check_fourier_order(8, 4)
  @transform.check_fourier_order(9, 4)
  let more = Ok(@transform.check_fourier_order(9, 5)) catch { e => Err(e) }
  assert_true(more is Err(FourierOrder(n_times=9, order=5)))
  let negative = Ok(@transform.check_fourier_order(9, -1)) catch { e => Err(e) }
  assert_true(negative is Err(FourierOrder(n_times=9, order=-1)))
}
