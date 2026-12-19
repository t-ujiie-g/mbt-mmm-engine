///|
#derive(FromJson)
priv struct DailyConfig {
  n_knots : Int32
  fourier_order : Int32
  period : Double
  max_lag : Int32
  season_sd : Double
  season_power : Double
  first_weekday : Int32
}

///|
#derive(FromJson)
priv struct DailyDataset {
  kpi : FixedArray[Double]
  spend : FixedArray[Double]
  config : DailyConfig
}

///|
#derive(FromJson)
priv struct DailyModel {
  base : Array[Array[Double]]
  coef_sd : Array[Double]
  n_channels : Int32
  n_params : Int32
  points : Array[Point]
}

///|
#derive(FromJson)
priv struct DailyGolden {
  dataset : DailyDataset
  models : Map[String, DailyModel]
}

///|
fn daily_config(c : DailyConfig) -> @model.Config {
  {
    n_knots: c.n_knots,
    fourier_order: c.fourier_order,
    period: c.period,
    max_lag: c.max_lag,
    season_sd: c.season_sd,
    season_power: c.season_power,
    group_rho: 0.0,
    first_weekday: c.first_weekday,
  }
}

///|
test "a model of days with weekday columns, with and without its channel, matches daily.json" {
  let golden : DailyGolden = @json.from_json(
    @json.parse(@testdata.daily_golden),
  )
  let d = golden.dataset
  let config = daily_config(d.config)
  let t = d.kpi.length()
  let base = @model.base_design(t, config, [])
  for name in ["no_channels", "one_channel"] {
    let expected = golden.models.get(name).unwrap()
    assert_eq(base.length(), expected.base.length())
    for j, column in expected.base {
      for i, value in column {
        assert_true(@num.within(base[j][i], value, 1.0e-14))
      }
    }
    let spend = if expected.n_channels == 0 { [] } else { [d.spend] }
    let coef_sd = @model.coef_sd(config, base.length())
    for j, sd in expected.coef_sd {
      assert_eq(coef_sd[j], sd)
    }
    let data = @model.build_model_data(
      d.kpi,
      spend,
      base,
      config.max_lag,
      coef_sd~,
    )
    assert_eq(data.n_params(), expected.n_params)
    let work = @model.Workspace::new(data)
    let grad = FixedArray::make(data.n_params(), 0.0)
    for point in expected.points {
      let logp = @model.logp_and_grad(point.theta, data, work, grad)
      assert_true(@num.within(logp, point.logp, 1.0e-10))
      for i, value in point.grad {
        assert_true(@num.within(grad[i], value, 1.0e-8))
      }
    }
  }
}

///|
test "base_design refuses a day of the week out of range" {
  let config = { ..@model.default_config(30, 365.25), first_weekday: 7, }
  let got = Ok(@model.base_design(30, config, [])) catch { e => Err(e) }
  assert_true(got is Err(FirstWeekday(first_weekday=7)))
}

///|
test "the default config has no weekday columns" {
  assert_eq(
    @model.default_config(730, 365.25).first_weekday,
    @transform.NO_WEEKDAY,
  )
}
