///|
test "log_gamma agrees with the reference's and is exactly 0 at 1 and 2" {
  assert_eq(log_gamma(1.0), 0.0)
  assert_eq(log_gamma(2.0), 0.0)
  let inf = 1.0 / 0.0
  for outside in [0.0, -0.5, -3.0, -inf, 0.0 / 0.0] {
    assert_true(log_gamma(outside).is_nan())
  }
  let cases : Array[(Double, Double)] = [
    (0.1, 2.2527126517342055),
    (0.5, 0.5723649429247004),
    (1.5, -0.12078223763524543),
    (3.0, 0.693147180559945),
    (7.5, 7.534364236758734),
    (50.0, 144.56574394634487),
    (99.0, 354.53908551944085),
    (100.0, 359.1342053695754),
    (1234.5, 7550.550901077895),
  ]
  for case in cases {
    let (x, want) = case
    assert_true(within(log_gamma(x), want, 1.0e-13))
  }
}

///|
test "log_gamma keeps its precision close to 0" {
  let cases : Array[(Double, Double)] = [
    (1.0e-12, 27.631021115927975),
    (1.0e-6, 13.81550998074943),
    (0.01, 4.599479878042022),
  ]
  for case in cases {
    let (x, want) = case
    assert_true(within(log_gamma(x), want, 1.0e-13))
  }
}
