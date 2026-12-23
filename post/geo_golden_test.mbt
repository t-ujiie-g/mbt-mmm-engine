///|
#derive(FromJson)
priv struct GeoSpan {
  first : Int32
  periods : Int32
  kpi : Double
  spend : Array[Double]
  baseline : GoldenSummary
  contribution : GoldenSummary
  activity : GoldenSummary
  roi : GoldenSummary
  share : GoldenSummary
}

///|
#derive(FromJson)
priv struct GeoCurve {
  channel : Int32
  spend : Double
  boundary : Double
  curve : GoldenSummary
  marginal : GoldenSummary
}

///|
#derive(FromJson)
priv struct GeoTrialChannel {
  channel : Int32
  spend : Double
  boundary : Double
  multiplier : Double
  curve : GoldenSummary
  change : GoldenSummary
  marginal : GoldenSummary
}

///|
#derive(FromJson)
priv struct GeoTrial {
  multipliers : FixedArray[Double]
  channels : Array[GeoTrialChannel]
  total : GoldenSummary
  spend : Double
  tried : Double
}

///|
#derive(FromJson)
priv struct GeoPeriodSet {
  name : String
  periods : Array[Int32]
  channels : Array[GeoCurve]
  trial : GeoTrial
}

///|
#derive(FromJson)
priv struct GeoReallocation {
  name : String
  budget_asked : Double?
  lower : FixedArray[Double]?
  upper : FixedArray[Double]?
  budget : Double
  spend_before : Array[Double]
  spend_after : Array[Double]
  steps_taken : Array[Int32]
  contribution_before : GoldenSummary
  contribution_after : GoldenSummary
  roi_after : GoldenSummary
  total_before : GoldenSummary
  total_after : GoldenSummary
  uplift : GoldenSummary
}

///|
/// A forecast's plan, one row per period, and what it gives.
#derive(FromJson)
priv struct GeoForecast {
  name : String
  media : Array[Array[Double]]
  frequency : Array[Array[Double]]
  future_base : Array[Array[Double]]
  assumed : Array[Int32]
  controls_future : Array[Json]
  noise_seed : Json
  baseline : GoldenSummary
  contributions : GoldenSummary
  expected : GoldenSummary
  predicted : GoldenSummary?
  channel_totals : GoldenSummary
  uplift : GoldenSummary
  expected_total : GoldenSummary
  predicted_total : GoldenSummary?
}

///|
#derive(FromJson)
priv struct GeoPooled {
  members : Array[Int32]
  roi : GoldenSummary
}

///|
#derive(FromJson)
priv struct GeoHoldout {
  length : Int32
  draws : Array[FixedArray[Double]]
  fitted : Array[Double]
  metrics : GoldenMetrics
}

///|
#derive(FromJson)
priv struct GeoFit {
  fitted : Array[Double]
  in_sample : GoldenMetrics
  holdout : GeoHoldout
}

