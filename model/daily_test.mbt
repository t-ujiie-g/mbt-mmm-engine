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
      assert_true(@testdata.all_within(base[j], column, 1.0e-14))
    }
    let spend = if expected.n_channels == 0 { [] } else { [d.spend] }
    let coef_sd = @model.coef_sd(config, base.length())
    assert_true(@testdata.all_within(coef_sd, expected.coef_sd, 0.0))
    let data = @model.build_model_data(
      d.kpi,
      spend,
      base,
      config.max_lag,
      coef_sd~,
    )
    assert_eq(data.n_params(), expected.n_params)
    assert_density_matches(National(data), expected.points)
  }
}

///|
test "base_design refuses a day of the week out of range" {
  let config = { ..@model.default_config(30, 365.25), first_weekday: 7, }
  let got = refusal(() => @model.base_design(30, config, []))
  assert_true(got is Some(@transform.FirstWeekday(first_weekday=7)))
}

///|
test "the default config has no weekday columns" {
  assert_eq(
    @model.default_config(730, 365.25).first_weekday,
    @transform.NO_WEEKDAY,
  )
}
