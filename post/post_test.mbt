///|
/// The summaries of one quantity in results.json: four arrays of the same
/// shape, null where the value is not a number.
#derive(FromJson)
priv struct GoldenSummary {
  mean : Json
  q05 : Json
  q50 : Json
  q95 : Json
}

///|
#derive(FromJson)
priv struct ResultsCase {
  config : GoldenConfig
  multipliers : FixedArray[Double]
  draws : Array[FixedArray[Double]]
  marginal_roi_first : Array[Json]
  baseline : GoldenSummary
  contributions : GoldenSummary
  baseline_share : GoldenSummary
  contribution : GoldenSummary
  roi : GoldenSummary
  share : GoldenSummary
  marginal_roi : GoldenSummary
  response_curves : GoldenSummary
}

///|
#derive(FromJson)
priv struct ResultsGolden {
  weekly_3ch : ResultsCase
  weekly_mixed : ResultsCase
  weekly_count : ResultsCase
}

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
#derive(FromJson)
priv struct ChannelPoint {
  theta : FixedArray[Double]
}

///|
#derive(FromJson)
priv struct ChannelDecomposition {
  point : Int32
  baseline : Array[Double]
  contributions : Array[Array[Double]]
  contribution_totals : Array[Double]
  multipliers : FixedArray[Double]
  response_curves : Array[Array[Double]]
}

///|
#derive(FromJson)
priv struct ChannelCase {
  config : GoldenConfig
  points : Array[ChannelPoint]
  decomposition : ChannelDecomposition
}

///|
#derive(FromJson)
priv struct ChannelsGolden {
  weekly_mixed : ChannelCase
  weekly_count : ChannelCase
}

///|
/// The model of each dataset of results.json, with its entry.
fn results_cases() -> Array[(@model.ModelData, ResultsCase)] raise {
  let golden : ResultsGolden = @json.from_json(@json.parse(results_golden))
  [
    (spend_model(golden.weekly_3ch.config), golden.weekly_3ch),
    (
      channel_model(@testdata.weekly_mixed_fixture, golden.weekly_mixed.config),
      golden.weekly_mixed,
    ),
    (
      channel_model(@testdata.weekly_count_fixture, golden.weekly_count.config),
      golden.weekly_count,
    ),
  ]
}

///|
/// The model of each dataset of channels.json, with its entry.
fn channel_cases() -> Array[(@model.ModelData, ChannelCase)] raise {
  let golden : ChannelsGolden = @json.from_json(@json.parse(channels_golden))
  [
    (
      channel_model(@testdata.weekly_mixed_fixture, golden.weekly_mixed.config),
      golden.weekly_mixed,
    ),
    (
      channel_model(@testdata.weekly_count_fixture, golden.weekly_count.config),
      golden.weekly_count,
    ),
  ]
}

///|
/// Whether `got` is the summary at `at` of `expected`, within `tolerance`:
/// `at` picks one value out of each of its four arrays.
fn summary_close(
  got : @post.Summary,
  expected : GoldenSummary,
  at : (Json) -> Json raise,
  tolerance : Double,
) -> Bool raise {
  close(got.mean, number(at(expected.mean)), tolerance) &&
  close(got.q05, number(at(expected.q05)), tolerance) &&
  close(got.q50, number(at(expected.q50)), tolerance) &&
  close(got.q95, number(at(expected.q95)), tolerance)
}

///|
/// Element `i` of a JSON array.
fn item(value : Json, i : Int32) -> Json raise {
  guard value is Array(values) && i < values.length() else {
    fail("no element \{i}")
  }
  values[i]
}

///|
fn rows(values : Array[Array[Double]], column : Int32) -> Array[Double] {
  values.map(row => row[column])
}

///|
test "decompose and response_curve match decompose.json within 1e-10" {
  let golden : DecomposeGolden = @json.from_json(@json.parse(decompose_golden))
  let config = {
    n_knots: 4,
    fourier_order: 2,
    period: @testdata.weeks_per_year,
    max_lag: @model.MAX_LAG,
  }
  let data = spend_model(config)
  let params = @model.constrain(golden.theta, data)
  let parts = @post.decompose(params, data)
  assert_true(all_close(parts.baseline, golden.baseline, 1.0e-10))
  for i in 0..<data.n_channels() {
    assert_true(
      all_close(parts.contributions[i], rows(golden.contributions, i), 1.0e-10),
    )
    assert_true(
      close(
        @num.sum(parts.contributions[i]),
        golden.contribution_totals[i],
        1.0e-10,
      ),
    )
    let curve = @post.response_curve(params, data, i, golden.multipliers)
    assert_true(all_close(curve, golden.response_curves[i], 1.0e-10))
  }
}

