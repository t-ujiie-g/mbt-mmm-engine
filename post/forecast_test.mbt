///|
/// `media` and `frequency` are periods x channels; each of `cases` is a
/// `GoldenPlan` and the `GoldenForecast` of it.
#derive(FromJson)
priv struct ForecastEntry {
  config : GoldenConfig
  media_median : Array[Double]
  draws : Array[FixedArray[Double]]
  media : Array[Array[Double]]
  frequency : Array[Array[Double]]?
  cases : Array[Json]
}

///|
/// The baseline columns of the first case, and the media and frequency of all of
/// them, one series per channel.
fn ForecastEntry::first_plan(
  self : ForecastEntry,
) -> (
  Array[FixedArray[Double]],
  Array[FixedArray[Double]],
  Array[FixedArray[Double]],
) raise {
  let plan : GoldenPlan = @json.from_json(self.cases[0])
  let frequency = self.frequency.map_or([], columns)
  (columns(plan.future_base), columns(self.media), frequency)
}

///|
#derive(FromJson)
priv struct ForecastGolden {
  weekly_3ch : ForecastEntry
  weekly_mixed : ForecastEntry
}

///|
/// Each dataset of forecast.json: its model, its history and its entry.
fn forecast_cases() -> Array[
  (@model.ModelData, @testdata.Dataset, ForecastEntry),
] raise {
  let golden : ForecastGolden = @json.from_json(
    @json.parse(@testdata.forecast_golden),
  )
  let history = @testdata.Dataset::parse
  [
    (
      spend_model(golden.weekly_3ch.config),
      history(@testdata.weekly_3ch_fixture),
      golden.weekly_3ch,
    ),
    (
      channel_model(@testdata.weekly_mixed_fixture, golden.weekly_mixed.config),
      history(@testdata.weekly_mixed_fixture),
      golden.weekly_mixed,
    ),
  ]
}

///|
test "the median media is scaled by is the one forecast.json reads" {
  for case_ in forecast_cases() {
    let (data, _, entry) = case_
    assert_true(all_close(data.spec.media_median, entry.media_median, 1.0e-15))
  }
}

///|
/// The future baseline of a national model, each control one series for the
/// country.
fn future_base_design(
  n_times : Int32,
  config : @model.Config,
  horizon : Int32,
  controls : Array[FixedArray[Double]],
  planned : Array[FixedArray[Double]?],
) -> (Array[FixedArray[Double]], Array[Int32]) raise @post.PlanError {
  @post.geo_future_base_design(
    n_times,
    config,
    horizon,
    controls.map(values => Nationwide(values)),
    planned,
  )
}

///|
test "future_base_design matches forecast.json within 1e-12, controls assumed as there" {
  for case_ in forecast_cases() {
    let (data, history, entry) = case_
    for golden in entry.cases {
      let plan : GoldenPlan = @json.from_json(golden)
      let design = future_base_design(
        data.n_times(),
        to_config(entry.config),
        plan.future_base.length(),
        history.controls,
        plan.controls(),
      )
      assert_eq(design.0.length(), data.n_base())
      plan.check_base(design)
    }
  }
}

///|
test "forecast matches forecast.json within 1e-10" {
  for case_ in forecast_cases() {
    let (data, _, entry) = case_
    for golden in entry.cases {
      let plan : GoldenPlan = @json.from_json(golden)
      let got = @post.forecast(
        entry.draws,
        National(data),
        columns(plan.future_base),
        columns(entry.media),
        frequency=entry.frequency.map_or([], columns),
        noise_seed?=plan.seed(),
      )
      assert_eq(got.predicted is Some(_), plan.seed() is Some(_))
      check_forecast(got, @json.from_json(golden))
    }
  }
}

///|
test "expected is baseline plus contributions, and the totals add up, in each draw" {
  let (data, _, entry) = forecast_cases()[1]
  let c = data.n_channels()
  let (base, media, frequency) = entry.first_plan()
  for theta in entry.draws[:3] {
    let got = @post.forecast([theta], National(data), base, media, frequency~)
    let mut total = 0.0
    let mut uplift = 0.0
    for h, expected in got.expected {
      let mut fit = got.baseline[h].mean
      for i in 0..<c {
        fit += got.contributions[i][h].mean
      }
      assert_true(@num.within(expected.mean, fit, 1.0e-12))
      total += expected.mean
    }
    for i in 0..<c {
      let mut sum = 0.0
      for h in 0..<got.expected.length() {
        sum += got.contributions[i][h].mean
      }
      assert_true(@num.within(got.channel_totals[i].mean, sum, 1.0e-12))
      uplift += sum
    }
    assert_true(@num.within(got.expected_total.mean, total, 1.0e-12))
    assert_true(@num.within(got.uplift.mean, uplift, 1.0e-12))
    assert_true(got.predicted is None && got.predicted_total is None)
  }
}

