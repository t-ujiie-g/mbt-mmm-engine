///|
/// What funnel_results.json adds to the results of a model alone: what each
/// mediator brings by itself and the parts of each channel.
#derive(FromJson)
priv struct FunnelSplit {
  own : GoldenSummary
  contribution_parts : GoldenSummary
  roi_parts : GoldenSummary
  share_parts : GoldenSummary
}

///|
#derive(FromJson)
priv struct FunnelOwnTotal {
  own_total : GoldenSummary
}

///|
/// What a forecast has besides a `GoldenForecast`.
#derive(FromJson)
priv struct FunnelForecastOwn {
  own : GoldenSummary
  own_totals : GoldenSummary
}

///|
#derive(FromJson)
priv struct FunnelSpanActivity {
  activity_parts : GoldenSummary
}

///|
#derive(FromJson)
priv struct FunnelPlan {
  future_base : Array[Array[Double]]
  media : Array[Array[Double]]
  frequency : Array[Array[Double]]
  noise_seed : Int32
}

///|
#derive(FromJson)
priv struct FunnelNextMove {
  points : Array[Array[FixedArray[Double]]]
  seed : Int32
  ratio : Array[Double]
  direct_ratio : Array[Double]
  effective_draws : Double
}

///|
/// An entry of funnel_results.json; `results`, `spans` and `forecast` are read
/// twice, once for what a model alone has too.
#derive(FromJson)
priv struct FunnelEntry {
  dataset : String
  weeks_before : Int32
  moved_by : Array[Array[Int32]]
  draws : Array[Array[FixedArray[Double]]]
  multipliers : FixedArray[Double]
  results : Json
  pooled_roi : Array[GoldenPooled]
  spans : Array[Json]
  period_multipliers : FixedArray[Double]
  period_sets : Array[GoldenPeriodSet]
  reallocation : Array[GoldenReallocation]
  plan : FunnelPlan
  forecast : Json
  held_out : Array[Double]
  next_move : FunnelNextMove?
}

///|
/// An entry of funnel_results.json with its models put together; `inputs` are
/// the outcome model's, then each mediator's.
priv struct FunnelRun {
  golden : FunnelEntry
  config : @model.Config
  inputs : Array[@testdata.GeoDataset]
  model : @model.Model
  mediators : Array[@post.Mediator]
}

///|
fn funnel_runs() -> Array[FunnelRun] raise {
  let entries : Array[FunnelEntry] = @json.from_json(
    @json.parse(@testdata.funnel_results_golden),
  )
  let runs = []
  for golden in entries {
    let whole = @testdata.funnel_inputs(golden.dataset)
    let config = @testdata.fixture_config(
      whole[0].kpi[0].length(),
      @testdata.weeks_per_year,
    )
    let inputs = whole.map(x => x.with_history(golden.weeks_before))
    let mediators : Array[@post.Mediator] = []
    for j, moved_by in golden.moved_by {
      mediators.push({
        model: inputs[1 + j].model(config~),
        draws: golden.draws[1 + j],
        moved_by,
      })
    }
    runs.push({
      golden,
      config,
      inputs,
      model: inputs[0].model(config~),
      mediators,
    })
  }
  runs
}

///|
fn FunnelRun::n_channels(self : FunnelRun) -> Int32 {
  self.inputs[0].spend.length() - self.mediators.length()
}

///|
/// The spend of the channels in the country, without the mediators.
fn FunnelRun::spend(self : FunnelRun) -> Array[FixedArray[Double]] {
  let spend = country_spend(self.inputs[0])
  Array::makei(self.n_channels(), i => spend[i])
}

///|
test "the results of a full funnel match funnel_results.json within 1e-10" {
  let runs = funnel_runs()
  assert_eq(runs.map(r => (r.golden.dataset, r.golden.weeks_before)), [
    ("funnel_weekly", 0),
    ("funnel_weekly", 10),
    ("funnel_geo", 0),
    ("funnel_geo", 10),
  ])
  for run in runs {
    let { golden, model, mediators, .. } = run
    let draws = golden.draws[0]
    let got = @post.results(draws, model, golden.multipliers, mediators~)
    assert_eq(got.channels.length(), run.n_channels())
    check_results(got, @json.from_json(golden.results))
    let split : FunnelSplit = @json.from_json(golden.results)
    let totals : FunnelOwnTotal = @json.from_json(golden.results)
    assert_eq(got.mediators.length(), 2)
    assert_true(
      by_period_close(got.mediators.map(m => m.own), split.own, 1.0e-10),
    )
    assert_true(
      summaries_close(
        got.mediators.map(m => m.total),
        totals.own_total,
        1.0e-10,
      ),
    )
    let each = (value : (@post.PartResults) -> @post.Summary) => {
      got.channels.map(c => c.parts.map(value))
    }
    assert_true(
      rows_close(each(p => p.contribution), split.contribution_parts, 1.0e-10),
    )
    assert_true(rows_close(each(p => p.roi), split.roi_parts, 1.0e-10))
    assert_true(rows_close(each(p => p.share), split.share_parts, 1.0e-10))
    for pooled in golden.pooled_roi {
      let roi = @post.pooled_roi(draws, model, pooled.members, mediators~)
      assert_true(summary_close(roi, pooled.roi, 1.0e-10))
    }
  }
}

