///|
test "the decomposition of a geo model is the sum over the geos of the model's own" {
  for case_ in geo_cases() {
    let (dataset, golden) = case_
    let model = dataset.model()
    guard model is Geo(data) else { fail("not a model of geos") }
    let t = data.n_times()
    let over_geos = (values : FixedArray[Double], s : Int32) => {
      let mut sum = 0.0
      for g in 0..<data.n_geos() {
        sum += values[g * t + s]
      }
      sum
    }
    for theta in golden.draws {
      let parts = @post.Source::new(model).draw(theta).decompose()
      let baseline = @model.geo_baseline(theta, data)
      let contributions = @model.geo_contributions(theta, data)
      for s in 0..<t {
        assert_true(
          @num.within(parts.baseline[s], over_geos(baseline, s), 1.0e-12),
        )
        for i, series in parts.contributions {
          let want = over_geos(contributions[i], s)
          assert_true(@num.within(series[s], want, 1.0e-12))
        }
      }
    }
  }
}

///|
test "the contributions of a geo model sum to the ROI times the spend, its curve at 1" {
  for case_ in geo_cases() {
    let (dataset, golden) = case_
    let model = dataset.model()
    let source = @post.Source::new(model)
    guard model is Geo(data) else { fail("not a model of geos") }
    for theta in golden.draws {
      let params = @model.geo_constrain(theta, data)
      let draw = source.draw(theta)
      let marginal = marginal_rois(theta, model)
      let parts = draw.decompose()
      for i, series in parts.contributions {
        let total = params.roi[i] *
          data.spec.spend_total[i] /
          data.spec.kpi_value
        assert_true(@num.within(@num.sum(series), total, 1.0e-12))
        assert_true(@num.within(draw.channel_total(i), total, 1.0e-12))
        let h = 1.0e-5
        let curve = draw.response_curve(i, [0.0, 1.0, 1.0 - h, 1.0 + h])
        assert_eq(curve[0], 0.0)
        assert_true(@num.within(curve[1], total, 1.0e-12))
        let slope = (curve[3] - curve[2]) /
          (2.0 * h) *
          data.spec.kpi_value /
          data.spec.spend_total[i]
        assert_true(@num.within(marginal[i], slope, 1.0e-7))
      }
    }
  }
}

///|
test "over the whole data a span and the period curves of a geo model are the run's" {
  for case_ in geo_cases() {
    let (dataset, golden) = case_
    let model = dataset.model()
    let kpi = country_kpi(dataset)
    let spend = country_spend(dataset)
    let t = kpi.length()
    let one = [golden.draws[0]]
    let run = @post.results(one, model, golden.period_multipliers)
    let spans = @post.spans(one, model, kpi, spend, [(0, t), (8, 6)])
    let everywhere = Array::makei(t, s => s)
    let whole = @post.period_curves(
      one,
      model,
      spend,
      everywhere,
      golden.period_multipliers,
    )
    assert_eq(whole.length(), run.channels.length())
    for i, channel in run.channels {
      let total = channel.contribution.mean
      assert_true(
        @num.within(spans[0].channels[i].contribution.mean, total, 1.0e-12),
      )
      assert_true(
        @num.within(spans[0].channels[i].activity.mean, total, 1.0e-12),
      )
      assert_true(
        @num.within(spans[0].channels[i].roi.mean, channel.roi.mean, 1.0e-12),
      )
      // With gaps a span's share is of the recorded periods, the run's of all of them.
      if dataset.recorded.is_empty() {
        assert_true(
          @num.within(
            spans[0].channels[i].share.mean,
            channel.share.mean,
            1.0e-12,
          ),
        )
      }
      assert_eq(whole[i].boundary, 1.0)
      for k, point in whole[i].curve {
        let want = channel.response_curve[k].mean
        assert_true(@num.within(point.mean, want, 1.0e-11))
      }
      // Multiplier 1 is the third of the golden's.
      assert_eq(golden.period_multipliers[2], 1.0)
      assert_true(
        @num.within(
          whole[i].marginal[2].mean,
          channel.marginal_roi.mean,
          1.0e-11,
        ),
      )
    }
    let weeks = [8, 9, 10, 11, 12, 13]
    let some = @post.period_curves(one, model, spend, weeks, [0.0, 1.0])
    assert_true(some.length() >= 2)
    for curve in some {
      assert_eq(curve.curve[0].mean, 0.0)
      let activity = spans[1].channels[curve.channel].activity.mean
      assert_true(@num.within(curve.curve[1].mean, activity, 1.0e-10))
    }
  }
}

///|
test "a reallocation of a geo model reads each channel's response curve, per geo and national alike" {
  let (dataset, golden) = geo_cases()[1]
  let model = dataset.model()
  let one = [golden.draws[0]]
  let got = @post.reallocate(one, model, steps=50)
  let draw = @post.Source::new(model).draw(golden.draws[0])
  for i, after in got.contribution_after {
    let multiplier = got.spend_after[i] / got.spend_before[i]
    let want = draw.response_curve(i, [multiplier])[0]
    assert_true(@num.within(after.mean, want, 1.0e-12))
  }
  assert_true(got.uplift.mean > 0.0)
}

