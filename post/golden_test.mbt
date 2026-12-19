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
