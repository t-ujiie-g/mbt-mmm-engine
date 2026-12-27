///|
#derive(FromJson)
priv struct PeriodSetCase {
  name : String
  periods : Array[Int32]
  channels : Array[GoldenCurve]
}

///|
#derive(FromJson)
priv struct PeriodTrialSet {
  periods : Array[Int32]
}

///|
/// Each of `trials` is a `PeriodTrialSet` and a `GoldenTrial`.
#derive(FromJson)
priv struct PeriodCurvesEntry {
  config : GoldenConfig
  multipliers : FixedArray[Double]
  draws : Array[FixedArray[Double]]
  sets : Array[PeriodSetCase]
  trials : Array[Json]
}

///|
#derive(FromJson)
priv struct PeriodCurvesGolden {
  weekly_3ch : PeriodCurvesEntry
  weekly_mixed : PeriodCurvesEntry
}

///|
/// Each dataset of period_curves.json: its series, its model and its entry.
fn period_curves_cases() -> Array[
  (@testdata.Dataset, @model.ModelData, PeriodCurvesEntry),
] raise {
  let golden : PeriodCurvesGolden = @json.from_json(
    @json.parse(@testdata.period_curves_golden),
  )
  let read = (fixture : String, entry : PeriodCurvesEntry) => {
    let dataset = @testdata.Dataset::parse(fixture)
    (dataset, dataset.model(to_config(entry.config)), entry)
  }
  [
    read(@testdata.weekly_3ch_fixture, golden.weekly_3ch),
    read(@testdata.weekly_mixed_fixture, golden.weekly_mixed),
  ]
}

///|
test "period_curves matches period_curves.json within 1e-10" {
  for case_ in period_curves_cases() {
    let (dataset, data, entry) = case_
    assert_eq(entry.sets.map(s => s.name), ["whole", "weeks", "apart", "bursts"])
    for set in entry.sets {
      let got = @post.period_curves(
        entry.draws,
        National(data),
        dataset.spend,
        set.periods,
        entry.multipliers,
      )
      check_curves(got, set.channels)
    }
  }
}

///|
test "over every period a draw's curve is its response curve and its marginal ROI, and at 0 it is 0" {
  let (dataset, data, entry) = period_curves_cases()[1]
  let t = data.n_times()
  let theta = entry.draws[0]
  let draw = national_draw(theta, data)
  let marginal = marginal_rois(theta, National(data))
  let ms : FixedArray[Double] = [0.0, 1.0, 2.0]
  let got = @post.period_curves(
    [theta],
    National(data),
    dataset.spend,
    Array::makei(t, s => s),
    ms,
  )
  assert_true(got.length() >= 1)
  for c in got {
    let curve = draw.response_curve(c.channel, ms)
    assert_eq(c.curve[0].q50, 0.0)
    assert_true(@num.within(c.curve[1].q50, curve[1], 1.0e-10))
    assert_true(@num.within(c.curve[2].q50, curve[2], 1.0e-10))
    assert_true(@num.within(c.marginal[1].q50, marginal[c.channel], 1.0e-10))
    assert_eq(c.boundary, 1.0)
  }
  // A channel without spend is left out.
  assert_true(got.length() < data.n_channels())
}

///|
test "over every period the curve follows a KPI with a value per unit and a variable on air from the first period" {
  let (dataset, _, entry) = period_curves_cases()[1]
  let t = dataset.kpi.length()
  // Every channel as it was, but on air in the first period.
  let first = (series : FixedArray[Double], v : Double) => {
    FixedArray::makei(t, s => if s == 0 { v } else { series[s] })
  }
  let data = {
    ..dataset,
    kpi_value: Some(4.0),
    media: dataset.media.map(x => first(x, x[60] + 1.0)),
    frequency: dataset.frequency.map(f => {
      if f.length() == 0 {
        f
      } else {
        first(f, 3.0)
      }
    }),
  }.model(to_config(entry.config))
  let theta = entry.draws[0]
  let draw = national_draw(theta, data)
  let marginal = marginal_rois(theta, National(data))
  let ms : FixedArray[Double] = [1.0, 2.0]
  let got = @post.period_curves(
    [theta],
    National(data),
    dataset.spend,
    Array::makei(t, s => s),
    ms,
  )
  assert_true(got.iter().any(c => data.spec.is_rf[c.channel]))
  for c in got {
    let curve = draw.response_curve(c.channel, ms)
    assert_true(@num.within(c.curve[0].q50, curve[0], 1.0e-10))
    assert_true(@num.within(c.curve[1].q50, curve[1], 1.0e-10))
    assert_true(@num.within(c.marginal[0].q50, marginal[c.channel], 1.0e-10))
  }
  // A set without the first period leaves what it was on air then out.
  let later = Array::makei(t - 1, s => s + 1)
  let rest = @post.period_curves(
    [theta],
    National(data),
    dataset.spend,
    later,
    [1.0],
  )
  let span = @post.spans([theta], National(data), dataset.kpi, dataset.spend, [
      (1, t - 1),
    ])[0]
  for c in rest {
    assert_true(
      @num.within(
        c.curve[0].q50,
        span.channels[c.channel].activity.q50,
        1.0e-10,
      ),
    )
  }
}

