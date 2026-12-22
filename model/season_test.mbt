///|
#derive(FromJson)
priv struct SeasonConfig {
  n_knots : Int32
  fourier_order : Int32
  period : Double
  max_lag : Int32
  season_sd : Double
  season_power : Double
}

///|
#derive(FromJson)
priv struct SeasonGolden {
  config : SeasonConfig
  coef_sd : Array[Double]
  points : Array[Point]
}

///|
test "a seasonal prior that shrinks with order matches season_prior.json" {
  let golden : SeasonGolden = @json.from_json(
    @json.parse(@testdata.season_prior_golden),
  )
  let dataset = @testdata.Dataset::parse(@testdata.weekly_3ch_fixture)
  let c = golden.config
  let data = dataset.model({
    n_knots: c.n_knots,
    fourier_order: c.fourier_order,
    period: c.period,
    max_lag: c.max_lag,
    season_sd: c.season_sd,
    season_power: c.season_power,
    group_rho: 0.0,
    first_weekday: @transform.NO_WEEKDAY,
  })
  assert_eq(data.spec.coef_sd.length(), golden.coef_sd.length())
  for j, sd in golden.coef_sd {
    assert_true(@num.within(data.spec.coef_sd[j], sd, 1.0e-15))
  }
  let work = @model.Workspace::new(data)
  let grad = FixedArray::make(data.n_params(), 0.0)
  for point in golden.points {
    let logp = @model.logp_and_grad(point.theta, data, work, grad)
    assert_true(@num.within(logp, point.logp, 1.0e-10))
    for i, value in point.grad {
      assert_true(@num.within(grad[i], value, 1.0e-8))
    }
  }
}

///|
test "coef_sd: the default prior for every column, a pair per order otherwise" {
  let config = @testdata.fixture_config(156, @testdata.weeks_per_year)
  assert_eq((config.season_sd, config.season_power), (@model.COEF_SD, 0.0))
  let n_base = config.n_knots + 2 * config.fourier_order + 1
  assert_eq(
    @model.coef_sd(config, n_base),
    FixedArray::make(n_base, @model.COEF_SD),
  )
  let shrunk = @model.coef_sd(
    {
      ..config,
      n_knots: 2,
      fourier_order: 2,
      season_sd: 0.5,
      season_power: 2.0,
    },
    7,
  )
  assert_eq(shrunk, [5.0, 5.0, 0.5, 0.5, 0.125, 0.125, 5.0])
}

///|
test "coef_sd refuses a seasonal prior it cannot use and too few columns" {
  let config = @testdata.fixture_config(156, @testdata.weeks_per_year)
  let n_base = config.n_knots + 2 * config.fourier_order
  for
    bad in [
      { ..config, season_sd: 0.0, },
      { ..config, season_sd: @double.infinity, },
      { ..config, season_power: -1.0, },
      { ..config, season_power: @double.not_a_number, },
    ] {
    let got = Ok(@model.coef_sd(bad, n_base)) catch { e => Err(e) }
    assert_true(got is Err(SeasonPrior))
  }
  let short = Ok(@model.coef_sd(config, n_base - 1)) catch { e => Err(e) }
  assert_true(short is Err(SeriesLength(Base(_))))
}

///|
test "the builders refuse prior widths that are not one positive number a column" {
  let dataset = @testdata.Dataset::parse(@testdata.weekly_3ch_fixture)
  let config = @testdata.fixture_config(
    dataset.kpi.length(),
    @testdata.weeks_per_year,
  )
  let base = @model.base_design(dataset.kpi.length(), config, dataset.controls)
  let k = base.length()
  let plain = @model.build_model_data(
    dataset.kpi,
    dataset.spend,
    base,
    config.max_lag,
  )
  assert_eq(plain.spec.coef_sd, FixedArray::make(k, @model.COEF_SD))
  for
    widths in [
      FixedArray::make(k - 1, 1.0),
      FixedArray::make(1, 1.0),
      FixedArray::makei(k, j => if j == 0 { 0.0 } else { 1.0 }),
      FixedArray::makei(k, j => if j == 0 { @double.infinity } else { 1.0 }),
    ] {
    let spend_only = Ok(
      @model.build_model_data(
        dataset.kpi,
        dataset.spend,
        base,
        config.max_lag,
        coef_sd=widths,
      ),
    ) catch {
      e => Err(e)
    }
    assert_true(spend_only is Err(@model.CoefSd))
    let described = Ok(
      @model.build_channel_model_data(
        dataset.kpi,
        dataset.spend,
        base,
        config.max_lag,
        Array::makei(dataset.spend.length(), _ => @model.Channel::new()),
        media=dataset.spend,
        coef_sd=widths,
      ),
    ) catch {
      e => Err(e)
    }
    assert_true(described is Err(@model.CoefSd))
  }
}
