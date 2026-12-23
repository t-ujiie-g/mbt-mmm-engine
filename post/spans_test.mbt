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