///|
test "with no planned spend only the carryover remains, and it fades" {
  let (data, _, entry) = forecast_cases()[0]
  let c = data.n_channels()
  let horizon = 30
  let base = Array::makei(data.n_base(), _ => FixedArray::make(horizon, 0.0))
  let none = Array::makei(c, _ => FixedArray::make(horizon, 0.0))
  let got = @post.forecast([entry.draws[0]], National(data), base, none)
  for i in 0..<c {
    let series = got.contributions[i]
    let last = data.media[i][data.n_times() - 1]
    assert_eq(series[0].mean > 0.0, last > 0.0)
    for h in 1..<horizon {
      assert_true(series[h].mean <= series[h - 1].mean)
    }
    // Past max_lag periods the history no longer reaches the plan.
    assert_eq(series[data.spec.max_lag].mean, 0.0)
  }
}

///|
test "the same noise seed gives the same predicted KPI, another seed another" {
  let (data, _, entry) = forecast_cases()[0]
  let (base, media, _) = entry.first_plan()
  let run = (seed : UInt64) => {
    @post.forecast(entry.draws, National(data), base, media, noise_seed=seed).predicted_total.unwrap().mean
  }
  assert_eq(run(1), run(1))
  assert_true(run(1) != run(2))
}

///|
test "forecast refuses a plan it cannot use" {
  let (data, _, entry) = forecast_cases()[1]
  let c = data.n_channels()
  let (base, media, frequency) = entry.first_plan()
  let draws = [entry.draws[0]]
  let refused = (
    base : Array[FixedArray[Double]],
    media : Array[FixedArray[Double]],
    frequency : Array[FixedArray[Double]],
  ) => {
    try {
      let _ = @post.forecast(draws, National(data), base, media, frequency~)
      "accepted"
    } catch {
      @post.MediaPlan(channel~) => "media \{channel}"
      @post.FrequencyPlan(channel~) => "frequency \{channel}"
      @post.BaseColumns(expected~, got~) => "base \{expected} \{got}"
      _ => "other"
    }
  }
  // Series i with value v in period 2, or of 3 periods when v is None.
  let changed = (series : Array[FixedArray[Double]], i : Int32, v : Double?) => {
    series.mapi((j, values) => {
      guard j == i else { values }
      match v {
        None => FixedArray::makei(3, h => values[h])
        Some(v) =>
          FixedArray::makei(values.length(), h => {
            if h == 2 {
              v
            } else {
              values[h]
            }
          })
      }
    })
  }
  let rf = Array::makei(c, i => i).filter(i => data.spec.is_rf[i])[0]
  let k = data.n_base()
  assert_eq(refused(base, media, frequency), "accepted")
  assert_eq(refused(base, changed(media, 1, None), frequency), "media 1")
  assert_eq(refused(base, changed(media, 0, Some(-1.0)), frequency), "media 0")
  assert_eq(refused(base, [media[0]], frequency), "media 1")
  assert_eq(
    refused(base, media, changed(frequency, rf, Some(@double.not_a_number))),
    "frequency \{rf}",
  )
  assert_eq(refused(base, media, []), "frequency \{rf}")
  assert_eq(
    refused(base, media, Array::makei(rf, i => frequency[i])),
    "frequency \{rf}",
  )
  assert_eq(
    refused(Array::makei(k - 1, j => base[j + 1]), media, frequency),
    "base \{k} \{k - 1}",
  )
  assert_eq(
    refused(changed(base, 1, None), media, frequency),
    "base \{base[0].length()} 3",
  )
}