///|
test "the spans, period curves, trials and reallocation of a full funnel match funnel_results.json" {
  for run in funnel_runs() {
    let { golden, model, mediators, inputs, .. } = run
    let draws = golden.draws[0]
    let kpi = country_kpi(inputs[0])
    let spend = run.spend()
    let alone : Array[GoldenSpan] = golden.spans.map(span => {
      @json.from_json(span)
    })
    check_spans(draws, model, kpi, spend, alone, mediators~)
    let ranges = alone.map(s => (s.first, s.periods))
    let got = @post.spans(draws, model, kpi, spend, ranges, mediators~)
    for j, span in golden.spans {
      let split : FunnelSplit = @json.from_json(span)
      let { activity_parts, } : FunnelSpanActivity = @json.from_json(span)
      assert_true(summaries_close(got[j].own, split.own, 1.0e-10))
      let each = (value : (@post.SpanChannel) -> @post.Summary) => {
        got[j].parts.map(parts => parts.map(value))
      }
      assert_true(
        rows_close(each(p => p.contribution), split.contribution_parts, 1.0e-10),
      )
      assert_true(rows_close(each(p => p.activity), activity_parts, 1.0e-10))
      assert_true(rows_close(each(p => p.roi), split.roi_parts, 1.0e-10))
      assert_true(rows_close(each(p => p.share), split.share_parts, 1.0e-10))
    }
    check_period_sets(
      draws,
      model,
      spend,
      golden.period_multipliers,
      golden.period_sets,
      mediators~,
    )
    for want in golden.reallocation {
      check_reallocation(run_reallocation(draws, model, want, mediators~), want)
    }
  }
}

///|
test "the forecast of a full funnel matches funnel_results.json within 1e-10" {
  for run in funnel_runs() {
    let { golden, model, mediators, .. } = run
    let got = @post.forecast(
      golden.draws[0],
      model,
      columns(golden.plan.future_base),
      columns(golden.plan.media),
      frequency=columns(golden.plan.frequency),
      noise_seed=golden.plan.noise_seed.to_uint64(),
      mediators~,
    )
    assert_true(got.predicted is Some(_))
    check_forecast(got, @json.from_json(golden.forecast))
    let { own, own_totals, } : FunnelForecastOwn = @json.from_json(
      golden.forecast,
    )
    assert_true(by_period_close(got.own, own, 1.0e-10))
    assert_true(summaries_close(got.own_totals, own_totals, 1.0e-10))
  }
}

///|
/// The last `n` periods of the inputs of a model as what happened after them.
fn last_periods(
  inputs : @testdata.GeoDataset,
  n_channels : Int32,
  n : Int32,
) -> @post.Actual {
  let last = (series : @model.GeoSeries) => {
    @testdata.each_row(series, row => {
      FixedArray::makei(n, t => row[row.length() - n + t])
    })
  }
  {
    controls: inputs.controls.map(last),
    media: Array::makei(n_channels, i => last(inputs.media[i])),
    frequency: Array::makei(n_channels, i => {
      inputs.frequency[i].map_or(Nationwide([]), last)
    }),
  }
}

///|
test "a holdout of a full funnel predicts the mediators and matches funnel_results.json" {
  for run in funnel_runs() {
    let { golden, model, mediators, inputs, config, } = run
    let horizon = golden.held_out.length()
    let of_mediators = mediators.mapi((j, mediator) => {
      let its = inputs[1 + j]
      let actual : @post.MediatorActual = {
        controls: its.controls,
        per_capita: [],
        actual: last_periods(its, its.media.length(), horizon),
      }
      (mediator, actual)
    })
    let got = @post.held_out(
      golden.draws[0],
      model,
      config,
      inputs[0].controls,
      last_periods(inputs[0], run.n_channels(), horizon),
      horizon,
      mediators=of_mediators,
    )
    assert_true(all_close(got, golden.held_out, 1.0e-10))
  }
}

