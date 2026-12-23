///|
#derive(FromJson)
priv struct PeriodCurveCase {
  channel : Int32
  spend : Double
  boundary : Json
  curve : GoldenSummary
  marginal : GoldenSummary
}

///|
#derive(FromJson)
priv struct PeriodSetCase {
  name : String
  periods : Array[Int32]
  channels : Array[PeriodCurveCase]
}

///|
#derive(FromJson)
priv struct PeriodTrialChannelCase {
  channel : Int32
  spend : Double
  boundary : Json
  multiplier : Double
  curve : GoldenSummary
  change : GoldenSummary
  marginal : GoldenSummary
}

///|
#derive(FromJson)
priv struct PeriodTrialCase {
  periods : Array[Int32]
  multipliers : FixedArray[Double]
  channels : Array[PeriodTrialChannelCase]
  total : GoldenSummary
  spend : Double
  tried : Double
}

///|
#derive(FromJson)
priv struct PeriodCurvesEntry {
  config : GoldenConfig
  multipliers : FixedArray[Double]
  draws : Array[FixedArray[Double]]
  sets : Array[PeriodSetCase]
  trials : Array[PeriodTrialCase]
}

///|
#derive(FromJson)
priv struct PeriodCurvesGolden {
  weekly_3ch : PeriodCurvesEntry
  weekly_mixed : PeriodCurvesEntry
}

///|
test "period_curves matches period_curves.json within 1e-10" {
  let golden : PeriodCurvesGolden = @json.from_json(
    @json.parse(@testdata.period_curves_golden),
  )
  for
    case_ in [
      (@testdata.weekly_3ch_fixture, golden.weekly_3ch),
      (@testdata.weekly_mixed_fixture, golden.weekly_mixed),
    ] {
    let (fixture, entry) = case_
    let dataset = @testdata.Dataset::parse(fixture)
    let data = dataset.model(to_config(entry.config))
    assert_eq(entry.sets.map(s => s.name), ["whole", "weeks", "apart", "bursts"])
    for set in entry.sets {
      let got = @post.period_curves(
        entry.draws,
        National(data),
        dataset.spend,
        set.periods,
        entry.multipliers,
      )
      assert_eq(got.map(c => c.channel), set.channels.map(c => c.channel))
      for j, want in set.channels {
        let found = got[j]
        assert_true(@num.within(found.spend, want.spend, 1.0e-12))
        assert_true(@num.within(found.boundary, number(want.boundary), 1.0e-12))
        for k in 0..<entry.multipliers.length() {
          let at = v => item(v, k)
          assert_true(summary_close(found.curve[k], want.curve, at, 1.0e-10))
          assert_true(
            summary_close(found.marginal[k], want.marginal, at, 1.0e-10),
          )
        }
      }
    }
  }
}

///|
test "over every period a draw's curve is its response curve and its marginal ROI, and at 0 it is 0" {
  let golden : PeriodCurvesGolden = @json.from_json(
    @json.parse(@testdata.period_curves_golden),
  )
  let entry = golden.weekly_mixed
  let dataset = @testdata.Dataset::parse(@testdata.weekly_mixed_fixture)
  let data = dataset.model(to_config(entry.config))
  let t = data.n_times()
  let theta = entry.draws[0]
  let draw = national_draw(theta, data)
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
    assert_true(
      @num.within(c.marginal[1].q50, draw.marginal_roi(c.channel), 1.0e-10),
    )
    assert_eq(c.boundary, 1.0)
  }
  // A channel without spend is left out.
  assert_true(got.length() < data.n_channels())
}

