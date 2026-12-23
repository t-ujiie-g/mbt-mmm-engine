///|
#derive(FromJson)
priv struct GoldenConfig {
  n_knots : Int32
  fourier_order : Int32
  period : Double
  max_lag : Int32
}

///|
fn to_config(config : GoldenConfig) -> @model.Config {
  {
    n_knots: config.n_knots,
    fourier_order: config.fourier_order,
    period: config.period,
    max_lag: config.max_lag,
    season_sd: @model.COEF_SD,
    season_power: 0.0,
    group_rho: 0.0,
    first_weekday: @transform.NO_WEEKDAY,
  }
}

///|
/// The model of `weekly_3ch`, of spend alone.
fn spend_model(config : GoldenConfig) -> @model.ModelData raise {
  channel_model(@testdata.weekly_3ch_fixture, config)
}

///|
/// The model of a dataset from its fixture.
fn channel_model(
  fixture : String,
  config : GoldenConfig,
) -> @model.ModelData raise {
  @testdata.Dataset::parse(fixture).model(to_config(config))
}

///|
/// The number a golden holds, NaN for its null.
fn number(value : Json) -> Double raise {
  match value {
    Number(x, ..) => x
    Null => @double.not_a_number
    _ => fail("not a number")
  }
}

///|
/// Whether `got` is within `tolerance` of `expected` relative to it, or both
/// are NaN.
fn close(got : Double, expected : Double, tolerance : Double) -> Bool {
  if expected.is_nan() {
    got.is_nan()
  } else {
    @num.within(got, expected, tolerance)
  }
}

///|
fn all_close(
  got : FixedArray[Double],
  expected : Array[Double],
  tolerance : Double,
) -> Bool {
  guard got.length() == expected.length() else { return false }
  for i, value in expected {
    guard close(got[i], value, tolerance) else { return false }
  }
  true
}

///|
/// Column `i` of a table a golden holds by rows.
fn column(table : Array[Array[Double]], i : Int32) -> Array[Double] {
  table.map(row => row[i])
}

///|
/// The columns of a table a golden holds by rows.
fn columns(table : Array[Array[Double]]) -> Array[FixedArray[Double]] {
  Array::makei(table[0].length(), i => FixedArray::from_array(column(table, i)))
}

///|
#derive(FromJson)
priv struct ResultsCase {
  config : GoldenConfig
  multipliers : FixedArray[Double]
  draws : Array[FixedArray[Double]]
  marginal_roi_first : Array[Json]
}

///|
#derive(FromJson)
priv struct ResultsGolden {
  weekly_3ch : ResultsCase
  weekly_mixed : ResultsCase
  weekly_count : ResultsCase
}

///|
#derive(FromJson)
priv struct ChannelPoint {
  theta : FixedArray[Double]
}

///|
#derive(FromJson)
priv struct ChannelDecomposition {
  point : Int32
  baseline : Array[Double]
  contributions : Array[Array[Double]]
  contribution_totals : Array[Double]
  multipliers : FixedArray[Double]
  response_curves : Array[Array[Double]]
}

///|
#derive(FromJson)
priv struct ChannelCase {
  config : GoldenConfig
  points : Array[ChannelPoint]
  decomposition : ChannelDecomposition
}

///|
#derive(FromJson)
priv struct ChannelsGolden {
  weekly_mixed : ChannelCase
  weekly_count : ChannelCase
}

///|
/// The model of each dataset of results.json, with its entry.
fn results_cases() -> Array[(@model.ModelData, ResultsCase)] raise {
  let golden : ResultsGolden = @json.from_json(
    @json.parse(@testdata.results_golden),
  )
  [
    (spend_model(golden.weekly_3ch.config), golden.weekly_3ch),
    (
      channel_model(@testdata.weekly_mixed_fixture, golden.weekly_mixed.config),
      golden.weekly_mixed,
    ),
    (
      channel_model(@testdata.weekly_count_fixture, golden.weekly_count.config),
      golden.weekly_count,
    ),
  ]
}

///|
/// The model of each dataset of channels.json, with its entry.
fn channel_cases() -> Array[(@model.ModelData, ChannelCase)] raise {
  let golden : ChannelsGolden = @json.from_json(
    @json.parse(@testdata.channels_golden),
  )
  [
    (
      channel_model(@testdata.weekly_mixed_fixture, golden.weekly_mixed.config),
      golden.weekly_mixed,
    ),
    (
      channel_model(@testdata.weekly_count_fixture, golden.weekly_count.config),
      golden.weekly_count,
    ),
  ]
}

///|
/// The draw at `theta` of the national model `data`.
fn national_draw(
  theta : FixedArray[Double],
  data : @model.ModelData,
) -> @post.Draw raise {
  @post.Source::new(National(data)).draw(theta)
}

///|
/// The marginal ROI of each channel at the one draw `theta`.
fn marginal_rois(
  theta : FixedArray[Double],
  model : @model.Model,
) -> Array[Double] raise {
  @post.results([theta], model, []).channels.map(c => c.marginal_roi.mean)
}
