///|
#derive(FromJson)
priv struct GoldenPriors {
  roi_mu : Double
  roi_sd : Double
  share_a : Double
  share_b : Double
  alpha_a : Double
  alpha_b : Double
  ec_mu : Double
  ec_sd : Double
  slope_mu : Double
  slope_sd : Double
}

///|
#derive(FromJson)
priv struct GoldenChannel {
  variable : String
  effect : String
  priors : GoldenPriors
}

///|
/// `roi` is null for a channel without spend.
#derive(FromJson)
priv struct GoldenParams {
  effect : Array[Double]
  roi : Array[Json]
  share : Array[Double]
  alpha : Array[Double]
  ec : Array[Double]
  slope : Array[Double]
  b : Array[Double]
  sigma : Double
}

///|
#derive(FromJson)
priv struct ChannelPoint {
  theta : FixedArray[Double]
  logp : Double
  grad : Array[Double]
  constrained : GoldenParams
}

///|
#derive(FromJson)
priv struct ChannelCase {
  config : GoldenConfig
  base_columns : Array[String]
  n_times : Int32
  n_channels : Int32
  n_rf : Int32
  n_params : Int32
  channels : Array[GoldenChannel]
  kpi_value : Double
  kpi_total : Double
  kpi_mean : Double
  kpi_std : Double
  spend_total : Array[Double]
  media_medians : Array[Double]
  effect_scale : Array[Double]
  ec_log_norm : Array[Double]
  start : Array[Double]
  points : Array[ChannelPoint]
}

///|
#derive(FromJson)
priv struct ChannelsGolden {
  weekly_mixed : ChannelCase
  weekly_count : ChannelCase
}

///|
#derive(FromJson)
priv struct QuickChannelsGolden {
  weekly_mixed : QuickCase
  weekly_count : QuickCase
}

///|
fn channel_model_data(
  dataset : @testdata.Dataset,
  config : GoldenConfig,
  channels? : Array[@model.Channel],
) -> @model.ModelData raise {
  dataset.model(
    {
      n_knots: config.n_knots,
      fourier_order: config.fourier_order,
      period: config.period,
      max_lag: config.max_lag,
      season_sd: @model.COEF_SD,
      season_power: 0.0,
      group_rho: 0.0,
      first_weekday: @transform.NO_WEEKDAY,
    },
    channels?,
  )
}

///|
/// Each dataset of the channels beyond spend with its entries of
/// channels.json and quick_channels.json.
fn channel_cases() -> Array[(@testdata.Dataset, ChannelCase, QuickCase)] raise {
  let golden : ChannelsGolden = @json.from_json(@json.parse(channels_golden))
  let quick : QuickChannelsGolden = @json.from_json(
    @json.parse(quick_channels_golden),
  )
  [
    (
      @testdata.Dataset::parse(@testdata.weekly_mixed_fixture),
      golden.weekly_mixed,
      quick.weekly_mixed,
    ),
    (
      @testdata.Dataset::parse(@testdata.weekly_count_fixture),
      golden.weekly_count,
      quick.weekly_count,
    ),
  ]
}

///|
fn all_within(
  got : FixedArray[Double],
  expected : Array[Double],
  tolerance : Double,
) -> Bool {
  guard got.length() == expected.length() else { return false }
  for i, value in expected {
    guard @num.within(got[i], value, tolerance) else { return false }
  }
  true
}