///|
/// Every number of the results of `model`, one after another.
fn numbers(results : @post.Results) -> Array[Double] {
  let summaries = [
    ..results.baseline,
    ..results.contributions.flatten(),
    results.baseline_share,
  ]
  for channel in results.channels {
    summaries.append(
      [
        channel.contribution,
        channel.roi,
        channel.share,
        channel.marginal_roi,
        ..channel.response_curve,
      ],
    )
  }
  summaries.map(s => [s.mean, s.q05, s.q50, s.q95]).flatten()
}

///|
test "a dataset of one geo gives the national results bit for bit" {
  let (national, expected) = results_cases()[0]
  let dataset = @testdata.Dataset::parse(@testdata.weekly_3ch_fixture)
  let config = to_config(expected.config)
  let per_geo = (series : Array[FixedArray[Double]]) => {
    series.map(x => @model.GeoSeries::PerGeo([x]))
  }
  let base = @model.base_design(dataset.kpi.length(), config, [])
  let model = @model.build_geo_model(
    [dataset.kpi],
    [3.7],
    per_geo(dataset.spend),
    base,
    config.max_lag,
    dataset.spend.map(_ => @model.Channel::new()),
    media=per_geo(dataset.spend),
    controls=per_geo(dataset.controls),
    coef_sd=national.spec.coef_sd,
  )
  let of = (model : @model.Model) => {
    numbers(@post.results(expected.draws, model, expected.multipliers))
  }
  assert_eq(of(model), of(National(national)))
  guard model is National(one) else { fail("one geo is not a national model") }
  let horizon = 6
  let (future_base, _) = @post.future_base_design(
    dataset.kpi.length(),
    config,
    horizon,
    dataset.controls.map(x => Nationwide(x)),
    [],
  )
  let media = dataset.spend.map(x => FixedArray::makei(horizon, h => x[h]))
  let ahead = data => {
    let { ratio, effective_draws, .. } = @post.next_move(
      expected.draws,
      data,
      future_base,
      media,
      seed=5UL,
    )
    (ratio, effective_draws)
  }
  assert_eq(ahead(one), ahead(national))
}

///|
test "the baseline of a plan of geos takes a national control's plan and refuses one of a control per geo" {
  let config = to_config(geo_cases()[0].1.config)
  let per_geo : @model.GeoSeries = PerGeo([[1.0, 2.0, 3.0], [2.0, 3.0, 4.0]])
  let national : @model.GeoSeries = Nationwide([0.0, 1.0, 2.0])
  let design = (horizon, planned) => {
    Ok(
      @post.future_base_design(3, config, horizon, [per_geo, national], planned),
    ) catch {
      error => Err(error)
    }
  }
  guard design(2, [None, Some([1.0, 2.0])]) is Ok((base, assumed)) else {
    fail("the plan of a national control was refused")
  }
  assert_eq(assumed, [0])
  let k = base.length()
  assert_eq(base[k - 2], [0.0, 0.0])
  let want = @transform.standardize_like([1.0, 2.0], [0.0, 1.0, 2.0])
  assert_eq(base[k - 1], want)
  assert_true(design(2, [Some([1.0, 2.0])]) is Err(ControlPlan(control=0)))
  assert_true(design(2, [None, Some([1.0])]) is Err(ControlPlan(control=1)))
  assert_true(design(2, [None, None, None]) is Err(ControlPlan(control=2)))
  assert_true(design(-1, []) is Err(Horizon(horizon=-1)))
}

///|
test "a geo model's results refuse a short draw, and periods past those of a geo" {
  let (dataset, golden) = geo_cases()[0]
  let model = dataset.model()
  let kpi = country_kpi(dataset)
  let spend = country_spend(dataset)
  let t = kpi.length()
  let short = [FixedArray::make(3, 0.0)]
  let raised = try {
    let _ = @post.results(short, model, [1.0])
    false
  } catch {
    @model.ThetaLength(expected~, got=3) => expected == model.n_params()
    _ => false
  }
  assert_true(raised)
  // The model holds geos x periods values; a span and a set count periods.
  let one = [golden.draws[0]]
  let spans = Ok(@post.spans(one, model, kpi, spend, [(t, 1)])) catch {
    e => Err(e)
  }
  assert_true(spans is Err(@post.Segment(first~, days=1)) && first == t)
  let curves = Ok(@post.period_curves(one, model, spend, [t], [1.0])) catch {
    e => Err(e)
  }
  assert_true(curves is Err(@post.PeriodSet(period~)) && period == t)
  let c = spend.length()
  let media = Array::make(c, FixedArray::make(1, 1.0))
  let plan = Ok(@post.forecast(one, model, [[1.0]], media)) catch {
    e => Err(e)
  }
  assert_true(plan is Err(@post.BaseColumns(got=1, ..)))
}
