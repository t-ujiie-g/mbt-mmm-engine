///|
#derive(FromJson)
priv struct RecordedResults {
  multipliers : FixedArray[Double]
  draws : Array[FixedArray[Double]]
}

///|
#derive(FromJson)
priv struct RecordedSpans {
  draws : Array[FixedArray[Double]]
  spans : Array[GoldenSpan]
}

///|
test "the results with periods without a record match recorded.json within 1e-10" {
  for case_ in @testdata.recorded_cases() {
    let { dataset, model, .. } = case_
    let entry = case_.entry("results")
    let { multipliers, draws, } : RecordedResults = @json.from_json(entry)
    check_results(
      @post.results(draws, model, multipliers),
      @json.from_json(entry),
    )
    let { draws, spans, } : RecordedSpans = @json.from_json(
      case_.entry("spans"),
    )
    check_spans(draws, model, dataset.kpi, dataset.spend, spans)
  }
}

///|
test "the fit and the holdout with periods without a record match recorded.json within 1e-10" {
  for case_ in @testdata.recorded_cases() {
    let { dataset, model, .. } = case_
    let { recorded, kpi, .. } = dataset
    let want : FitEntry = @json.from_json(case_.entry("fit"))
    let metrics = (fitted : FixedArray[Double]) => {
      let n = kpi.length() - fitted.length()
      let known = FixedArray::makei(fitted.length(), t => recorded[n + t])
      @post.fit_metrics(
        @num.select(after(kpi, n), known),
        @num.select(fitted, known),
      )
    }
    let fitted = @post.fitted(want.draws, model)
    assert_true(all_close(fitted, want.fitted, 1.0e-10))
    assert_true(metrics_close(metrics(fitted), want.in_sample, 1.0e-10))
    let { length, draws, fitted, metrics: held_metrics, } = want.holdout
    assert_eq(@post.holdout_length(recorded), length)
    let n = kpi.length() - length
    let national = (series : Array[FixedArray[Double]], from : Int32) => {
      series.map(v => @model.GeoSeries::Nationwide(after(v, from)))
    }
    let train = dataset.head(n)
    let held = @post.held_out(
      draws,
      National(train.model(to_config(want.config))),
      to_config(want.config),
      national(train.controls, 0),
      {
        controls: national(dataset.controls, n),
        media: national(dataset.media, n),
        frequency: national(dataset.frequency, n),
      },
      length,
    )
    assert_true(all_close(held, fitted, 1.0e-10))
    assert_true(metrics_close(metrics(held), held_metrics, 1.0e-10))
  }
}

///|
#derive(FromJson)
priv struct RecordedFunnel {
  moved_by : Array[Array[Int32]]
  draws : Array[Array[FixedArray[Double]]]
  multipliers : FixedArray[Double]
  results : Json
  spans : Array[GoldenSpan]
}

///|
test "a full funnel whose sales alone have periods without a record matches recorded.json within 1e-10" {
  let (inputs, golden) = @testdata.recorded_funnel()
  let { moved_by, draws, multipliers, results, spans, } : RecordedFunnel = @json.from_json(
    golden,
  )
  let mediators : Array[@post.Mediator] = []
  for j, channels in moved_by {
    mediators.push({
      model: inputs[1 + j].model(),
      draws: draws[1 + j],
      moved_by: channels,
    })
  }
  let model = inputs[0].model()
  let got = @post.results(draws[0], model, multipliers, mediators~)
  check_results(got, @json.from_json(results))
  let spend = country_spend(inputs[0])[:4].to_owned()
  check_spans(draws[0], model, inputs[0].kpi[0], spend, spans, mediators~)
}

///|
test "holdout_length counts recorded periods and starts at one" {
  let of = (flags : String) => {
    @post.holdout_length(FixedArray::from_iter(flags.iter().map(c => c == 'x')))
  }
  assert_eq(of("xxxxx....."), 6)
  assert_eq(of("xxxxxxxxxx...x"), 5)
  assert_eq(of("....x"), 1)
  assert_eq(of("..."), 0)
}