///|
test "at 1 a run of periods gives the activity of the span, and a reach and frequency curve is a line" {
  let (dataset, data, entry) = period_curves_cases()[1]
  let ms : FixedArray[Double] = [0.0, 1.0, 2.0, 3.0]
  let got = @post.period_curves(
    entry.draws,
    National(data),
    dataset.spend,
    [60, 61, 62, 63],
    ms,
  )
  let span = @post.spans(
      entry.draws,
      National(data),
      dataset.kpi,
      dataset.spend,
      [(60, 4)],
    )[0]
  let mut lines = 0
  for c in got {
    assert_true(
      @num.within(
        c.curve[1].mean,
        span.channels[c.channel].activity.mean,
        1.0e-10,
      ),
    )
    let step1 = c.curve[2].mean - c.curve[1].mean
    let step2 = c.curve[3].mean - c.curve[2].mean
    if data.spec.is_rf[c.channel] {
      lines += 1
      assert_true(@num.within(step1, step2, 1.0e-9))
      assert_true(@num.within(c.marginal[0].mean, c.marginal[3].mean, 1.0e-12))
    } else {
      assert_true(step1 > step2 && step2 > 0.0)
      assert_true(c.marginal[0].mean > c.marginal[3].mean)
    }
  }
  assert_eq(lines, 1)
}

///|
test "period_curves refuses an empty set, a period outside the data and a bad multiplier" {
  let (dataset, data, entry) = period_curves_cases()[0]
  let t = data.n_times()
  let draws = entry.draws[:1].to_owned()
  for case_ in [([], -1), ([0, -1], -1), ([t], t)] {
    let (periods, bad) = case_
    let got = Ok(
      @post.period_curves(draws, National(data), dataset.spend, periods, [1.0]),
    ) catch {
      e => Err(e)
    }
    assert_true(got is Err(@post.PeriodSet(period=p)) && p == bad)
  }
  for m in [-0.5, @double.not_a_number, @double.infinity] {
    let got = Ok(
      @post.period_curves(draws, National(data), dataset.spend, [1, 2], [m]),
    ) catch {
      e => Err(e)
    }
    assert_true(got is Err(@post.Multiplier(..)))
  }
}

///|
test "period_trial matches period_curves.json within 1e-10" {
  for case_ in period_curves_cases() {
    let (dataset, data, entry) = case_
    assert_eq(entry.trials.length(), 2)
    for golden in entry.trials {
      let { periods, } : PeriodTrialSet = @json.from_json(golden)
      let want : GoldenTrial = @json.from_json(golden)
      let got = @post.period_trial(
        entry.draws,
        National(data),
        dataset.spend,
        periods,
        want.multipliers,
      )
      check_trial(got, want)
    }
  }
}