///|
#derive(FromJson)
priv struct GeoRun {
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
/// What geo_results.json holds for a dataset; `forecast_sigma_per_geo` is read
/// twice, once for its draws.
#derive(FromJson)
priv struct GeoCase {
  config : GoldenConfig
  draws : Array[FixedArray[Double]]
  kpi : Array[Double]
  spend : Array[Array[Double]]
  multipliers : FixedArray[Double]
  results : GeoRun
  pooled_roi : Array[GeoPooled]
  spans : Array[GeoSpan]
  period_multipliers : FixedArray[Double]
  period_sets : Array[GeoPeriodSet]
  reallocation : Array[GeoReallocation]
  forecast : Array[GeoForecast]
  forecast_sigma_per_geo : Json
  fit : GeoFit
}

///|
#derive(FromJson)
priv struct GeoResultsGolden {
  geo_small : GeoCase
  geo_skewed : GeoCase
}

///|
#derive(FromJson)
priv struct GeoDraws {
  draws : Array[FixedArray[Double]]
}

///|
/// Each geo dataset with its entry of geo_results.json.
fn geo_cases() -> Array[(@testdata.GeoDataset, GeoCase)] raise {
  let golden : GeoResultsGolden = @json.from_json(
    @json.parse(@testdata.geo_results_golden),
  )
  [
    (@testdata.GeoDataset::parse(@testdata.geo_small_fixture), golden.geo_small),
    (
      @testdata.GeoDataset::parse(@testdata.geo_skewed_fixture),
      golden.geo_skewed,
    ),
  ]
}

///|
/// The KPI of the country.
fn country_kpi(dataset : @testdata.GeoDataset) -> FixedArray[Double] {
  @model.GeoSeries::PerGeo(dataset.kpi).national()
}

///|
/// Each channel's spend in the country.
fn country_spend(dataset : @testdata.GeoDataset) -> Array[FixedArray[Double]] {
  dataset.spend.map(series => series.national())
}

///|
/// Column `i` of the rows of a golden.
fn column(values : Array[Array[Double]], i : Int32) -> FixedArray[Double] {
  FixedArray::from_array(rows(values, i))
}

///|
/// Whether every summary of `got` is that of `expected` at its index.
fn summaries_close(
  got : Array[@post.Summary],
  expected : GoldenSummary,
  tolerance : Double,
) -> Bool raise {
  guard expected.mean is Array(values) && values.length() == got.length() else {
    return false
  }
  for i, summary in got {
    guard summary_close(summary, expected, v => item(v, i), tolerance) else {
      return false
    }
  }
  true
}

///|
/// Whether `got`, a list of summaries per channel, is `expected`, a list per
/// period of a value per channel.
fn by_period_close(
  got : Array[Array[@post.Summary]],
  expected : GoldenSummary,
  tolerance : Double,
) -> Bool raise {
  for i, series in got {
    for t, summary in series {
      guard summary_close(
        summary,
        expected,
        v => item(item(v, t), i),
        tolerance,
      ) else {
        return false
      }
    }
  }
  true
}

///|
/// Checks the results of a run against `want`, within 1e-10.
fn check_results(got : @post.Results, want : GeoRun) -> Unit raise {
  assert_true(summaries_close(got.baseline, want.baseline, 1.0e-10))
  assert_true(by_period_close(got.contributions, want.contributions, 1.0e-10))
  assert_true(
    summary_close(got.baseline_share, want.baseline_share, whole, 1.0e-10),
  )
  let each = (value : (@post.ChannelResults) -> @post.Summary) => {
    got.channels.map(value)
  }
  assert_true(
    summaries_close(each(c => c.contribution), want.contribution, 1.0e-10),
  )
  assert_true(summaries_close(each(c => c.roi), want.roi, 1.0e-10))
  assert_true(summaries_close(each(c => c.share), want.share, 1.0e-10))
  assert_true(
    summaries_close(each(c => c.marginal_roi), want.marginal_roi, 1.0e-10),
  )
  for i, channel in got.channels {
    for k, summary in channel.response_curve {
      assert_true(
        summary_close(
          summary,
          want.response_curves,
          v => item(item(v, i), k),
          1.0e-10,
        ),
      )
    }
  }
}

///|
test "the results of a geo model match geo_results.json within 1e-10" {
  for case_ in geo_cases() {
    let (dataset, golden) = case_
    let model = dataset.model()
    let got = @post.results(golden.draws, model, golden.multipliers)
    assert_eq(got.baseline.length(), dataset.kpi[0].length())
    assert_eq(got.contributions.length(), dataset.spend.length())
    check_results(got, golden.results)
    for pooled in golden.pooled_roi {
      let roi = @post.pooled_roi(golden.draws, model, pooled.members)
      assert_true(summary_close(roi, pooled.roi, whole, 1.0e-10))
    }
  }
}

///|
/// Checks the results over the spans of `golden` against it: summaries within 1e-10, the KPI and
/// spend within 1e-12.
fn check_spans(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  kpi : FixedArray[Double],
  spend : Array[FixedArray[Double]],
  golden : Array[GeoSpan],
  mediators~ : Array[@post.Mediator] = [],
) -> Unit raise {
  let got = @post.spans(
    draws,
    model,
    kpi,
    spend,
    golden.map(s => (s.first, s.periods)),
    mediators~,
  )
  assert_eq(got.length(), golden.length())
  for j, want in golden {
    let found = got[j]
    assert_eq((found.first, found.periods), (want.first, want.periods))
    assert_true(@num.within(found.kpi, want.kpi, 1.0e-12))
    assert_true(all_close(found.spend, want.spend, 1.0e-12))
    assert_true(summary_close(found.baseline, want.baseline, whole, 1.0e-10))
    assert_true(
      summaries_close(
        found.channels.map(c => c.contribution),
        want.contribution,
        1.0e-10,
      ),
    )
    assert_true(
      summaries_close(
        found.channels.map(c => c.activity),
        want.activity,
        1.0e-10,
      ),
    )
    assert_true(
      summaries_close(found.channels.map(c => c.roi), want.roi, 1.0e-10),
    )
    assert_true(
      summaries_close(found.channels.map(c => c.share), want.share, 1.0e-10),
    )
  }
}

///|
test "the spans of a geo model match geo_results.json within 1e-10, KPI and spend within 1e-12" {
  for case_ in geo_cases() {
    let (dataset, golden) = case_
    let kpi = country_kpi(dataset)
    let spend = country_spend(dataset)
    assert_true(all_close(kpi, golden.kpi, 1.0e-12))
    for i, series in spend {
      assert_true(all_close(series, rows(golden.spend, i), 1.0e-12))
    }
    check_spans(golden.draws, dataset.model(), kpi, spend, golden.spans)
  }
}

///|
/// Checks the curves and the trial over each set of periods against it: summaries within 1e-10, the
/// spend within 1e-12.
fn check_period_sets(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  spend : Array[FixedArray[Double]],
  multipliers : FixedArray[Double],
  sets : Array[GeoPeriodSet],
  mediators~ : Array[@post.Mediator] = [],
) -> Unit raise {
  for set in sets {
    let got = @post.period_curves(
      draws,
      model,
      spend,
      set.periods,
      multipliers,
      mediators~,
    )
    assert_eq(got.length(), set.channels.length(), msg=set.name)
    for j, want in set.channels {
      let found = got[j]
      assert_eq(found.channel, want.channel)
      assert_true(@num.within(found.spend, want.spend, 1.0e-12))
      assert_true(@num.within(found.boundary, want.boundary, 1.0e-12))
      assert_true(summaries_close(found.curve, want.curve, 1.0e-10))
      assert_true(summaries_close(found.marginal, want.marginal, 1.0e-10))
    }
    let trial = @post.period_trial(
      draws,
      model,
      spend,
      set.periods,
      set.trial.multipliers,
      mediators~,
    )
    assert_eq(trial.channels.length(), set.trial.channels.length())
    for j, want in set.trial.channels {
      let found = trial.channels[j]
      assert_eq(
        (found.channel, found.multiplier),
        (want.channel, want.multiplier),
      )
      assert_true(@num.within(found.spend, want.spend, 1.0e-12))
      assert_true(@num.within(found.boundary, want.boundary, 1.0e-12))
      assert_true(summary_close(found.curve, want.curve, whole, 1.0e-10))
      assert_true(summary_close(found.change, want.change, whole, 1.0e-10))
      assert_true(summary_close(found.marginal, want.marginal, whole, 1.0e-10))
    }
    assert_true(summary_close(trial.total, set.trial.total, whole, 1.0e-10))
    assert_true(@num.within(trial.spend, set.trial.spend, 1.0e-12))
    assert_true(@num.within(trial.tried, set.trial.tried, 1.0e-12))
  }
}

///|
test "the period curves and trials of a geo model match geo_results.json within 1e-10, spend within 1e-12" {
  for case_ in geo_cases() {
    let (dataset, golden) = case_
    let model = dataset.model()
    let spend = country_spend(dataset)
    check_period_sets(
      golden.draws,
      model,
      spend,
      golden.period_multipliers,
      golden.period_sets,
    )
  }
}

///|
/// Checks the reallocation `want` asks for against it: steps equal, spend within 1e-12, summaries
/// within 1e-10.
fn check_reallocation(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  want : GeoReallocation,
  mediators~ : Array[@post.Mediator] = [],
) -> Unit raise {
  let got = @post.reallocate(
    draws,
    model,
    budget?=want.budget_asked,
    lower?=want.lower,
    upper?=want.upper,
    mediators~,
  )
  assert_eq(got.steps_taken, FixedArray::from_array(want.steps_taken))
  assert_true(@num.within(got.budget, want.budget, 1.0e-12))
  assert_true(all_close(got.spend_before, want.spend_before, 1.0e-12))
  assert_true(all_close(got.spend_after, want.spend_after, 1.0e-12))
  assert_true(
    summaries_close(got.contribution_before, want.contribution_before, 1.0e-10),
  )
  assert_true(
    summaries_close(got.contribution_after, want.contribution_after, 1.0e-10),
  )
  assert_true(summaries_close(got.roi_after, want.roi_after, 1.0e-10))
  assert_true(
    summary_close(got.total_before, want.total_before, whole, 1.0e-10),
  )
  assert_true(summary_close(got.total_after, want.total_after, whole, 1.0e-10))
  assert_true(summary_close(got.uplift, want.uplift, whole, 1.0e-10))
}

///|
test "the reallocation of a geo model matches geo_results.json: steps equal, spend within 1e-12, summaries within 1e-10" {
  for case_ in geo_cases() {
    let (dataset, golden) = case_
    let model = dataset.model()
    assert_eq(golden.reallocation.map(r => r.name), ["defaults", "wider"])
    for want in golden.reallocation {
      check_reallocation(golden.draws, model, want)
    }
  }
}

///|
/// Checks the forecast of the plan of `want` against it: the baseline columns
/// within 1e-12, the summaries within 1e-10.
fn check_forecast(
  want : GeoForecast,
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  n_times : Int32,
  controls : Array[@model.GeoSeries],
  config : GoldenConfig,
) -> Unit raise {
  let c = want.media[0].length()
  let planned : Array[FixedArray[Double]?] = want.controls_future.map(series => {
    if series is Null {
      None
    } else {
      Some(@json.from_json(series))
    }
  })
  let (base, assumed) = @post.geo_future_base_design(
    n_times,
    to_config(config),
    want.media.length(),
    controls,
    planned,
  )
  assert_eq(assumed, want.assumed)
  for j, series in base {
    assert_true(all_close(series, rows(want.future_base, j), 1.0e-12))
  }
  let noise_seed : UInt64? = match want.noise_seed {
    Number(seed, ..) => Some(seed.to_uint64())
    _ => None
  }
  let got = @post.forecast(
    draws,
    model,
    base,
    Array::makei(c, i => column(want.media, i)),
    frequency=Array::makei(c, i => column(want.frequency, i)),
    noise_seed?,
  )
  assert_true(summaries_close(got.baseline, want.baseline, 1.0e-10))
  assert_true(by_period_close(got.contributions, want.contributions, 1.0e-10))
  assert_true(summaries_close(got.expected, want.expected, 1.0e-10))
  assert_true(summaries_close(got.channel_totals, want.channel_totals, 1.0e-10))
  assert_true(summary_close(got.uplift, want.uplift, whole, 1.0e-10))
  assert_true(
    summary_close(got.expected_total, want.expected_total, whole, 1.0e-10),
  )
  match (got.predicted, got.predicted_total) {
    (Some(predicted), Some(total)) => {
      assert_true(summaries_close(predicted, want.predicted.unwrap(), 1.0e-10))
      assert_true(
        summary_close(total, want.predicted_total.unwrap(), whole, 1.0e-10),
      )
    }
    (None, None) => assert_true(want.predicted is None && noise_seed is None)
    _ => fail("the predicted KPI and its total go together")
  }
}

///|
test "the forecasts of a geo model match geo_results.json, with one sigma and with one per geo" {
  for case_ in geo_cases() {
    let (dataset, golden) = case_
    assert_eq(golden.forecast.map(f => f.name), [
      "controls_at_mean", "controls_planned",
    ])
    let check = (
      want : GeoForecast,
      draws : Array[FixedArray[Double]],
      model : @model.Model,
    ) => {
      let n_times = dataset.kpi[0].length()
      check_forecast(
        want,
        draws,
        model,
        n_times,
        dataset.controls,
        golden.config,
      )
    }
    for want in golden.forecast {
      check(want, golden.draws, dataset.model())
    }
    let want : GeoForecast = @json.from_json(golden.forecast_sigma_per_geo)
    let kept : GeoDraws = @json.from_json(golden.forecast_sigma_per_geo)
    check(want, kept.draws, dataset.model(sigma_per_geo=true))
  }
}

///|
test "the fit of a geo model and its holdout match geo_results.json within 1e-10" {
  for case_ in geo_cases() {
    let (dataset, golden) = case_
    let kpi = country_kpi(dataset)
    let fitted = @post.fitted(golden.draws, dataset.model())
    assert_true(all_close(fitted, golden.fit.fitted, 1.0e-10))
    assert_true(
      metrics_close(
        @post.fit_metrics(kpi, fitted),
        golden.fit.in_sample,
        1.0e-10,
      ),
    )
    let want = golden.fit.holdout
    let t = kpi.length()
    let h = @post.holdout_length(t)
    assert_eq(h, want.length)
    let train = dataset.head(t - h)
    let config = to_config(golden.config)
    let held = @post.held_out(
      want.draws,
      train.model(config~),
      config,
      train.controls,
      actual_after(dataset, t - h),
      h,
    )
    assert_true(all_close(held, want.fitted, 1.0e-10))
    let metrics = @post.fit_metrics(after(kpi, t - h), held)
    assert_true(metrics_close(metrics, want.metrics, 1.0e-10))
  }
}

///|
/// What happened in each geo of `dataset` from period `n` on.
fn actual_after(dataset : @testdata.GeoDataset, n : Int32) -> @post.Actual {
  let later = (series : @model.GeoSeries) => {
    @testdata.each_row(series, row => after(row, n))
  }
  {
    controls: dataset.controls.map(later),
    media: dataset.media.map(later),
    frequency: dataset.frequency.map(series => {
      series.map_or(Nationwide([]), later)
    }),
  }
}

///|
test "a held-out control per capita is read as the model reads it" {
  let dataset = @testdata.GeoDataset::parse(@testdata.geo_small_fixture)
  let n = dataset.kpi[0].length() - 6
  let config = @testdata.fixture_config(n, @testdata.weeks_per_year)
  let held = (dataset : @testdata.GeoDataset) => {
    let train = dataset.head(n)
    let model = train.model()
    @post.held_out(
      [FixedArray::make(model.n_params(), 0.0)],
      model,
      config,
      train.controls,
      actual_after(dataset, n),
      6,
      per_capita=dataset.per_capita,
    )
  }
  guard dataset.controls[0] is PerGeo(rows) else { fail("not per geo") }
  let counts : @model.GeoSeries = PerGeo(
    rows.mapi((g, row) => row.map(x => x * dataset.population[g])),
  )
  let per_capita = {
    ..dataset,
    controls: [counts, dataset.controls[1]],
    per_capita: [true, false],
  }
  assert_true(
    all_close(held(per_capita), Array::from_fixed_array(held(dataset)), 1.0e-12),
  )
}

///|
test "held-out periods that do not fit the model are refused" {
  let dataset = @testdata.GeoDataset::parse(@testdata.geo_skewed_fixture)
  let n = dataset.kpi[0].length() - 6
  let train = dataset.head(n)
  let model = train.model()
  let config = @testdata.fixture_config(n, @testdata.weeks_per_year)
  let draws = [FixedArray::make(model.n_params(), 0.0)]
  let actual = actual_after(dataset, n)
  let refused = (
    actual : @post.Actual,
    draws : Array[FixedArray[Double]],
    horizon : Int32,
  ) => {
    try {
      @post.held_out(draws, model, config, train.controls, actual, horizon)
      |> ignore
      None
    } catch {
      error => Some(error)
    }
  }
  assert_true(refused(actual, draws, 6) is None)
  assert_true(refused(actual, [], 6) is Some(@post.NoDraws))
  assert_true(refused(actual, draws, -1) is Some(@post.Horizon(horizon=-1)))
  assert_true(refused(actual, draws, 5) is Some(@post.ControlPlan(control=0)))
  let one = [actual.controls[0]]
  assert_true(
    refused({ ..actual, controls: one, }, draws, 6)
    is Some(@post.ControlPlan(control=1)),
  )
  assert_true(
    refused({ ..actual, media: [], }, draws, 6)
    is Some(@post.MediaPlan(channel=0)),
  )
  let national : @model.GeoSeries = Nationwide(FixedArray::make(6, 1.0))
  let with_first = (all : Array[@model.GeoSeries], i : Int32, series) => {
    all.mapi((j, own) => if j == i { series } else { own })
  }
  let nationwide = national_channels(model)
  let per_geo = [0, 1, 2, 3].iter().find_first(i => !nationwide[i]).unwrap()
  assert_true(
    refused(
      { ..actual, media: with_first(actual.media, per_geo, national), },
      draws,
      6,
    )
    is Some(@post.MediaPlan(channel=i)) &&
    i == per_geo,
  )
  let negative = @testdata.each_row(actual.media[per_geo], row => {
    row.map(x => -1.0 - x)
  })
  assert_true(
    refused(
      { ..actual, media: with_first(actual.media, per_geo, negative), },
      draws,
      6,
    )
    is Some(@post.MediaPlan(channel=i)) &&
    i == per_geo,
  )
  let rf = model.spec().is_rf.iter().take_while(x => !x).count()
  assert_true(
    refused({ ..actual, frequency: [], }, draws, 6)
    is Some(@post.FrequencyPlan(channel=i)) &&
    i == rf,
  )
  assert_true(
    refused(
      {
        ..actual,
        frequency: with_first(
          actual.frequency,
          rf,
          @testdata.each_row(actual.frequency[rf], row => row.map(_ => -1.0)),
        ),
      },
      draws,
      6,
    )
    is Some(@post.FrequencyPlan(channel=i)) &&
    i == rf,
  )
}

///|
/// Which channels of a model of geos are national.
fn national_channels(model : @model.Model) -> FixedArray[Bool] raise {
  guard model is Geo(data) else { fail("not a model of geos") }
  data.national
}
