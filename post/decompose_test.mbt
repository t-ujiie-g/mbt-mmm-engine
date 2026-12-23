///|
#derive(FromJson)
priv struct DecomposeGolden {
  theta : FixedArray[Double]
  baseline : Array[Double]
  contributions : Array[Array[Double]]
  contribution_totals : Array[Double]
  multipliers : FixedArray[Double]
  response_curves : Array[Array[Double]]
}

///|
test "decompose and response_curve match decompose.json within 1e-10" {
  let golden : DecomposeGolden = @json.from_json(
    @json.parse(@testdata.decompose_golden),
  )
  let config = {
    n_knots: 4,
    fourier_order: 2,
    period: @testdata.weeks_per_year,
    max_lag: @model.MAX_LAG,
  }
  let data = spend_model(config)
  let draw = national_draw(golden.theta, data)
  let parts = draw.decompose()
  assert_true(all_close(parts.baseline, golden.baseline, 1.0e-10))
  for i in 0..<data.n_channels() {
    assert_true(
      all_close(
        parts.contributions[i],
        column(golden.contributions, i),
        1.0e-10,
      ),
    )
    assert_true(
      close(
        @num.sum(parts.contributions[i]),
        golden.contribution_totals[i],
        1.0e-10,
      ),
    )
    let curve = draw.response_curve(i, golden.multipliers)
    assert_true(all_close(curve, golden.response_curves[i], 1.0e-10))
  }
}

///|
test "decompose and response_curve match channels.json within 1e-10, for every kind of channel" {
  for case_ in channel_cases() {
    let (data, expected) = case_
    let want = expected.decomposition
    let theta = expected.points[want.point].theta
    let draw = national_draw(theta, data)
    let parts = draw.decompose()
    assert_true(all_close(parts.baseline, want.baseline, 1.0e-10))
    for i in 0..<data.n_channels() {
      assert_true(
        all_close(
          parts.contributions[i],
          column(want.contributions, i),
          1.0e-10,
        ),
      )
      assert_true(
        close(
          @num.sum(parts.contributions[i]),
          want.contribution_totals[i],
          1.0e-10,
        ),
      )
      let curve = draw.response_curve(i, want.multipliers)
      assert_true(all_close(curve, want.response_curves[i], 1.0e-10))
    }
  }
}

///|
test "contributions sum to the channel total, which is ROI times spend in KPI units" {
  for case_ in results_cases() {
    let (data, expected) = case_
    for theta in expected.draws {
      let params = @model.constrain(theta, data)
      let draw = national_draw(theta, data)
      let marginal = marginal_rois(theta, National(data))
      let parts = draw.decompose()
      for i in 0..<data.n_channels() {
        let total = draw.channel_total(i)
        assert_true(
          @num.within(@num.sum(parts.contributions[i]), total, 1.0e-12),
        )
        assert_true(
          @num.within(params.share[i] * data.spec.kpi_total, total, 1.0e-12),
        )
        if data.spec.spend_total[i] > 0.0 {
          assert_true(
            @num.within(
              params.roi[i] * data.spec.spend_total[i] / data.spec.kpi_value,
              total,
              1.0e-12,
            ),
          )
        } else {
          assert_true(params.roi[i].is_nan())
          assert_true(marginal[i].is_nan())
        }
      }
    }
  }
}