///|
test "future_base_design: the trend at its last knot, controls at their mean unless planned" {
  let config = to_config({
    n_knots: 3,
    fourier_order: 1,
    period: 4.0,
    max_lag: 0,
  })
  let controls : Array[FixedArray[Double]] = [
    [1.0, 3.0, 1.0, 3.0],
    [5.0, 5.0, 5.0, 5.0],
  ]
  let (base, assumed) = future_base_design(4, config, 2, controls, [
    None,
    Some([7.0, 5.0]),
  ])
  assert_eq(assumed, [0])
  assert_eq(base.length(), 3 + 2 + 2)
  assert_eq(base[0], [0.0, 0.0])
  assert_eq(base[1], [0.0, 0.0])
  assert_eq(base[2], [1.0, 1.0])
  // t = 4 and 5 with a period of 4: angles 2 pi and 2.5 pi.
  assert_true(@num.within(base[3][1], 1.0, 1.0e-15))
  assert_true(@num.within(base[4][0], 1.0, 1.0e-15))
  assert_eq(base[5], [0.0, 0.0])
  // A constant history gives 0 whatever is planned.
  assert_eq(base[6], [0.0, 0.0])
  // Mean 2 and standard deviation 1: 4 is 2 standard deviations above.
  let (planned_base, _) = future_base_design(4, config, 1, controls, [
    Some([4.0]),
  ])
  assert_eq(planned_base[5], [2.0])
  let (_, everything) = future_base_design(4, config, 1, controls, [])
  assert_eq(everything, [0, 1])
}

///|
test "future_base_design refuses a negative horizon and a plan with no control" {
  let config = @testdata.fixture_config(10, 52.0)
  let controls = [FixedArray::makei(10, s => s.to_double())]
  let refused = (horizon : Int32, plan : Array[FixedArray[Double]?]) => {
    try {
      let _ = future_base_design(10, config, horizon, controls, plan)
      "accepted"
    } catch {
      Horizon(horizon~) => "horizon \{horizon}"
      ControlPlan(control~) => "control \{control}"
      _ => "other"
    }
  }
  assert_eq(refused(0, []), "accepted")
  assert_eq(refused(-1, []), "horizon -1")
  assert_eq(refused(2, [None, Some([1.0, 2.0])]), "control 1")
}

///|
test "future_base_design refuses a control's plan of the wrong length or not finite" {
  let config = @testdata.fixture_config(10, 52.0)
  let controls = [FixedArray::makei(10, s => s.to_double())]
  for plan in [FixedArray::make(2, 1.0), [1.0, @double.infinity, 1.0]] {
    let raised = try {
      let _ = future_base_design(10, config, 3, controls, [Some(plan)])
      false
    } catch {
      ControlPlan(control=0) => true
      _ => false
    }
    assert_true(raised)
  }
}

///|
test "future_base_design standardises a control far from 0 around its mean" {
  let config = to_config({
    n_knots: 1,
    fourier_order: 0,
    period: 52.0,
    max_lag: 0,
  })
  let level = 1.0e8
  let history : FixedArray[Double] = [
    level + 0.1,
    level - 0.3,
    level + 0.2,
    level,
  ]
  let (base, _) = future_base_design(4, config, 1, [history], [
    Some([level + 0.5]),
  ])
  // In exact arithmetic on these doubles; the standard deviation as a
  // difference of squares would give 2.6726124134349543.
  assert_true(@num.within(base[1][0], 2.6726124361921126, 1.0e-12))
}

///|
test "forecast of a model with a single baseline column" {
  let dataset = @testdata.Dataset::parse(@testdata.weekly_3ch_fixture)
  let config = to_config({
    n_knots: 1,
    fourier_order: 0,
    period: 52.0,
    max_lag: @model.MAX_LAG,
  })
  let data = { ..dataset, controls: [], }.model(config)
  assert_eq(data.n_base(), 1)
  let theta = FixedArray::make(data.n_params(), 0.0)
  theta[data.n_params() - 2] = 0.5
  let horizon = 3
  let media = Array::makei(data.n_channels(), i => {
    FixedArray::make(horizon, data.spec.media_median[i])
  })
  let got = @post.forecast(
    [theta],
    National(data),
    [FixedArray::make(horizon, 1.0)],
    media,
  )
  assert_eq(got.expected.length(), horizon)
  let b = @model.constrain(theta, data).b[0]
  for h in 0..<horizon {
    assert_true(
      @num.within(
        got.baseline[h].mean,
        b * data.spec.y_std + data.spec.y_mean,
        1.0e-12,
      ),
    )
  }
}
