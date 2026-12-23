///|
/// What history.json holds of the results of a model with media before the KPI.
#derive(FromJson)
priv struct HistoryResults {
  config : GoldenConfig
  draws : Array[FixedArray[Double]]
  multipliers : FixedArray[Double]
  results : GoldenResults
  spans : Array[GoldenSpan]
  period_multipliers : FixedArray[Double]
  period_sets : Array[GoldenPeriodSet]
  reallocation : Array[GoldenReallocation]
  forecast : Array[Json]
}

///|
test "the results with media before the KPI match history.json within 1e-10" {
  for case_ in @testdata.history_cases() {
    let { model, kpi, spend, controls, .. } = case_
    let golden : HistoryResults = @json.from_json(case_.golden)
    let draws = golden.draws
    check_results(
      @post.results(draws, model, golden.multipliers),
      golden.results,
    )
    check_spans(draws, model, kpi, spend, golden.spans)
    check_period_sets(
      draws,
      model,
      spend,
      golden.period_multipliers,
      golden.period_sets,
    )
    for want in golden.reallocation {
      check_reallocation(run_reallocation(draws, model, want), want)
    }
    for want in golden.forecast {
      check_planned_forecast(
        want,
        draws,
        model,
        kpi.length(),
        controls,
        golden.config,
      )
    }
  }
}

///|
test "a curve scales the media before the KPI with the rest, a span leaves it out" {
  for case_ in @testdata.history_cases() {
    let { model, kpi, spend, .. } = case_
    let golden : HistoryResults = @json.from_json(case_.golden)
    let theta = golden.draws[0]
    let draw = @post.Source::new(model).draw(theta)
    let whole = @post.spans([theta], model, kpi, spend, [(0, kpi.length())])[0]
    let mut carried = false
    for i in 0..<spend.length() {
      let total = draw.channel_total(i)
      let curve = draw.response_curve(i, [0.0, 1.0])
      assert_eq(curve[0], 0.0)
      assert_true(@num.within(curve[1], total, 1.0e-12))
      let activity = whole.channels[i].activity.mean
      assert_true(activity <= total * (1.0 + 1.0e-12))
      carried = carried || activity < total * (1.0 - 1.0e-6)
    }
    assert_true(carried)
  }
}
