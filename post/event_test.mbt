///|
#derive(FromJson)
priv struct EventSegment {
  first : Int32
  days : Int32
  actual : Double
  baseline : GoldenSummary
  multiplier : GoldenSummary
  uplift : GoldenSummary
}

///|
#derive(FromJson)
priv struct CheckCase {
  start : Int32
  length : Int32
  declared : Array[(Int32, Int32)]
  starts : Array[Int32]
}

///|
#derive(FromJson)
priv struct EventGolden {
  pace : Double
  draws : Array[FixedArray[Double]]
  media : FixedArray[Double]
  noise_seed : Int32
  future_base : Array[Array[Double]]
  actual : FixedArray[Double]
  segments : Array[(Int32, Int32)]
  segments_found : Array[EventSegment]
  check_windows : Array[CheckCase]
}

///|
/// The model of daily.json with its channel, which event.json is evaluated on.
fn event_model() -> (@model.ModelData, FixedArray[Double]) raise {
  let golden : DailyGolden = @json.from_json(
    @json.parse(@testdata.daily_golden),
  )
  let d = golden.dataset
  let c = d.config
  let config : @model.Config = {
    n_knots: c.n_knots,
    fourier_order: c.fourier_order,
    period: c.period,
    max_lag: c.max_lag,
    season_sd: c.season_sd,
    season_power: c.season_power,
    group_rho: 0.0,
    first_weekday: c.first_weekday,
  }
  let base = @model.base_design(d.kpi.length(), config, [])
  let data = @model.build_model_data(
    d.kpi,
    [d.spend],
    base,
    config.max_lag,
    coef_sd=@model.coef_sd(config, base.length()),
  )
  (data, d.spend)
}

///|
test "event_effect matches event.json within 1e-10, and the pace is its mean before" {
  let golden : EventGolden = @json.from_json(
    @json.parse(@testdata.event_golden),
  )
  let (data, spend) = event_model()
  assert_true(
    @num.within(@post.event_pace(spend, spend.length()), golden.pace, 1.0e-12),
  )
  let base = Array::makei(data.n_base(), j => {
    FixedArray::makei(golden.future_base.length(), h => golden.future_base[h][j])
  })
  let got = @post.event_effect(
    golden.draws,
    data,
    base,
    [golden.media],
    golden.actual,
    golden.segments,
    golden.noise_seed.to_uint64(),
  )
  assert_eq(got.length(), golden.segments_found.length())
  for j, want in golden.segments_found {
    let found = got[j]
    assert_eq((found.first, found.days), (want.first, want.days))
    assert_true(@num.within(found.actual, want.actual, 1.0e-12))
    assert_true(summary_close(found.baseline, want.baseline, whole, 1.0e-10))
    assert_true(
      summary_close(found.multiplier, want.multiplier, whole, 1.0e-10),
    )
    assert_true(summary_close(found.uplift, want.uplift, whole, 1.0e-10))
  }
}

///|
test "check_windows matches event.json and refuses an event of no days" {
  let golden : EventGolden = @json.from_json(
    @json.parse(@testdata.event_golden),
  )
  for case in golden.check_windows {
    assert_eq(
      @post.check_windows(case.start, case.length, case.declared, 365.25),
      case.starts,
    )
  }
  let refused = Ok(@post.check_windows(730, 0, [], 365.25)) catch {
    e => Err(e)
  }
  assert_true(refused is Err(EventLength(length=0)))
}

///|
test "event_pace over fewer days than the pace takes and over none" {
  let x : FixedArray[Double] = [1.0, 2.0, 3.0, 4.0]
  assert_eq(@post.event_pace(x, 2), 1.5)
  assert_eq(@post.event_pace(x, 0), 0.0)
  assert_eq(@post.event_pace(x, 9), 2.5)
}

///|
test "event_effect refuses an actual KPI or a segment that does not fit the plan" {
  let golden : EventGolden = @json.from_json(
    @json.parse(@testdata.event_golden),
  )
  let (data, _) = event_model()
  let h = golden.future_base.length()
  let base = Array::makei(data.n_base(), j => {
    FixedArray::makei(h, i => golden.future_base[i][j])
  })
  let run = (actual : FixedArray[Double], segments : Array[(Int32, Int32)]) => {
    Ok(
      @post.event_effect(
        golden.draws[:2].to_owned(),
        data,
        base,
        [golden.media],
        actual,
        segments,
        1,
      ),
    ) catch {
      e => Err(e)
    }
  }
  let short = FixedArray::makei(h - 1, i => golden.actual[i])
  assert_true(run(short, [(0, 2)]) is Err(@post.ActualKpi))
  let bad = FixedArray::makei(h, i => {
    if i == 3 {
      @double.not_a_number
    } else {
      golden.actual[i]
    }
  })
  assert_true(run(bad, [(0, 2)]) is Err(@post.ActualKpi))
  for segment in [(0, 0), (-1, 2), (5, h)] {
    let (first, days) = segment
    assert_true(
      run(golden.actual, [segment]) is Err(@post.Segment(first=f, days=n)) &&
      f == first &&
      n == days,
    )
  }
  // A baseline whose 5% point is not above 0 leaves the multiplier without
  // a mean or an upper bound.
  let low = base.map(column => FixedArray::makei(h, i => column[i] - 1.0e6))
  let got = @post.event_effect(
    golden.draws[:2].to_owned(),
    data,
    low,
    [golden.media],
    golden.actual,
    [(0, 2)],
    1,
  )
  assert_true(got[0].baseline.q05 <= 0.0)
  assert_true(got[0].multiplier.mean.is_nan())
  assert_true(!(got[0].multiplier.q95 < @double.infinity))
}

///|
test "event_pace takes exactly the pace's days when there is one day more" {
  let x = FixedArray::makei(@post.EVENT_PACE_DAYS + 2, i => i.to_double())
  // Days 1 to 56 of 0 to 57.
  assert_eq(@post.event_pace(x, @post.EVENT_PACE_DAYS + 1), 28.5)
}

///|
test "check_windows of an event of one day, and a declared period that starts where a window ends" {
  assert_eq(@post.check_windows(800, 1, [], 365.25), [799, 798, 797, 796])
  assert_eq(@post.check_windows(730, 14, [(730, 14)], 365.25), [
    716, 702, 688, 674,
  ])
}

///|
test "event_effect reads a segment of one day" {
  let golden : EventGolden = @json.from_json(
    @json.parse(@testdata.event_golden),
  )
  let (data, _) = event_model()
  let h = golden.future_base.length()
  let base = Array::makei(data.n_base(), j => {
    FixedArray::makei(h, i => golden.future_base[i][j])
  })
  let got = @post.event_effect(
    golden.draws[:2].to_owned(),
    data,
    base,
    [golden.media],
    golden.actual,
    [(0, 1), (h - 1, 1)],
    1,
  )
  assert_eq(
    (got[0].first, got[0].days, got[0].actual),
    (0, 1, golden.actual[0]),
  )
  assert_eq(got[1].actual, golden.actual[h - 1])
}

///|
test "check_windows: a declared period that ends where a window starts does not clash" {
  assert_eq(@post.check_windows(730, 14, [(702, 14)], 365.25), [
    716, 688, 674, 660,
  ])
}