///|
test "decompose and response_curve match channels.json within 1e-10, for every kind of channel" {
  for case_ in channel_cases() {
    let (data, expected) = case_
    let want = expected.decomposition
    let theta = expected.points[want.point].theta
    let params = @model.constrain(theta, data)
    let parts = @post.decompose(params, data)
    assert_true(all_close(parts.baseline, want.baseline, 1.0e-10))
    for i in 0..<data.n_channels() {
      assert_true(
        all_close(parts.contributions[i], rows(want.contributions, i), 1.0e-10),
      )
      assert_true(
        close(
          @num.sum(parts.contributions[i]),
          want.contribution_totals[i],
          1.0e-10,
        ),
      )
      let curve = @post.response_curve(params, data, i, want.multipliers)
      assert_true(all_close(curve, want.response_curves[i], 1.0e-10))
    }
  }
}

///|
test "results match results.json within 1e-10, NaN where it has null" {
  for case_ in results_cases() {
    let (data, expected) = case_
    let got = @post.results(expected.draws, data, expected.multipliers)
    let first = @model.constrain(expected.draws[0], data)
    let t = data.n_times()
    let c = data.n_channels()
    assert_eq(got.baseline.length(), t)
    assert_eq(got.contributions.length(), c)
    assert_eq(got.channels.length(), c)
    assert_true(
      summary_close(
        got.baseline_share,
        expected.baseline_share,
        v => v,
        1.0e-10,
      ),
    )
    for s in 0..<t {
      assert_true(
        summary_close(
          got.baseline[s],
          expected.baseline,
          v => item(v, s),
          1.0e-10,
        ),
      )
    }
    for i in 0..<c {
      assert_eq(got.contributions[i].length(), t)
      for s in 0..<t {
        assert_true(
          summary_close(
            got.contributions[i][s],
            expected.contributions,
            v => item(item(v, s), i),
            1.0e-10,
          ),
        )
      }
      let channel = got.channels[i]
      let at = v => item(v, i)
      assert_true(
        summary_close(channel.contribution, expected.contribution, at, 1.0e-10),
      )
      assert_true(summary_close(channel.roi, expected.roi, at, 1.0e-10))
      assert_true(summary_close(channel.share, expected.share, at, 1.0e-10))
      assert_true(
        summary_close(channel.marginal_roi, expected.marginal_roi, at, 1.0e-10),
      )
      assert_eq(channel.response_curve.length(), expected.multipliers.length())
      for k, summary in channel.response_curve {
        assert_true(
          summary_close(
            summary,
            expected.response_curves,
            v => item(item(v, i), k),
            1.0e-10,
          ),
        )
      }
      assert_true(
        close(
          @post.marginal_roi(first, data, i),
          number(expected.marginal_roi_first[i]),
          1.0e-10,
        ),
      )
    }
  }
}

