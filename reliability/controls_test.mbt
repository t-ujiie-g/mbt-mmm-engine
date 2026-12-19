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
  let golden : ControlsGolden = @json.from_json(
    @json.parse(@testdata.controls_golden),
  )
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
