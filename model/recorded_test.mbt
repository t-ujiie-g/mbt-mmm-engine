///|
/// What recorded.json holds of the model of a KPI with periods without a record.
#derive(FromJson)
priv struct RecordedModel {
  kpi_mean : Double
  kpi_std : Double
  kpi_total : Double
  points : Array[Point]
}

///|
test "models with periods without a record match recorded.json: value within 1e-10, gradient within 1e-8" {
  for case_ in @testdata.recorded_cases() {
    let want : RecordedModel = @json.from_json(case_.entry("models"))
    let spec = case_.model.spec()
    assert_true(@num.within(spec.y_mean, want.kpi_mean, 1.0e-12))
    assert_true(@num.within(spec.y_std, want.kpi_std, 1.0e-12))
    assert_true(@num.within(spec.kpi_total, want.kpi_total, 1.0e-12))
    assert_density_matches(case_.model, want.points)
    assert_gradient_is_slope(case_.model, want.points[0].theta)
  }
}

///|
test "the gradient is the slope with periods without a record and media before the KPI" {
  for case_ in @testdata.recorded_cases() {
    let want : RecordedModel = @json.from_json(case_.entry("models"))
    let dataset = case_.dataset.with_history(12)
    assert_true(!dataset.recorded.iter().all(known => known))
    let model = @model.Model::National(
      dataset.model(
        @testdata.fixture_config(
          case_.dataset.kpi.length(),
          @testdata.weeks_per_year,
        ),
      ),
    )
    assert_gradient_is_slope(model, want.points[0].theta)
  }
}

///|
test "the quick estimate with periods without a record follows recorded.json" {
  for case_ in @testdata.recorded_cases() {
    let want : QuickCase = @json.from_json(case_.entry("quick"))
    assert_follows_path(case_.model, want.path)
    let found = case_.model.quick_estimate()
    assert_true((found.logp - want.logp).abs() <= 1.0e-6)
    for i, value in want.theta {
      assert_true((found.theta[i] - value).abs() <= 1.0e-3)
    }
  }
}

///|
/// `weekly_3ch` with `recorded` and its KPI as it is.
fn weekly_recorded(recorded : FixedArray[Bool]) -> @testdata.Dataset raise {
  { ..@testdata.Dataset::parse(@testdata.weekly_3ch_fixture), recorded, }
}

///|
test "every period recorded gives the model without the flags bit for bit" {
  let plain = weekly_recorded([]).fixture_model()
  let data = weekly_recorded(FixedArray::make(156, true)).fixture_model()
  assert_eq(data.recorded, plain.recorded)
  assert_eq(data.spec.kpi_total, plain.spec.kpi_total)
  let theta = @model.Model::National(plain).quick_estimate(max_iterations=3).theta
  let grad = FixedArray::make(theta.length(), 0.0)
  let grad_plain = FixedArray::make(theta.length(), 0.0)
  assert_eq(
    @model.Model::National(data).density()(theta, grad),
    @model.Model::National(plain).density()(theta, grad_plain),
  )
  assert_eq(grad, grad_plain)
}

///|
test "flags that are no record of the KPI are refused, and so is a KPI missing without them" {
  let refused = (dataset : @testdata.Dataset) => {
    refusal(() => dataset.fixture_model())
  }
  assert_true(
    refused(weekly_recorded(FixedArray::make(155, true)))
    is Some(@model.Recorded),
  )
  assert_true(
    refused(weekly_recorded(FixedArray::make(156, false)))
    is Some(@model.Recorded),
  )
  let gapped = @testdata.recorded_cases()[0].dataset
  assert_true(
    refused({ ..gapped, recorded: [], }) is Some(@model.NotFinite(Kpi)),
  )
  let first = FixedArray::makei(156, t => t < 9)
  let flat = weekly_recorded(first)
  assert_true(
    refused({
      ..flat,
      kpi: flat.kpi.mapi((t, y) => if first[t] { 5.0 } else { y }),
    })
    is Some(@transform.ConstantKpi),
  )
  let geos = @testdata.GeoDataset::parse(@testdata.geo_small_fixture)
  let every = FixedArray::make(geos.kpi[0].length(), true)
  assert_true(
    refusal(() => geos.with_gaps(every).model()) is Some(@model.Recorded),
  )
}
