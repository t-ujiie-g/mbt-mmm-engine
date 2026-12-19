///|
#derive(FromJson)
priv struct PpfPoint {
  p : Double
  z : Double
}

///|
#derive(FromJson)
priv struct PpfGolden {
  norm_ppf : Array[PpfPoint]
}

///|
test "norm_ppf agrees with the golden within 1e-13" {
  let golden : PpfGolden = @json.from_json(
    @json.parse(@testdata.diagnostics_golden),
  )
  assert_eq(golden.norm_ppf.length(), 8)
  for point in golden.norm_ppf {
    assert_true(@num.within(@num.norm_ppf(point.p), point.z, 1.0e-13))
  }
}

///|
test "norm_ppf is 0 at one half and changes sign there" {
  assert_eq(@num.norm_ppf(0.5), 0.0)
  assert_true(@num.norm_ppf(0.25) < 0.0)
  assert_true(@num.norm_ppf(0.75) > 0.0)
}

///|
test "norm_ppf is continuous where the tails meet the centre" {
  let low = 0.02425
  assert_true(
    @num.within(@num.norm_ppf(low - 1.0e-12), @num.norm_ppf(low), 1.0e-8),
  )
  assert_true(
    @num.within(@num.norm_ppf(1.0 - low + 1.0e-12), -@num.norm_ppf(low), 1.0e-8),
  )
}

///|
test "norm_ppf takes the central formula exactly at both ends of the centre" {
  // mmm_reference.norm_ppf(0.02425) and norm_ppf(1.0 - 0.02425): the tail
  // formula there gives -1.972961053530962, 2e-9 away.
  let low = 0.02425
  let edge = 1.9729610490848712
  assert_true(@num.within(@num.norm_ppf(low), -edge, 1.0e-13))
  assert_true(@num.within(@num.norm_ppf(1.0 - low), edge, 1.0e-13))
}
