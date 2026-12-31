///|
#derive(FromJson)
priv struct SpanEntry {
  config : GoldenConfig
  draws : Array[FixedArray[Double]]
  spans : Array[GoldenSpan]
}

///|
#derive(FromJson)
priv struct SpansGolden {
  weekly_3ch : SpanEntry
  weekly_mixed : SpanEntry
}

///|
/// Each dataset of spans.json: its series, its model and its entry.
fn span_cases() -> Array[(@testdata.Dataset, @model.ModelData, SpanEntry)] raise {
  let golden : SpansGolden = @json.from_json(
    @json.parse(@testdata.spans_golden),
  )
  let read = (fixture : String, entry : SpanEntry) => {
    let dataset = @testdata.Dataset::parse(fixture)
    (dataset, dataset.model(to_config(entry.config)), entry)
  }
  [
    read(@testdata.weekly_3ch_fixture, golden.weekly_3ch),
    read(@testdata.weekly_mixed_fixture, golden.weekly_mixed),
  ]
}

///|
test "spans matches spans.json within 1e-10" {
  for case_ in span_cases() {
    let (dataset, data, entry) = case_
    let { kpi, spend, .. } = dataset
    check_spans(entry.draws, National(data), kpi, spend, entry.spans)
  }
}

///|
test "spans refuses a span that is empty or outside the data" {
  let (dataset, data, entry) = span_cases()[0]
  let t = data.n_times()
  for span in [(0, 0), (-1, 3), (t - 2, 3)] {
    let (first, days) = span
    let got = Ok(
      @post.spans(
        entry.draws[:1].to_owned(),
        National(data),
        dataset.kpi,
        dataset.spend,
        [span],
      ),
    ) catch {
      e => Err(e)
    }
    assert_true(
      got is Err(@post.Segment(first=f, days=n)) && f == first && n == days,
    )
  }
}

///|
test "spans reads a span of one period, and its ROI is in currency per currency for a KPI with a value" {
  let (dataset, _, entry) = span_cases()[1]
  let data = { ..dataset, kpi_value: Some(4.0), }.model(to_config(entry.config))
  let t = data.n_times()
  let got = @post.spans(
    entry.draws,
    National(data),
    dataset.kpi,
    dataset.spend,
    [(t - 1, 1), (0, t)],
  )
  assert_eq(
    (got[0].first, got[0].periods, got[0].kpi),
    (t - 1, 1, dataset.kpi[t - 1]),
  )
  let whole = got[1]
  let mut checked = 0
  for i in 0..<data.n_channels() {
    guard whole.spend[i] > 0.0 && whole.channels[i].roi.q50.is_finite() else {
      continue
    }
    assert_true(
      @num.within(
        whole.channels[i].roi.q50,
        whole.channels[i].activity.q50 * 4.0 / whole.spend[i],
        1.0e-12,
      ),
    )
    checked += 1
  }
  assert_true(checked >= 1)
}

///|
test "a span whose KPI sums to 0 has no share" {
  let (dataset, data, entry) = span_cases()[0]
  let kpi = dataset.kpi.copy()
  kpi[10] = 5.0
  kpi[11] = -5.0
  let got = @post.spans(entry.draws, National(data), kpi, dataset.spend, [
    (10, 2),
    (11, 2),
  ])
  let shares = got.map(span => span.channels.map(c => c.share.mean.is_nan()))
  assert_eq(got[0].kpi, 0.0)
  assert_true(shares[0].iter().all(nan => nan))
  assert_true(got[0].channels.iter().all(c => c.contribution.mean.is_finite()))
  assert_false(shares[1].contains(true))
}

///|
test "spans, period_curves and period_trial refuse a KPI or a spend that is not as long as the data" {
  let (dataset, data, entry) = span_cases()[0]
  let draws = entry.draws[:1].to_owned()
  let short = dataset.spend.map(x => {
    FixedArray::makei(x.length() - 1, t => x[t])
  })
  let refused = (run : () -> Unit raise) => {
    try {
      run()
      false
    } catch {
      @post.SeriesLength(..) => true
      _ => false
    }
  }
  let run = (kpi, spend) => {
    refused(() => {
      @post.spans(draws, National(data), kpi, spend, [(0, 1)]) |> ignore
    })
  }
  assert_true(!run(dataset.kpi, dataset.spend))
  assert_true(run([1.0], dataset.spend))
  let ones = FixedArray::make(dataset.spend.length(), 1.0)
  for spend in [short, []] {
    assert_true(run(dataset.kpi, spend))
    assert_true(
      refused(() => {
        @post.period_curves(draws, National(data), spend, [0], ones) |> ignore
      }),
    )
    assert_true(
      refused(() => {
        @post.period_trial(draws, National(data), spend, [0], ones) |> ignore
      }),
    )
  }
}