///|
test "baseline plus contributions is the fit the log density is computed from" {
  for case_ in results_cases() {
    let (data, expected) = case_
    let theta = expected.draws[0]
    let params = @model.constrain(theta, data)
    let draw = national_draw(theta, data)
    let parts = draw.decompose()
    // With sigma at 1 the residuals are the gradient of the log density in
    // the baseline coefficients, less their prior: fit[t] - y[t] in units of
    // the scaled KPI.
    let k = data.n_base()
    let n = data.n_params()
    let unit = theta.copy()
    unit[n - 1] = 0.0
    let work = @model.Workspace::new(data)
    let grad = FixedArray::make(n, 0.0)
    let _ = @model.logp_and_grad(unit, data, work, grad)
    let first_b = n - 1 - k
    for j in 0..<k {
      let mut pull = 0.0
      for s in 0..<data.n_times() {
        let fit = parts.baseline[s] +
          parts.contributions.fold(init=0.0, (sum, series) => sum + series[s])
        let scaled = (fit - data.spec.y_mean) / data.spec.y_std
        pull += (data.y[s] - scaled) * data.base[j][s]
      }
      let prior = -params.b[j] / (@model.COEF_SD * @model.COEF_SD)
      assert_true(@num.within(grad[first_b + j], pull + prior, 1.0e-9))
    }
  }
}

///|
test "a response curve is 0 at no spend and the channel total at the spend of the data" {
  for case_ in results_cases() {
    let (data, expected) = case_
    let draw = national_draw(expected.draws[0], data)
    for i in 0..<data.n_channels() {
      let curve = draw.response_curve(i, [0.0, 1.0])
      assert_eq(curve[0], 0.0)
      assert_true(@num.within(curve[1], draw.channel_total(i), 1.0e-12))
    }
  }
}

///|
test "the marginal ROI is the slope of the response curve at 1, in value per spend" {
  for case_ in results_cases() {
    let (data, expected) = case_
    let params = @model.constrain(expected.draws[1], data)
    let draw = national_draw(expected.draws[1], data)
    let marginal = marginal_rois(expected.draws[1], National(data))
    for i in 0..<data.n_channels() {
      guard data.spec.spend_total[i] > 0.0 else { continue }
      let h = 1.0e-5
      let curve = draw.response_curve(i, [1.0 - h, 1.0 + h])
      let slope = (curve[1] - curve[0]) / (2.0 * h)
      let expected_roi = slope * data.spec.kpi_value / data.spec.spend_total[i]
      assert_true(@num.within(marginal[i], expected_roi, 1.0e-7))
      if data.spec.is_rf[i] {
        assert_true(@num.within(marginal[i], params.roi[i], 1.0e-12))
      }
    }
  }
}

///|
test "without carry-over two periods of the same reach and frequency contribute the same, the first included" {
  let (_, expected) = results_cases()[1]
  let dataset = @testdata.Dataset::parse(@testdata.weekly_mixed_fixture)
  let rf = 2
  let t = 10
  // The reach-and-frequency channel's period t copied into period 0.
  let copied = (series : Array[FixedArray[Double]]) => {
    series.mapi((i, values) => {
      let values = values.copy()
      if i == rf {
        values[0] = values[t]
      }
      values
    })
  }
  let data = {
    ..dataset,
    spend: copied(dataset.spend),
    media: copied(dataset.media),
    frequency: copied(dataset.frequency),
  }.model({ ..to_config(expected.config), max_lag: 0, })
  assert_true(data.spec.is_rf[rf] && data.media[rf][0] > 0.0)
  let parts = national_draw(expected.draws[0], data).decompose()
  assert_true(
    @num.within(parts.contributions[rf][0], parts.contributions[rf][t], 1.0e-12),
  )
}

///|
test "the marginal ROI is in currency per currency whatever a unit of the KPI is worth" {
  let (_, expected) = results_cases()[1]
  let dataset = @testdata.Dataset::parse(@testdata.weekly_mixed_fixture)
  let config = to_config(expected.config)
  let unit = dataset.model(config)
  let valued = { ..dataset, kpi_value: Some(4.0), }.model(config)
  assert_eq(valued.spec.kpi_value, 4.0)
  let theta = expected.draws[0]
  let at_unit = marginal_rois(theta, National(unit))
  let at_value = marginal_rois(theta, National(valued))
  for i in 0..<unit.n_channels() {
    guard unit.spec.spend_total[i] > 0.0 else { continue }
    assert_true(@num.within(at_value[i], at_unit[i], 1.0e-12))
  }
}