///|
test "contributions sum to the channel total, which is ROI times spend in KPI units" {
  for case_ in results_cases() {
    let (data, expected) = case_
    for theta in expected.draws {
      let params = @model.constrain(theta, data)
      let parts = @post.decompose(params, data)
      for i in 0..<data.n_channels() {
        let total = @post.channel_total(params, data, i)
        assert_true(
          @num.within(@num.sum(parts.contributions[i]), total, 1.0e-12),
        )
        assert_true(
          @num.within(params.share[i] * data.kpi_total, total, 1.0e-12),
        )
        if data.spend_total[i] > 0.0 {
          assert_true(
            @num.within(
              params.roi[i] * data.spend_total[i] / data.kpi_value,
              total,
              1.0e-12,
            ),
          )
        } else {
          assert_true(params.roi[i].is_nan())
          assert_true(@post.marginal_roi(params, data, i).is_nan())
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
    let parts = @post.decompose(params, data)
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
        let scaled = (fit - data.y_mean) / data.y_std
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
    let params = @model.constrain(expected.draws[0], data)
    for i in 0..<data.n_channels() {
      let curve = @post.response_curve(params, data, i, [0.0, 1.0])
      assert_eq(curve[0], 0.0)
      assert_true(
        @num.within(curve[1], @post.channel_total(params, data, i), 1.0e-12),
      )
    }
  }
}

///|
test "marginal_roi is the slope of the response curve at 1, in value per spend" {
  for case_ in results_cases() {
    let (data, expected) = case_
    let params = @model.constrain(expected.draws[1], data)
    for i in 0..<data.n_channels() {
      guard data.spend_total[i] > 0.0 else { continue }
      let h = 1.0e-5
      let curve = @post.response_curve(params, data, i, [1.0 - h, 1.0 + h])
      let slope = (curve[1] - curve[0]) / (2.0 * h)
      let expected_roi = slope * data.kpi_value / data.spend_total[i]
      assert_true(
        @num.within(@post.marginal_roi(params, data, i), expected_roi, 1.0e-7),
      )
      if data.is_rf[i] {
        assert_true(
          @num.within(
            @post.marginal_roi(params, data, i),
            params.roi[i],
            1.0e-12,
          ),
        )
      }
    }
  }
}

///|
test "results raises on a draw of the wrong length" {
  let (data, expected) = results_cases()[0]
  let short = [expected.draws[0], FixedArray::make(3, 0.0)]
  let raised = try {
    let _ = @post.results(short, data, expected.multipliers)
    false
  } catch {
    ThetaLength(..) => true
  }
  assert_true(raised)
}

///|
test "results of no draw are NaN, with the shape of the data" {
  let (data, expected) = results_cases()[1]
  let got = @post.results([], data, expected.multipliers)
  assert_eq(got.baseline.length(), data.n_times())
  assert_true(got.baseline[0].mean.is_nan())
  assert_true(got.channels[0].roi.q50.is_nan())
  assert_true(got.baseline_share.q50.is_nan())
  assert_eq(got.channels[0].response_curve.length(), 5)
}

///|
test "the baseline share is the baseline over baseline and contributions" {
  assert_eq(@post.baseline_share([3.0, 1.0], [1.0, 3.0]), 0.5)
  assert_eq(@post.baseline_share([-1.0, 0.0], [2.0]), -1.0)
  assert_eq(@post.baseline_share([2.0], []), 1.0)
}

///|
test "results give every point of a response curve, the first included" {
  let (data, expected) = results_cases()[1]
  let got = @post.results(expected.draws, data, [1.0, 0.0])
  for channel in got.channels {
    // At a multiplier of 1 the curve is the channel's total contribution.
    let at_one = channel.response_curve[0]
    let total = channel.contribution
    assert_true(@num.within(at_one.mean, total.mean, 1.0e-12))
    assert_true(@num.within(at_one.q05, total.q05, 1.0e-12))
    assert_true(@num.within(at_one.q95, total.q95, 1.0e-12))
    assert_eq(channel.response_curve[1].mean, 0.0)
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
  assert_true(data.is_rf[rf] && data.media[rf][0] > 0.0)
  let parts = @post.decompose(@model.constrain(expected.draws[0], data), data)
  assert_true(
    @num.within(parts.contributions[rf][0], parts.contributions[rf][t], 1.0e-12),
  )
}

///|
test "marginal_roi is in currency per currency whatever a unit of the KPI is worth" {
  let (_, expected) = results_cases()[1]
  let dataset = @testdata.Dataset::parse(@testdata.weekly_mixed_fixture)
  let config = to_config(expected.config)
  let unit = dataset.model(config)
  let valued = { ..dataset, kpi_value: Some(4.0), }.model(config)
  assert_eq(valued.kpi_value, 4.0)
  let theta = expected.draws[0]
  let at_unit = @model.constrain(theta, unit)
  let at_value = @model.constrain(theta, valued)
  for i in 0..<unit.n_channels() {
    guard unit.spend_total[i] > 0.0 else { continue }
    assert_true(
      @num.within(
        @post.marginal_roi(at_value, valued, i),
        @post.marginal_roi(at_unit, unit, i),
        1.0e-12,
      ),
    )
  }
}
