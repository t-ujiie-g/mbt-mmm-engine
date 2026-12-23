///|
/// The forecast of a model is a `GoldenPlan`, this and a `GoldenForecast`.
#derive(FromJson)
priv struct DailyForecast {
  draws : Array[FixedArray[Double]]
  media : Array[FixedArray[Double]]
}

///|
#derive(FromJson)
priv struct DailyModel {
  n_channels : Int32
  forecast : Json
}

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
fn DailyDataset::config(self : DailyDataset) -> @model.Config {
  let c = self.config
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
/// The model of the days with the channels of `spend`.
fn DailyDataset::model(
  self : DailyDataset,
  spend : Array[FixedArray[Double]],
) -> @model.ModelData raise {
  let config = self.config()
  let base = @model.base_design(self.kpi.length(), config, [])
  @model.build_model_data(
    self.kpi,
    spend,
    base,
    config.max_lag,
    coef_sd=@model.coef_sd(config, base.length()),
  )
}

///|
#derive(FromJson)
priv struct DailyGolden {
  dataset : DailyDataset
  models : Map[String, DailyModel]
}

///|
test "a forecast of a model of days continues its weekdays, with and without its channel, as daily.json" {
  let { dataset, models, } : DailyGolden = @json.from_json(
    @json.parse(@testdata.daily_golden),
  )
  for name in ["no_channels", "one_channel"] {
    let { n_channels, forecast, } = models[name]
    let plan : GoldenPlan = @json.from_json(forecast)
    let { draws, media, } : DailyForecast = @json.from_json(forecast)
    let data = dataset.model(if n_channels == 0 { [] } else { [dataset.spend] })
    let design = future_base_design(
      dataset.kpi.length(),
      dataset.config(),
      plan.future_base.length(),
      [],
      [],
    )
    assert_eq(design.0.length(), data.n_base())
    plan.check_base(design)
    let got = @post.forecast(
      draws,
      National(data),
      design.0,
      media,
      noise_seed?=plan.seed(),
    )
    assert_true(got.predicted is Some(_))
    assert_eq(got.channel_totals.length(), n_channels)
    check_forecast(got, @json.from_json(forecast))
  }
}
