// What the goldens of the results hold, and the checks of a result against them.

///|
/// The summaries of one quantity: four values, or arrays of the same shape, null
/// where a value is not a number.
#derive(FromJson)
priv struct GoldenSummary {
  mean : Json
  q05 : Json
  q50 : Json
  q95 : Json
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
/// The summaries at index `i` of each of the four arrays.
fn GoldenSummary::at(self : GoldenSummary, i : Int32) -> GoldenSummary raise {
  {
    mean: item(self.mean, i),
    q05: item(self.q05, i),
    q50: item(self.q50, i),
    q95: item(self.q95, i),
  }
}

///|
/// The number of summaries in the arrays.
fn GoldenSummary::length(self : GoldenSummary) -> Int32 raise {
  guard self.mean is Array(values) else { fail("not an array of summaries") }
  values.length()
}

///|
/// Whether `got` is the single summary `expected`.
fn summary_close(
  got : @post.Summary,
  expected : GoldenSummary,
  tolerance : Double,
) -> Bool raise {
  close(got.mean, number(expected.mean), tolerance) &&
  close(got.q05, number(expected.q05), tolerance) &&
  close(got.q50, number(expected.q50), tolerance) &&
  close(got.q95, number(expected.q95), tolerance)
}

///|
/// Whether every summary of `got` is that of `expected` at its index.
fn summaries_close(
  got : Array[@post.Summary],
  expected : GoldenSummary,
  tolerance : Double,
) -> Bool raise {
  guard got.length() == expected.length() else { return false }
  for i, summary in got {
    guard summary_close(summary, expected.at(i), tolerance) else {
      return false
    }
  }
  true
}

///|
/// Whether every row of `got` is that of `expected` at its index.
fn rows_close(
  got : Array[Array[@post.Summary]],
  expected : GoldenSummary,
  tolerance : Double,
) -> Bool raise {
  guard got.length() == expected.length() else { return false }
  for i, row in got {
    guard summaries_close(row, expected.at(i), tolerance) else { return false }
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
  let n = expected.length()
  guard got.iter().all(series => series.length() == n) else { return false }
  let by_period = Array::makei(n, t => got.map(series => series[t]))
  rows_close(by_period, expected, tolerance)
}

///|
test "a result with nothing in it, or cut short, is not close to a golden" {
  let one = @post.summarize([1.0])
  let table = (json : Json) => {
    ({ mean: json, q05: json, q50: json, q95: json, } : GoldenSummary)
  }
  let golden = table([[1.0, 1.0], [1.0, 1.0], [1.0, 1.0]])
  let full = [[one, one, one], [one, one, one]]
  assert_true(by_period_close(full, golden, 0.0))
  assert_false(by_period_close([], golden, 0.0))
  assert_false(by_period_close([[one, one, one]], golden, 0.0))
  assert_false(by_period_close([[one, one], [one, one]], golden, 0.0))
  assert_false(by_period_close([[one, one, one], [one, one]], golden, 0.0))
  assert_true(by_period_close([], table([[], []]), 0.0))
  let rows = [[one, one], [one, one], [one, one]]
  assert_true(rows_close(rows, golden, 0.0))
  assert_false(rows_close([], golden, 0.0))
  assert_false(rows_close([[one, one], [one, one]], golden, 0.0))
  assert_false(rows_close([[one], [one], [one]], golden, 0.0))
  assert_false(summaries_close([], table([1.0]), 0.0))
}

///|
#derive(FromJson)
priv struct GoldenResults {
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
/// Checks the results of a run against `want`, within 1e-10.
fn check_results(got : @post.Results, want : GoldenResults) -> Unit raise {
  assert_true(summaries_close(got.baseline, want.baseline, 1.0e-10))
  assert_true(by_period_close(got.contributions, want.contributions, 1.0e-10))
  assert_true(summary_close(got.baseline_share, want.baseline_share, 1.0e-10))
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
  let curves = got.channels.map(c => c.response_curve)
  assert_true(rows_close(curves, want.response_curves, 1.0e-10))
}

///|
#derive(FromJson)
priv struct GoldenPooled {
  members : Array[Int32]
  roi : GoldenSummary
}

///|
#derive(FromJson)
priv struct GoldenSpan {
  first : Int32
  periods : Int32
  kpi : Json
  spend : Array[Double]
  baseline : GoldenSummary
  contribution : GoldenSummary
  activity : GoldenSummary
  roi : GoldenSummary
  share : GoldenSummary
}

///|
/// Checks the results over the spans of `golden` against it: summaries within 1e-10, the KPI and
/// spend within 1e-12.
fn check_spans(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  kpi : FixedArray[Double],
  spend : Array[FixedArray[Double]],
  golden : Array[GoldenSpan],
  mediators~ : Array[@post.Mediator] = [],
) -> Unit raise {
  let ranges = golden.map(s => (s.first, s.periods))
  let got = @post.spans(draws, model, kpi, spend, ranges, mediators~)
  assert_eq(got.length(), golden.length())
  for j, want in golden {
    let found = got[j]
    assert_eq((found.first, found.periods), (want.first, want.periods))
    assert_true(close(found.kpi, number(want.kpi), 1.0e-12))
    assert_true(all_close(found.spend, want.spend, 1.0e-12))
    assert_true(summary_close(found.baseline, want.baseline, 1.0e-10))
    let each = (value : (@post.SpanChannel) -> @post.Summary) => {
      found.channels.map(value)
    }
    assert_true(
      summaries_close(each(c => c.contribution), want.contribution, 1.0e-10),
    )
    assert_true(summaries_close(each(c => c.activity), want.activity, 1.0e-10))
    assert_true(summaries_close(each(c => c.roi), want.roi, 1.0e-10))
    assert_true(summaries_close(each(c => c.share), want.share, 1.0e-10))
  }
}

///|
#derive(FromJson)
priv struct GoldenCurve {
  channel : Int32
  spend : Double
  boundary : Double
  curve : GoldenSummary
  marginal : GoldenSummary
}

///|
#derive(FromJson)
priv struct GoldenTrialChannel {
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
priv struct GoldenTrial {
  multipliers : FixedArray[Double]
  channels : Array[GoldenTrialChannel]
  total : GoldenSummary
  spend : Double
  tried : Double
}

///|
#derive(FromJson)
priv struct GoldenPeriodSet {
  periods : Array[Int32]
  channels : Array[GoldenCurve]
  trial : GoldenTrial
}

///|
/// Checks period curves against `golden`: summaries within 1e-10, the spend and
/// its boundary within 1e-12.
fn check_curves(
  got : Array[@post.PeriodCurve],
  golden : Array[GoldenCurve],
) -> Unit raise {
  assert_eq(got.map(c => c.channel), golden.map(c => c.channel))
  for j, want in golden {
    let found = got[j]
    assert_true(@num.within(found.spend, want.spend, 1.0e-12))
    assert_true(@num.within(found.boundary, want.boundary, 1.0e-12))
    assert_true(summaries_close(found.curve, want.curve, 1.0e-10))
    assert_true(summaries_close(found.marginal, want.marginal, 1.0e-10))
  }
}

///|
/// Checks a trial against `golden`: summaries within 1e-10, the spend and its
/// boundary within 1e-12.
fn check_trial(got : @post.PeriodTrial, golden : GoldenTrial) -> Unit raise {
  assert_eq(
    got.channels.map(c => (c.channel, c.multiplier)),
    golden.channels.map(c => (c.channel, c.multiplier)),
  )
  for j, want in golden.channels {
    let found = got.channels[j]
    assert_true(@num.within(found.spend, want.spend, 1.0e-12))
    assert_true(@num.within(found.boundary, want.boundary, 1.0e-12))
    assert_true(summary_close(found.curve, want.curve, 1.0e-10))
    assert_true(summary_close(found.change, want.change, 1.0e-10))
    assert_true(summary_close(found.marginal, want.marginal, 1.0e-10))
  }
  assert_true(summary_close(got.total, golden.total, 1.0e-10))
  assert_true(@num.within(got.spend, golden.spend, 1.0e-12))
  assert_true(@num.within(got.tried, golden.tried, 1.0e-12))
}

///|
/// Checks the curves and the trial over each set of periods against it.
fn check_period_sets(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  spend : Array[FixedArray[Double]],
  multipliers : FixedArray[Double],
  sets : Array[GoldenPeriodSet],
  mediators~ : Array[@post.Mediator] = [],
) -> Unit raise {
  for set in sets {
    let { periods, channels, trial, } = set
    check_curves(
      @post.period_curves(draws, model, spend, periods, multipliers, mediators~),
      channels,
    )
    check_trial(
      @post.period_trial(
        draws,
        model,
        spend,
        periods,
        trial.multipliers,
        mediators~,
      ),
      trial,
    )
  }
}

///|
#derive(FromJson)
priv struct GoldenReallocation {
  name : String
  budget_asked : Double?
  lower : FixedArray[Double]?
  upper : FixedArray[Double]?
  budget : Double
  spend_before : Array[Double]
  spend_after : Array[Double]
  steps_taken : FixedArray[Int32]
  contribution_before : GoldenSummary
  contribution_after : GoldenSummary
  roi_after : GoldenSummary
  total_before : GoldenSummary
  total_after : GoldenSummary
  uplift : GoldenSummary
}

///|
/// The reallocation `want` asks for.
fn run_reallocation(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  want : GoldenReallocation,
  mediators~ : Array[@post.Mediator] = [],
) -> @post.Reallocation raise {
  @post.reallocate(
    draws,
    model,
    budget?=want.budget_asked,
    lower?=want.lower,
    upper?=want.upper,
    mediators~,
  )
}

///|
/// Checks a reallocation against `want` in all but its uplift: steps equal, spend within 1e-12,
/// summaries within 1e-10.
fn check_all_but_uplift(
  got : @post.Reallocation,
  want : GoldenReallocation,
) -> Unit raise {
  assert_eq(got.steps_taken, want.steps_taken)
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
  assert_true(summary_close(got.total_before, want.total_before, 1.0e-10))
  assert_true(summary_close(got.total_after, want.total_after, 1.0e-10))
}

///|
/// Checks a reallocation against `want`, its uplift within 1e-10 too.
fn check_reallocation(
  got : @post.Reallocation,
  want : GoldenReallocation,
) -> Unit raise {
  check_all_but_uplift(got, want)
  assert_true(summary_close(got.uplift, want.uplift, 1.0e-10))
}

///|
/// The baseline of a plan, the controls planned for it (null for one left at its mean, absent when
/// none is planned), those it assumed at their mean and its noise seed.
#derive(FromJson)
priv struct GoldenPlan {
  future_base : Array[Array[Double]]
  assumed : Array[Int32]
  controls_future : Array[Json]?
  noise_seed : Json?
}

///|
fn GoldenPlan::controls(self : GoldenPlan) -> Array[FixedArray[Double]?] raise {
  let planned : Array[FixedArray[Double]?] = []
  for series in self.controls_future.unwrap_or([]) {
    if series is Null {
      planned.push(None)
    } else {
      planned.push(Some(@json.from_json(series)))
    }
  }
  planned
}

///|
fn GoldenPlan::seed(self : GoldenPlan) -> UInt64? {
  match self.noise_seed {
    Some(Number(seed, ..)) => Some(seed.to_uint64())
    _ => None
  }
}

///|
/// Checks what `future_base_design` gave against the plan: the columns within
/// 1e-12, the controls assumed equal.
fn GoldenPlan::check_base(
  self : GoldenPlan,
  got : (Array[FixedArray[Double]], Array[Int32]),
) -> Unit raise {
  let (base, assumed) = got
  assert_eq(assumed, self.assumed)
  assert_eq(base.length(), self.future_base[0].length())
  for j, series in base {
    assert_true(all_close(series, column(self.future_base, j), 1.0e-12))
  }
}

///|
#derive(FromJson)
priv struct GoldenForecast {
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
/// Checks a forecast against `want`, within 1e-10; it has a predicted KPI only
/// where `want` does.
fn check_forecast(got : @post.Forecast, want : GoldenForecast) -> Unit raise {
  assert_true(summaries_close(got.baseline, want.baseline, 1.0e-10))
  assert_true(by_period_close(got.contributions, want.contributions, 1.0e-10))
  assert_true(summaries_close(got.expected, want.expected, 1.0e-10))
  assert_true(summaries_close(got.channel_totals, want.channel_totals, 1.0e-10))
  assert_true(summary_close(got.uplift, want.uplift, 1.0e-10))
  assert_true(summary_close(got.expected_total, want.expected_total, 1.0e-10))
  match (got.predicted, want.predicted) {
    (None, None) => ()
    (Some(series), Some(expected)) =>
      assert_true(summaries_close(series, expected, 1.0e-10))
    _ => fail("predicted where the golden has none, or the reverse")
  }
  match (got.predicted_total, want.predicted_total) {
    (None, None) => ()
    (Some(total), Some(expected)) =>
      assert_true(summary_close(total, expected, 1.0e-10))
    _ => fail("a predicted total where the golden has none, or the reverse")
  }
}

///|
/// A forecast's plan of its channels, one row per period.
#derive(FromJson)
priv struct GoldenMediaPlan {
  name : String
  media : Array[Array[Double]]
  frequency : Array[Array[Double]]
}

///|
/// Checks the baseline and the forecast of the plan of `golden` (a `GoldenPlan`, a
/// `GoldenMediaPlan` and the `GoldenForecast` of them) for a model of `n_times` periods.
fn check_planned_forecast(
  golden : Json,
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  n_times : Int32,
  controls : Array[@model.GeoSeries],
  config : GoldenConfig,
) -> Unit raise {
  let plan : GoldenPlan = @json.from_json(golden)
  let { media, frequency, .. } : GoldenMediaPlan = @json.from_json(golden)
  let design = @post.future_base_design(
    n_times,
    to_config(config),
    media.length(),
    controls,
    plan.controls(),
  )
  plan.check_base(design)
  let got = @post.forecast(
    draws,
    model,
    design.0,
    columns(media),
    frequency=columns(frequency),
    noise_seed?=plan.seed(),
  )
  assert_eq(got.predicted is Some(_), plan.seed() is Some(_))
  check_forecast(got, @json.from_json(golden))
}

///|
#derive(FromJson)
priv struct GoldenMetrics {
  r2 : Json
  mape : Json
  mape_excluded : Int32
  wmape : Json
}

///|
#derive(FromJson)
priv struct GoldenHoldout {
  length : Int32
  draws : Array[FixedArray[Double]]
  fitted : Array[Double]
  metrics : GoldenMetrics
}

///|
fn metrics_close(
  got : @post.FitMetrics,
  want : GoldenMetrics,
  tolerance : Double,
) -> Bool raise {
  got.mape_excluded == want.mape_excluded &&
  close(got.r2, number(want.r2), tolerance) &&
  close(got.mape, number(want.mape), tolerance) &&
  close(got.wmape, number(want.wmape), tolerance)
}

///|
/// The mediators of a full funnel of the goldens: `inputs` and `draws` are those of the outcome
/// model, then of each mediator's, whose channels are the outcome model's `moved_by`.
fn mediators_of(
  inputs : Array[@testdata.GeoDataset],
  draws : Array[Array[FixedArray[Double]]],
  moved_by : Array[Array[Int32]],
  config? : @model.Config,
) -> Array[@post.Mediator] raise {
  let mediators = []
  for j, channels in moved_by {
    mediators.push(@post.Mediator::{
      model: inputs[1 + j].model(config?),
      draws: draws[1 + j],
      moved_by: channels,
    })
  }
  mediators
}

///|
/// The model of a dataset of the goldens over sets of periods, the spend of its channels in the
/// country and its mediators, with the draws of each of its models.
fn over_periods_case(
  name : String,
  draws : Array[Array[FixedArray[Double]]],
  moved_by : Array[Array[Int32]],
) -> (@model.Model, Array[FixedArray[Double]], Array[@post.Mediator]) raise {
  let national = (fixture : String) => {
    let dataset = @testdata.Dataset::parse(fixture)
    (@model.Model::National(dataset.fixture_model()), dataset.spend, [])
  }
  match name {
    "weekly_3ch" => national(@testdata.weekly_3ch_fixture)
    "weekly_mixed" => national(@testdata.weekly_mixed_fixture)
    "geo_small" => {
      let geo = @testdata.GeoDataset::parse(@testdata.geo_small_fixture)
      (geo.model(), country_spend(geo), [])
    }
    _ => {
      let inputs = @testdata.funnel_inputs(name)
      let mediators = mediators_of(inputs, draws, moved_by)
      let spend = country_spend(inputs[0])
      let of_channels = spend[:spend.length() - mediators.length()].to_owned()
      (inputs[0].model(), of_channels, mediators)
    }
  }
}
