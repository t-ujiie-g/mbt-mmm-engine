///|
/// What funnel.json holds of a model's results at its first point.
#derive(FromJson)
priv struct FunnelResults {
  points : Array[FunnelTheta]
  baseline : Array[Double]
  contributions : Array[Array[Double]]
  multipliers : FixedArray[Double]
  response_curves : Array[Array[Double]]
  marginal_roi : Array[Json]
}

///|
#derive(FromJson)
priv struct FunnelTheta {
  theta : FixedArray[Double]
}

///|
test "the parts and curves of a full funnel's models match funnel.json within 1e-10" {
  for case_ in @testdata.funnel_cases() {
    let want : FunnelResults = @json.from_json(case_.golden)
    let theta = want.points[0].theta
    let draw = @post.Source::new(case_.model).draw(theta)
    let marginal = marginal_rois(theta, case_.model)
    let parts = draw.decompose()
    assert_true(@testdata.all_within(parts.baseline, want.baseline, 1.0e-10))
    assert_eq(parts.contributions.length(), want.contributions.length())
    for i, contribution in want.contributions {
      assert_true(
        @testdata.all_within(parts.contributions[i], contribution, 1.0e-10),
      )
      let curve = draw.response_curve(i, want.multipliers)
      assert_true(@testdata.all_within(curve, want.response_curves[i], 1.0e-10))
      assert_true(close(marginal[i], number(want.marginal_roi[i]), 1.0e-10))
    }
  }
}

///|
/// geo_small with its `kinds` of channels, media before the KPI, and a frequency
/// of 1 wherever a channel is active.
fn seen_once(
  dataset : @testdata.GeoDataset,
  kinds : Array[@model.Variable],
) -> @testdata.GeoDataset {
  {
    ..dataset,
    specs: kinds.map(kind => {
      match kind {
        Linear => { "variable": "linear" }
        ReachFrequency => { "variable": "reach_frequency" }
        Media => {}
      }
    }),
    frequency: dataset.media.map(x => Some(once(x))),
  }
}

///|
fn once(series : @model.GeoSeries) -> @model.GeoSeries {
  @testdata.each_row(series, row => {
    row.map(x => if x > 0.0 { 1.0 } else { 0.0 })
  })
}

///|
fn assert_alike(
  got : Array[@post.Summary],
  want : Array[@post.Summary],
) -> Unit raise {
  assert_eq(got.length(), want.length())
  for i, s in want {
    let { mean, q05, q50, q95, } = got[i]
    assert_true(
      all_close([mean, q05, q50, q95], [s.mean, s.q05, s.q50, s.q95], 1.0e-10),
    )
  }
}

///|
test "a linear channel gives what reach at a constant frequency gives, in every result" {
  let whole = @testdata.GeoDataset::parse(@testdata.geo_small_fixture)
  let n = whole.kpi[0].length() - 6
  let config = @testdata.fixture_config(n - 10, @testdata.weeks_per_year)
  let after = {
    let last = (x : @model.GeoSeries) => {
      @testdata.each_row(x, row => FixedArray::makei(6, t => row[n + t]))
    }
    let actual : @post.Actual = {
      controls: whole.controls.map(last),
      media: whole.media.map(last),
      frequency: whole.media.map(x => once(last(x))),
    }
    actual
  }
  let dataset = whole.head(n).with_history(10)
  // A channel per geo and the national one are linear, or their twins; one saturates.
  let linear = seen_once(dataset, [Linear, Media, Linear]).model(config~)
  let twin = seen_once(dataset, [ReachFrequency, Media, ReachFrequency]).model(
    config~,
  )
  guard (linear, twin) is (Geo(data), Geo(twin_data)) else {
    fail("not models of geos")
  }
  let start = linear.quick_estimate(max_iterations=0).theta
  let draws = Array::makei(3, d => {
    start.mapi((i, v) => {
      v + 0.1 * (((i + 1) * (d + 2) * 7 % 11).to_double() - 5.0) / 5.0
    })
  })
  let twins = draws.map(theta => {
    let p = @model.geo_constrain(theta, data)
    @model.geo_unconstrain(
      {
        ..p,
        ec: p.ec.map(v => if v.is_nan() { 1.5 } else { v }),
        slope: [2.0, 1.0, 2.0],
      },
      twin_data,
    )
  })
  let results = @post.results(draws, linear, [0.0, 0.5, 2.0])
  let same = @post.results(twins, twin, [0.0, 0.5, 2.0])
  assert_true(
    all_close(FixedArray::from_array(numbers(results)), numbers(same), 1.0e-10),
  )
  for i in [0, 2] {
    assert_alike([results.channels[i].marginal_roi], [results.channels[i].roi])
  }
  let kpi = @model.GeoSeries::PerGeo(dataset.kpi).national()
  let spend = dataset.spend.map(x => x.national())
  let ranges = [(0, 88), (20, 9)]
  let spans = @post.spans(draws, linear, kpi, spend, ranges)
  for j, want in @post.spans(twins, twin, kpi, spend, ranges) {
    let of_spans = (value : (@post.SpanChannel) -> @post.Summary) => {
      assert_alike(spans[j].channels.map(value), want.channels.map(value))
    }
    of_spans(c => c.contribution)
    of_spans(c => c.activity)
  }
  let periods = Array::makei(12, t => 20 + t)
  let curves = @post.period_curves(draws, linear, spend, periods, [
    0.0, 1.0, 3.0,
  ])
  let want = @post.period_curves(twins, twin, spend, periods, [0.0, 1.0, 3.0])
  assert_eq(curves.length(), 3)
  for j, curve in curves {
    assert_alike(curve.curve, want[j].curve)
    assert_alike(curve.marginal, want[j].marginal)
  }
  let moved = @post.reallocate(draws, linear)
  let want = @post.reallocate(twins, twin)
  assert_eq(moved.steps_taken, want.steps_taken)
  assert_alike(moved.contribution_after, want.contribution_after)
  let held = @post.held_out(draws, linear, config, dataset.controls, after, 6)
  let want = @post.held_out(twins, twin, config, dataset.controls, after, 6)
  assert_true(
    @testdata.all_within(held, Array::from_fixed_array(want), 1.0e-10),
  )
}