///|
test "the next move of a full funnel matches funnel_results.json within 1e-9" {
  let run = funnel_runs()[0]
  let { golden, model, mediators, .. } = run
  guard golden.next_move is Some(want) && model is National(data) else {
    fail("the first entry has no next move")
  }
  let got = @post.next_move(
    want.points[0],
    data,
    columns(golden.plan.future_base),
    columns(golden.plan.media),
    frequency=columns(golden.plan.frequency),
    seed=want.seed.to_uint64(),
    mediators=mediators.mapi((j, m) => { ..m, draws: want.points[1 + j], }),
  )
  assert_true(all_close(got.ratio, want.ratio, 1.0e-9))
  assert_true(all_close(got.direct_ratio, want.direct_ratio, 1.0e-9))
  assert_true(@num.within(got.effective_draws, want.effective_draws, 1.0e-9))
}

///|
test "baseline, contributions and what the mediators bring by themselves are the fit" {
  for run in funnel_runs() {
    let { golden, model, mediators, .. } = run
    let one = [golden.draws[0][0]]
    let first = mediators.map(m => { ..m, draws: [m.draws[0]], })
    let got = @post.results(one, model, [1.0], mediators=first)
    for t, want in @post.fitted(one, model) {
      let mut fit = got.baseline[t].mean
      for series in got.contributions {
        fit += series[t].mean
      }
      for mediator in got.mediators {
        fit += mediator.own[t].mean
      }
      assert_true(@num.within(fit, want, 1.0e-12))
    }
    for channel in got.channels {
      let total = channel.contribution.mean
      assert_true(@num.within(channel.response_curve[0].mean, total, 1.0e-12))
      assert_true(channel.parts[0].contribution.mean <= total)
    }
    let first = got.channels[0]
    assert_true(first.parts[0].contribution.mean < first.contribution.mean)
  }
}

///|
test "a model without mediators has no parts and no line of a mediator" {
  let run = funnel_runs()[0]
  let model = run.mediators[0].model
  let draws = run.mediators[0].draws
  let got = @post.results(draws, model, [1.0])
  assert_true(got.mediators.is_empty())
  assert_true(got.channels.iter().all(c => c.parts.is_empty()))
  let kpi = country_kpi(run.inputs[1])
  let spend = country_spend(run.inputs[1])
  let span = @post.spans(draws, model, kpi, spend, [(0, 10)])[0]
  assert_true(span.own.is_empty() && span.parts.is_empty())
}

///|
/// The error the results of these models raise, if any.
fn refusal(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  mediators : Array[@post.Mediator],
) -> Error? {
  try @post.results(draws, model, [1.0], mediators~) catch {
    error => Some(error)
  } noraise {
    _ => None
  }
}

///|
test "models that do not make a full funnel are refused" {
  let runs = funnel_runs()
  let { golden, model, mediators, .. } = runs[0]
  let refused = (mediators : Array[@post.Mediator]) => {
    refusal(golden.draws[0], model, mediators)
  }
  guard mediators is [first, second] else { fail("not two mediators") }
  assert_true(refused(mediators) is None)
  assert_true(
    refused([first, second, first]) is Some(@post.MediatorChannel(mediator=0)),
  )
  let many = Array::make(7, first)
  assert_true(refused(many) is Some(@post.MediatorChannel(mediator=0)))
  for moved_by in [[0], [0, 0], [0, 4], [-1, 0]] {
    assert_true(
      refused([first, { ..second, moved_by, }])
      is Some(@post.MovedBy(mediator=1)),
    )
  }
  // As many channels, but the first is reach and frequency in the mediator's model alone.
  let { inputs, config, .. } = runs[0]
  let other_kind = seen_once(inputs[2], [ReachFrequency, Media]).model(config~)
  assert_true(
    refused([first, { ..second, model: other_kind, }])
    is Some(@post.MovedBy(mediator=1)),
  )
  assert_true(
    refused([second, first]) is Some(@post.MediatorSeries(mediator=0)),
  )
  assert_true(
    refused([first, { ..second, draws: [second.draws[0]], }])
    is Some(@post.MediatorDraws(mediator=1)),
  )
  // The visits are one series for the country in both models, the searches one per geo.
  let geos = runs[2]
  let visits = geos.mediators[1]
  let error = refusal(geos.golden.draws[0], geos.model, [visits, visits])
  assert_true(error is Some(@post.MediatorSeries(mediator=0)))
}

///|
test "a mediator's model of another number of periods is refused" {
  let { golden, inputs, model, mediators, config, } = funnel_runs()[0]
  let draws = golden.draws[0]
  let t = inputs[0].kpi[0].length()
  let cut = inputs[2].head(t - 1).model(config~)
  let shorter = [mediators[0], { ..mediators[1], model: cut, }]
  assert_true(
    refusal(draws, model, shorter) is Some(@post.MediatorSeries(mediator=1)),
  )
  // This outcome model reads the mediators' own values, but for one period less.
  let outcome = inputs[0].head(t - 1).model(config~)
  assert_true(
    refusal(draws, outcome, mediators) is Some(@post.MediatorSeries(mediator=0)),
  )
}
