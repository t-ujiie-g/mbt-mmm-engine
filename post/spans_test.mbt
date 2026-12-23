///|
#derive(FromJson)
priv struct SpanCase {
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
priv struct SpanEntry {
  config : GoldenConfig
  draws : Array[FixedArray[Double]]
  spans : Array[SpanCase]
}

///|
#derive(FromJson)
priv struct SpansGolden {
  weekly_3ch : SpanEntry
  weekly_mixed : SpanEntry
}

///|
test "spans matches spans.json within 1e-10" {
  let golden : SpansGolden = @json.from_json(
    @json.parse(@testdata.spans_golden),
  )
  for
    case_ in [
      (@testdata.weekly_3ch_fixture, golden.weekly_3ch),
      (@testdata.weekly_mixed_fixture, golden.weekly_mixed),
    ] {
    let (fixture, entry) = case_
    let dataset = @testdata.Dataset::parse(fixture)
    let data = dataset.model(to_config(entry.config))
    let got = @post.spans(
      entry.draws,
      National(data),
      dataset.kpi,
      dataset.spend,
      entry.spans.map(s => (s.first, s.periods)),
    )
    assert_eq(got.length(), entry.spans.length())
    let tolerance = 1.0e-10
    for j, want in entry.spans {
      let found = got[j]
      assert_eq((found.first, found.periods), (want.first, want.periods))
      assert_true(@num.within(found.kpi, want.kpi, 1.0e-12))
      for i, s in want.spend {
        assert_true(@num.within(found.spend[i], s, 1.0e-12))
      }
      assert_true(
        summary_close(found.baseline, want.baseline, whole, tolerance),
      )
      for i in 0..<data.n_channels() {
        let at = v => item(v, i)
        assert_true(
          summary_close(
            found.channels[i].contribution,
            want.contribution,
            at,
            tolerance,
          ),
        )
        assert_true(
          summary_close(
            found.channels[i].activity,
            want.activity,
            at,
            tolerance,
          ),
        )
        assert_true(
          summary_close(found.channels[i].roi, want.roi, at, tolerance),
        )
        assert_true(
          summary_close(found.channels[i].share, want.share, at, tolerance),
        )
      }
    }
  }
}

///|
test "spans refuses a span that is empty or outside the data" {
  let golden : SpansGolden = @json.from_json(
    @json.parse(@testdata.spans_golden),
  )
  let dataset = @testdata.Dataset::parse(@testdata.weekly_3ch_fixture)
  let data = dataset.model(to_config(golden.weekly_3ch.config))
  let t = data.n_times()
  for span in [(0, 0), (-1, 3), (t - 2, 3)] {
    let (first, days) = span
    let got = Ok(
      @post.spans(
        golden.weekly_3ch.draws[:1].to_owned(),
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
  let golden : SpansGolden = @json.from_json(
    @json.parse(@testdata.spans_golden),
  )
  let entry = golden.weekly_mixed
  let dataset = @testdata.Dataset::parse(@testdata.weekly_mixed_fixture)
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
