///|
test "a control from the threshold on is KPI-like, and the flag makes a label low" {
  assert_eq(KPI_LIKE_CORRELATION, 0.95)
  let kpi : FixedArray[Double] = [10.0, 12.0, 9.0, 15.0, 11.0, 14.0]
  let upside = FixedArray::makei(6, t => -kpi[t])
  let doubled = FixedArray::makei(6, t => 2.0 * kpi[t] + 1.0)
  let flat = FixedArray::make(6, 4.0)
  let alternating : FixedArray[Double] = [1.0, 0.0, 1.0, 0.0, 1.0, 0.0]
  let flag : Flag = KpiLikeControl
  let r = control_correlations(kpi, [kpi, upside, flat])
  assert_true(@num.within(r[0], 1.0, 1.0e-12))
  assert_true(@num.within(r[1], -1.0, 1.0e-12))
  assert_true(r[2].is_nan())
  assert_eq(kpi_like_controls(kpi, [upside, doubled, flat, alternating, kpi]), [
    1, 4,
  ])
  assert_eq(control_flags(kpi, [doubled]), [flag])
  assert_eq(control_flags(kpi, [upside, flat, alternating]), [])
  assert_eq(control_flags(kpi, []), [])
  assert_true(flag.lowers_to_low())
  assert_eq(flag.name(), "kpi_like_control")
  assert_true(label(High, [flag]) is Low)
}
