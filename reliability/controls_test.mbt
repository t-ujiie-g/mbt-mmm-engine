///|
#derive(FromJson)
priv struct ControlCase {
  name : String
  kpi : Array[Double]
  controls : Array[Array[Double]]
  correlations : Array[Json]
  kpi_like : Array[Int32]
  flags : Array[String]
}

///|
#derive(FromJson)
priv struct ControlsGolden {
  threshold : Double
  cases : Array[ControlCase]
}

///|
test "control_correlations and kpi_like_controls match controls.json: correlations within 1e-12" {
  let golden : ControlsGolden = @json.from_json(@json.parse(controls_golden))
  assert_eq(golden.threshold, @reliability.KPI_LIKE_CORRELATION)
  assert_eq(golden.cases.map(c => c.name), [
    "seasonal_flat_large_0", "base_large_0",
  ])
  for case_ in golden.cases {
    let kpi = FixedArray::from_array(case_.kpi)
    let controls = case_.controls.map(c => FixedArray::from_array(c))
    let r = @reliability.control_correlations(kpi, controls)
    assert_eq(r.length(), case_.correlations.length())
    for k, want in case_.correlations {
      match want {
        Number(x, ..) => assert_true(@num.within(r[k], x, 1.0e-12))
        _ => assert_true(r[k].is_nan())
      }
    }
    assert_eq(@reliability.kpi_like_controls(kpi, controls), case_.kpi_like)
    assert_eq(
      @reliability.control_flags(kpi, controls).map(f => f.name()),
      case_.flags,
    )
  }
}

///|
test "a control from the threshold on is KPI-like, and the flag makes a label low" {
  assert_eq(@reliability.KPI_LIKE_CORRELATION, 0.95)
  let kpi : FixedArray[Double] = [10.0, 12.0, 9.0, 15.0, 11.0, 14.0]
  let upside = FixedArray::makei(6, t => -kpi[t])
  let doubled = FixedArray::makei(6, t => 2.0 * kpi[t] + 1.0)
  let flat = FixedArray::make(6, 4.0)
  let alternating : FixedArray[Double] = [1.0, 0.0, 1.0, 0.0, 1.0, 0.0]
  let flag : @reliability.Flag = KpiLikeControl
  let r = @reliability.control_correlations(kpi, [kpi, upside, flat])
  assert_true(@num.within(r[0], 1.0, 1.0e-12))
  assert_true(@num.within(r[1], -1.0, 1.0e-12))
  assert_true(r[2].is_nan())
  assert_eq(
    @reliability.kpi_like_controls(kpi, [
      upside, doubled, flat, alternating, kpi,
    ]),
    [1, 4],
  )
  assert_eq(@reliability.control_flags(kpi, [doubled]), [flag])
  assert_eq(@reliability.control_flags(kpi, [upside, flat, alternating]), [])
  assert_eq(@reliability.control_flags(kpi, []), [])
  assert_true(flag.lowers_to_low())
  assert_eq(flag.name(), "kpi_like_control")
  assert_true(@reliability.label(High, [flag]) is Low)
}