///|
test "over every period the curve follows a KPI with a value per unit and a variable on air from the first period" {
  let golden : PeriodCurvesGolden = @json.from_json(
    @json.parse(@testdata.period_curves_golden),
  )
  let entry = golden.weekly_mixed
  let dataset = @testdata.Dataset::parse(@testdata.weekly_mixed_fixture)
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
    assert_true(
      @num.within(c.marginal[0].q50, draw.marginal_roi(c.channel), 1.0e-10),
    )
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
  let golden : PeriodCurvesGolden = @json.from_json(
    @json.parse(@testdata.period_curves_golden),
  )
  let entry = golden.weekly_mixed
  let dataset = @testdata.Dataset::parse(@testdata.weekly_mixed_fixture)
  let data = dataset.model(to_config(entry.config))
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
  let golden : PeriodCurvesGolden = @json.from_json(
    @json.parse(@testdata.period_curves_golden),
  )
  let dataset = @testdata.Dataset::parse(@testdata.weekly_3ch_fixture)
  let data = dataset.model(to_config(golden.weekly_3ch.config))
  let t = data.n_times()
  let draws = golden.weekly_3ch.draws[:1].to_owned()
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
  let golden : PeriodCurvesGolden = @json.from_json(
    @json.parse(@testdata.period_curves_golden),
  )
  for
    case_ in [
      (@testdata.weekly_3ch_fixture, golden.weekly_3ch),
      (@testdata.weekly_mixed_fixture, golden.weekly_mixed),
    ] {
    let (fixture, entry) = case_
    let dataset = @testdata.Dataset::parse(fixture)
    let data = dataset.model(to_config(entry.config))
    assert_eq(entry.trials.length(), 2)
    for trial in entry.trials {
      let got = @post.period_trial(
        entry.draws,
        National(data),
        dataset.spend,
        trial.periods,
        trial.multipliers,
      )
      assert_eq(
        got.channels.map(c => c.channel),
        trial.channels.map(c => c.channel),
      )
      for j, want in trial.channels {
        let found = got.channels[j]
        assert_eq(found.multiplier, want.multiplier)
        assert_true(@num.within(found.spend, want.spend, 1.0e-12))
        assert_true(@num.within(found.boundary, number(want.boundary), 1.0e-12))
        assert_true(summary_close(found.curve, want.curve, whole, 1.0e-10))
        assert_true(summary_close(found.change, want.change, whole, 1.0e-10))
        assert_true(
          summary_close(found.marginal, want.marginal, whole, 1.0e-10),
        )
      }
      assert_true(summary_close(got.total, trial.total, whole, 1.0e-10))
      assert_true(@num.within(got.spend, trial.spend, 1.0e-12))
      assert_true(@num.within(got.tried, trial.tried, 1.0e-12))
    }
  }
}

///|
test "a trial at the present spend changes nothing, and its total is the changes added draw by draw" {
  let golden : PeriodCurvesGolden = @json.from_json(
    @json.parse(@testdata.period_curves_golden),
  )
  let entry = golden.weekly_mixed
  let dataset = @testdata.Dataset::parse(@testdata.weekly_mixed_fixture)
  let data = dataset.model(to_config(entry.config))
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
  let golden : PeriodCurvesGolden = @json.from_json(
    @json.parse(@testdata.period_curves_golden),
  )
  let entry = golden.weekly_mixed
  let dataset = @testdata.Dataset::parse(@testdata.weekly_mixed_fixture)
  let data = dataset.model(to_config(entry.config))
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
  let paid = Array::makei(c, i => i).filter(i => data.spec.spend_total[i] > 0.0)
  let i = paid[0]
  let mut quiet = -1
  for s, v in data.media[i] {
    if v == 0.0 && quiet < 0 {
      quiet = s
    }
  }
  if quiet >= 0 {
    let spend = dataset.spend.mapi((k, series) => {
      FixedArray::makei(series.length(), s => {
        if k == i && s == quiet {
          1.0
        } else {
          series[s]
        }
      })
    })
    let got = @post.period_curves(
      entry.draws,
      National(data),
      spend,
      [quiet],
      ms,
    ).filter(x => x.channel == i)
    assert_eq(got[0].boundary, @double.infinity)
    assert_eq(got[0].curve[2].mean, 0.0)
  }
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