///|
test "a trial at the present spend changes nothing, and its total is the changes added draw by draw" {
  let (dataset, data, entry) = period_curves_cases()[1]
  let c = data.n_channels()
  let periods = [60, 61, 62, 63]
  let same = @post.period_trial(
    entry.draws,
    National(data),
    dataset.spend,
    periods,
    FixedArray::make(c, 1.0),
  )
  for ch in same.channels {
    assert_eq(ch.change.q50, 0.0)
  }
  assert_eq(same.total.q50, 0.0)
  let ms = FixedArray::makei(c, i => 0.5 + i.to_double())
  let one = @post.period_trial(
    entry.draws[:1].to_owned(),
    National(data),
    dataset.spend,
    periods,
    ms,
  )
  let mut added = 0.0
  for ch in one.channels {
    added += ch.change.q50
  }
  assert_true(@num.within(one.total.q50, added, 1.0e-12))
  let many = @post.period_trial(
    entry.draws,
    National(data),
    dataset.spend,
    periods,
    ms,
  )
  let mut means = 0.0
  for ch in many.channels {
    means += ch.change.mean
  }
  assert_true(@num.within(many.total.mean, means, 1.0e-9))
  let wrong = Ok(
    @post.period_trial(entry.draws, National(data), dataset.spend, periods, [
      1.0,
    ]),
  ) catch {
    e => Err(e)
  }
  assert_true(wrong is Err(@post.MultiplierCount(expected=e, got=1)) && e == c)
  let bad = Ok(
    @post.period_trial(
      entry.draws,
      National(data),
      dataset.spend,
      periods,
      FixedArray::make(c, -1.0),
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(bad is Err(@post.Multiplier(..)))
}

///|
test "a period twice counts once, a set without the variable never ends, and a channel without spend is left out of a trial" {
  let (dataset, data, entry) = period_curves_cases()[1]
  let ms : FixedArray[Double] = [0.0, 1.0, 2.0]
  let once = @post.period_curves(
    entry.draws,
    National(data),
    dataset.spend,
    [60, 61],
    ms,
  )
  let twice = @post.period_curves(
    entry.draws,
    National(data),
    dataset.spend,
    [61, 60, 61],
    ms,
  )
  assert_eq(once.length(), twice.length())
  for j, a in once {
    assert_eq(a.spend, twice[j].spend)
    assert_eq(a.curve[2].mean, twice[j].curve[2].mean)
  }
  // Spend where the variable is 0: the spend seen never ends, and it brings nothing.
  let c = data.n_channels()
  let off_air = Array::makei(c, i => i).filter(i => {
    data.spec.spend_total[i] > 0.0 && data.media[i].contains(0.0)
  })
  assert_true(off_air.length() >= 1)
  let i = off_air[0]
  let quiet = data.media[i].search(0.0).unwrap()
  let spend = dataset.spend.mapi((k, series) => {
    FixedArray::makei(series.length(), s => {
      if k == i && s == quiet {
        1.0
      } else {
        series[s]
      }
    })
  })
  let got = @post.period_curves(entry.draws, National(data), spend, [quiet], ms).filter(x => {
      x.channel == i
    },
  )
  assert_eq(got[0].boundary, @double.infinity)
  assert_eq(got[0].curve[2].mean, 0.0)
  // A channel without spend is left out of a trial, whatever its multiplier.
  let free = Array::makei(c, k => k).filter(k => {
    !(data.spec.spend_total[k] > 0.0)
  })
  assert_true(free.length() >= 1)
  let ms5 = FixedArray::makei(c, k => if free.contains(k) { 5.0 } else { 1.0 })
  let trial = @post.period_trial(
    entry.draws,
    National(data),
    dataset.spend,
    [60, 61],
    ms5,
  )
  assert_true(!trial.channels.iter().any(x => free.contains(x.channel)))
  let mut present = 0.0
  for x in trial.channels {
    present += x.spend
  }
  assert_eq(trial.spend, present)
  assert_eq(trial.tried, present)
}

///|
#derive(FromJson)
priv struct GoldenTotals {
  channels : Array[Int32]
  spend : Json
  boundary : Json
  total : GoldenSummary
  roas : GoldenSummary
  marginal : GoldenSummary
}

///|
/// The draws of the outcome model, then of each mediator.
#derive(FromJson)
priv struct PeriodTotalsEntry {
  draws : Array[Array[FixedArray[Double]]]
  moved_by : Array[Array[Int32]]
  totals : Array[GoldenTotals]
}

///|
#derive(FromJson)
priv struct PeriodTotalsDatasets {
  weekly_3ch : PeriodTotalsEntry
  weekly_mixed : PeriodTotalsEntry
  geo_small : PeriodTotalsEntry
  funnel_weekly : PeriodTotalsEntry
}

///|
#derive(FromJson)
priv struct PeriodTotalsGolden {
  sets : Array[Array[Int32]]
  multipliers : FixedArray[Double]
  datasets : PeriodTotalsDatasets
}

///|
test "period_totals matches period_totals.json within 1e-10, spend and boundary within 1e-12" {
  let { sets, multipliers, datasets, } : PeriodTotalsGolden = @json.from_json(
    @json.parse(@testdata.period_totals_golden),
  )
  let check = (
    entry : PeriodTotalsEntry,
    model : @model.Model,
    spend : Array[FixedArray[Double]],
    mediators : Array[@post.Mediator],
  ) => {
    let got = @post.period_totals(
      entry.draws[0],
      model,
      spend,
      sets,
      multipliers,
      mediators~,
    )
    assert_eq(got.length(), entry.totals.length())
    for j, want in entry.totals {
      let found = got[j]
      assert_eq(found.channels, want.channels)
      assert_true(close(found.spend, number(want.spend), 1.0e-12))
      assert_true(close(found.boundary, number(want.boundary), 1.0e-12))
      assert_true(summaries_close(found.total, want.total, 1.0e-10))
      assert_true(summaries_close(found.roas, want.roas, 1.0e-10))
      assert_true(summaries_close(found.marginal, want.marginal, 1.0e-10))
    }
  }
  for
    case_ in [
      (@testdata.weekly_3ch_fixture, datasets.weekly_3ch),
      (@testdata.weekly_mixed_fixture, datasets.weekly_mixed),
    ] {
    let dataset = @testdata.Dataset::parse(case_.0)
    check(case_.1, National(dataset.fixture_model()), dataset.spend, [])
  }
  let geo = @testdata.GeoDataset::parse(@testdata.geo_small_fixture)
  check(datasets.geo_small, geo.model(), country_spend(geo), [])
  let entry = datasets.funnel_weekly
  let inputs = @testdata.funnel_inputs("funnel_weekly")
  let mediators : Array[@post.Mediator] = []
  for j, moved_by in entry.moved_by {
    mediators.push({
      model: inputs[1 + j].model(),
      draws: entry.draws[1 + j],
      moved_by,
    })
  }
  let spend = country_spend(inputs[0])
  let of_channels = spend[:spend.length() - mediators.length()].to_owned()
  check(entry, inputs[0].model(), of_channels, mediators)
}

///|
test "the totals of one channel are its curve, a set without spend has none, and roas is the total per unit" {
  let (dataset, data, entry) = period_curves_cases()[0]
  let spend = dataset.spend.mapi((i, series) => {
    series.mapi((t, v) => {
      if t is (30..<34) || (t is (20..<24) && i > 0) {
        0.0
      } else {
        v
      }
    })
  })
  let one = Array::makei(4, k => 20 + k)
  let none = Array::makei(4, k => 30 + k)
  let ms : FixedArray[Double] = [0.0, 1.0, 2.0]
  let totals = (sets : Array[Array[Int32]]) => {
    @post.period_totals(entry.draws, National(data), spend, sets, ms)
  }
  let got = totals([one, none, [60, 61]])
  let curve = @post.period_curves(entry.draws, National(data), spend, one, ms)[0]
  assert_eq(got[0].channels, [0])
  assert_eq(got[0].spend, curve.spend)
  assert_eq(got[0].boundary, curve.boundary)
  for k, m in ms {
    let { total, roas, marginal, .. } = got[0]
    assert_eq(total[k].q05, curve.curve[k].q05)
    assert_eq(total[k].mean, curve.curve[k].mean)
    assert_eq(marginal[k].q95, curve.marginal[k].q95)
    if m == 0.0 {
      assert_true(roas[k].mean.is_nan())
    } else {
      let back = roas[k].mean * m * got[0].spend / data.spec.kpi_value
      assert_true(@num.within(back, total[k].mean, 1.0e-12))
    }
    assert_true(got[1].total[k].mean.is_nan())
    assert_true(got[1].roas[k].mean.is_nan())
    assert_true(got[1].marginal[k].mean.is_nan())
  }
  assert_eq(got[1].channels, [])
  assert_eq(got[1].spend, 0.0)
  assert_true(got[1].boundary.is_nan())
  // Each set stands alone.
  assert_eq(got[2].total[1].q50, totals([[60, 61]])[0].total[1].q50)
}

///|
test "period_totals refuses a bad set wherever it stands, a bad multiplier and a short spend" {
  let (dataset, data, entry) = period_curves_cases()[0]
  let refusal = (
    spend : Array[FixedArray[Double]],
    sets : Array[Array[Int32]],
    m : Double,
  ) => {
    Ok(@post.period_totals(entry.draws, National(data), spend, sets, [m])) catch {
      e => Err(e)
    }
  }
  assert_true(
    refusal(dataset.spend, [[1], []], 1.0) is Err(@post.PeriodSet(..)),
  )
  assert_true(
    refusal(dataset.spend, [[1], [data.n_times()]], 1.0)
    is Err(@post.PeriodSet(..)),
  )
  assert_true(refusal(dataset.spend, [[1]], -1.0) is Err(@post.Multiplier(..)))
  assert_true(
    refusal(
      dataset.spend.map(x => FixedArray::from_array(x[1:].to_owned())),
      [[1]],
      1.0,
    )
    is Err(@post.SeriesLength(..)),
  )
}
