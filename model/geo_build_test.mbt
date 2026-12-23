///|
/// A national dataset written as a dataset of one geo, as the reference's
/// `one_geo`: the first channel and the controls per geo, the other channels
/// national.
fn one_geo_model(
  dataset : @testdata.Dataset,
  config : @model.Config,
  population : Double,
) -> @model.Model raise {
  let n_times = dataset.kpi.length()
  let c = dataset.spend.length()
  let channels = if dataset.specs.is_empty() {
    Array::makei(c, _ => @model.Channel::new())
  } else {
    dataset.channels()
  }
  let series = (i : Int32, values : FixedArray[Double]) => {
    if i == 0 {
      @model.GeoSeries::PerGeo([values])
    } else {
      Nationwide(values)
    }
  }
  let base = @model.base_design(n_times, config, [])
  @model.build_geo_model(
    [dataset.kpi],
    [population],
    Array::makei(c, i => series(i, dataset.spend[i])),
    base,
    config.max_lag,
    channels,
    media=Array::makei(c, i => series(i, dataset.media[i])),
    frequency=Array::makei(c, i => {
      if channels[i].variable is ReachFrequency {
        Some(Nationwide(dataset.frequency[i]))
      } else {
        None
      }
    }),
    controls=dataset.controls.map(values => PerGeo([values])),
    kpi_value=dataset.kpi_value.unwrap_or(1.0),
    coef_sd=@model.coef_sd(config, base.length() + dataset.controls.length()),
    group_rho=config.group_rho,
  )
}

///|
test "a model of one geo is the national model: the same bits, whatever its population" {
  let dataset = @testdata.Dataset::parse(@testdata.weekly_mixed_fixture)
  let config = @testdata.fixture_config(
    dataset.kpi.length(),
    @testdata.weeks_per_year,
  )
  let national = dataset.model(config)
  let (_, expected, _) = channel_cases()[0]
  for population in [1.0, 3.7] {
    let model = one_geo_model(dataset, config, population)
    guard model is National(data) else { fail("one geo is national") }
    assert_eq(data.n_params(), national.n_params())
    assert_eq(model.n_params(), national.n_params())
    assert_eq(start_of(model), start_of(National(national)))
    let density = model.density()
    let work = @model.Workspace::new(national)
    let grad = FixedArray::make(national.n_params(), 0.0)
    let grad0 = FixedArray::make(national.n_params(), 0.0)
    for point in expected.points {
      let logp = density(point.theta, grad)
      let logp0 = @model.logp_and_grad(point.theta, national, work, grad0)
      assert_eq(logp, logp0)
      assert_eq(grad, grad0)
    }
  }
}

///|
test "a model of one geo gives the log density and gradient of logp_grad.json bit for bit with the national model" {
  for case_ in cases() {
    let (dataset, expected) = case_
    let config = @testdata.fixture_config(
      dataset.kpi.length(),
      @testdata.weeks_per_year,
    )
    let national = dataset.model(config)
    let model = one_geo_model(dataset, config, 2.5)
    assert_true(model is National(_))
    let density = model.density()
    let work = @model.Workspace::new(national)
    let grad = FixedArray::make(national.n_params(), 0.0)
    let grad0 = FixedArray::make(national.n_params(), 0.0)
    for point in expected.points {
      let logp = density(point.theta, grad)
      assert_eq(logp, @model.logp_and_grad(point.theta, national, work, grad0))
      assert_eq(grad, grad0)
      assert_true(@num.within(logp, point.logp, 1.0e-10))
      assert_true(@testdata.all_within(grad, point.grad, 1.0e-8))
    }
  }
}

///|
test "Model dispatches the quick estimate and the density to its kind" {
  let dataset = @testdata.Dataset::parse(@testdata.weekly_short_fixture)
  let config = @testdata.fixture_config(
    dataset.kpi.length(),
    @testdata.weeks_per_year,
  )
  let one = one_geo_model(dataset, config, 1.0)
  guard one is National(national) else { fail("one geo is national") }
  let found = one.quick_estimate()
  assert_eq(found.theta, @model.quick_estimate(national).theta)
  assert_eq(one.quick_estimate(max_iterations=3).iterations, 3)
  let geo = @testdata.GeoDataset::parse(@testdata.geo_small_fixture)
  let model = geo.model()
  guard model is Geo(data) else { fail("several geos") }
  assert_eq(model.n_params(), data.n_params())
  assert_eq(model.quick_estimate(max_iterations=5).iterations, 5)
  let theta = start_of(model)
  let grad = FixedArray::make(data.n_params(), 0.0)
  let grad0 = FixedArray::make(data.n_params(), 0.0)
  let logp = model.density()(theta, grad)
  let work = @model.GeoWorkspace::new(data)
  assert_eq(logp, @model.geo_logp_and_grad(theta, data, work, grad0))
  assert_eq(grad, grad0)
}

///|
/// A point around the start of the quick estimate: each coordinate moved by a
/// number in [-0.5, 0.5) from a linear congruential sequence started at `seed`.
fn near_start(data : @model.GeoData, seed : Int64) -> FixedArray[Double] {
  let start = start_of(Geo(data))
  let mut state = seed
  FixedArray::makei(start.length(), i => {
    state = state * 6364136223846793005L + 1442695040888963407L
    let top = (state.reinterpret_as_uint64() >> 11).to_double()
    start[i] + top / 9007199254740992.0 - 0.5
  })
}

///|
/// Priors of their own, a share without spend in place of the first channel's
/// ROI, two log ROIs in a group, and a `sigma` per geo: every path of the
/// channels' priors under the hierarchy (the reference's `own_priors_data`).
fn own_priors_data() -> @model.GeoData raise {
  let dataset = @testdata.GeoDataset::parse(@testdata.geo_small_fixture)
  let defaults = @model.Priors::default()
  let channels = [
    @model.Channel::new(priors={
      ..defaults,
      roi_mu: 0.6,
      roi_sd: 0.5,
      alpha_a: 2.0,
      alpha_b: 3.0,
      ec_mu: 1.4,
      ec_sd: 0.6,
    }),
    @model.Channel::new(effect=Share, priors={
      ..defaults,
      share_a: 2.0,
      share_b: 40.0,
    }),
    @model.Channel::new(),
  ]
  let n_times = dataset.kpi[0].length()
  let config = @testdata.fixture_config(n_times, @testdata.weeks_per_year)
  let base = @model.base_design(n_times, config, [])
  match
    @model.build_geo_model(
      dataset.kpi,
      dataset.population,
      dataset.spend,
      base,
      config.max_lag,
      channels,
      media=dataset.media,
      controls=dataset.controls,
      coef_sd=@model.coef_sd(config, base.length() + dataset.controls.length()),
      group=[0, -1, 0],
      group_rho=0.5,
      sigma_per_geo=true,
    ) {
    Geo(data) => data
    National(_) => fail("several geos")
  }
}

///|
test "the geo gradient is the slope of the log density: fourth-order differences within 1e-6" {
  let small = @testdata.GeoDataset::parse(@testdata.geo_small_fixture)
  let skewed = @testdata.GeoDataset::parse(@testdata.geo_skewed_fixture)
  let models = [
    own_priors_data(),
    geo_data(skewed, sigma_per_geo=true),
    geo_data(small),
  ]
  for data in models {
    let work = @model.GeoWorkspace::new(data)
    let n = data.n_params()
    let grad = FixedArray::make(n, 0.0)
    let scratch = FixedArray::make(n, 0.0)
    let theta = near_start(data, 17L)
    let _ = @model.geo_logp_and_grad(theta, data, work, grad)
    let f = (at : Int32, step : Double) => {
      let moved = theta.copy()
      moved[at] += step
      @model.geo_logp_and_grad(moved, data, work, scratch)
    }
    for i in 0..<n {
      let h = 1.0e-4 * (if theta[i].abs() > 1.0 { theta[i].abs() } else { 1.0 })
      let numeric = (
          8.0 * (f(i, h) - f(i, -h)) - (f(i, 2.0 * h) - f(i, -2.0 * h))
        ) /
        (12.0 * h)
      assert_true((grad[i] - numeric).abs() <= 1.0e-6 * (1.0 + numeric.abs()))
    }
  }
}

///|
test "each channel's contributions over the geos and periods sum to its total, the ROI times its spend" {
  let models = [
    own_priors_data(),
    geo_data(@testdata.GeoDataset::parse(@testdata.geo_skewed_fixture)),
  ]
  for data in models {
    let spec = data.spec
    for k in 0..<3 {
      let theta = near_start(data, 29L + k.to_int64())
      let params = @model.geo_constrain(theta, data)
      let contributions = @model.geo_contributions(theta, data)
      assert_eq(contributions.length(), data.n_channels())
      for i, series in contributions {
        assert_eq(series.length(), data.n_geos() * data.n_times())
        let total = @num.sum(series)
        assert_true(
          @num.within(total, params.effect[i] * spec.effect_scale[i], 1.0e-12),
        )
        if spec.spend_total[i] > 0.0 {
          assert_true(
            @num.within(total, params.roi[i] * spec.spend_total[i], 1.0e-12),
          )
        } else {
          assert_true(params.roi[i].is_nan())
        }
      }
    }
  }
}

///|
test "baseline plus contributions is each geo's fitted KPI, the mean the likelihood reads" {
  let data = own_priors_data()
  let spec = data.spec
  let theta = near_start(data, 31L)
  let t = data.n_times()
  let baseline = @model.geo_baseline(theta, data)
  let contributions = @model.geo_contributions(theta, data)
  let params = @model.geo_constrain(theta, data)
  let work = @model.GeoWorkspace::new(data)
  let grad = FixedArray::make(data.n_params(), 0.0)
  let logp = @model.geo_logp_and_grad(theta, data, work, grad)
  for at in [3, t + 3, 4 * t + 100] {
    let g = at / t
    let mut fitted = baseline[at]
    for series in contributions {
      fitted += series[at]
    }
    let mean = (fitted / data.population[g] - spec.y_mean) / spec.y_std
    let resid = data.y[g][at % t] - mean
    data.y[g][at % t] += 0.1
    let moved = @model.geo_logp_and_grad(theta, data, work, grad)
    data.y[g][at % t] -= 0.1
    let variance = params.sigma[g] * params.sigma[g]
    let expected = -0.5 *
      ((resid + 0.1) * (resid + 0.1) - resid * resid) /
      variance
    assert_true((moved - logp - expected).abs() <= 1.0e-9)
  }
}

///|
test "geo_constrain inverts geo_unconstrain and gives each geo its control coefficients" {
  let data = own_priors_data()
  let theta = near_start(data, 37L)
  let params = @model.geo_constrain(theta, data)
  assert_eq(params.sigma.length(), data.n_geos())
  assert_eq(params.tau[data.baseline_geo], 0.0)
  let kc = data.controls.length()
  for at, gamma in params.gamma {
    let k = at % kc
    let want = params.b[data.shared.length() + k] +
      params.xi[k] * params.dev[at]
    assert_eq(gamma, want)
  }
  let back = @model.geo_unconstrain(params, data)
  for i, value in theta {
    assert_true((back[i] - value).abs() <= 1.0e-12)
  }
}

///|
test "the baseline geo is the first most populous and its intercept is 0" {
  let dataset = @testdata.GeoDataset::parse(@testdata.geo_small_fixture)
  let data = geo_data({
    ..dataset,
    population: [1000.0, 3000.0, 2000.0, 3000.0, 500.0],
  })
  assert_eq(data.baseline_geo, 1)
  let theta = near_start(data, 41L)
  let tau = @model.geo_constrain(theta, data).tau
  assert_eq(tau[1], 0.0)
  let first_tau = data.n_params() -
    data.controls.length() * (data.n_geos() + 1) -
    (data.n_geos() - 1)
  assert_eq(tau[0], theta[first_tau])
  for g in 2..<data.n_geos() {
    assert_eq(tau[g], theta[first_tau + g - 1])
  }
}

///|
test "the sizes of a geo model count a sigma per geo when asked" {
  let dataset = @testdata.GeoDataset::parse(@testdata.geo_skewed_fixture)
  let one = geo_data(dataset)
  let per_geo = geo_data(dataset, sigma_per_geo=true)
  let (g, c, kc) = (one.n_geos(), one.n_channels(), one.controls.length())
  let sigmas = (data : @model.GeoData) => {
    @model.geo_constrain(start_of(Geo(data)), data).sigma.length()
  }
  assert_eq(sigmas(one), 1)
  assert_eq(sigmas(per_geo), g)
  assert_eq(
    one.n_params(),
    3 * c + 1 + one.n_base() + 1 + c + g * c + (g - 1) + kc + g * kc,
  )
  assert_eq(per_geo.n_params(), one.n_params() + g - 1)
  assert_eq(one.n_base(), one.shared.length() + kc)
}

///|
test "a point where sigma underflows or overflows has a log density that is not finite" {
  let data = geo_data(@testdata.GeoDataset::parse(@testdata.geo_small_fixture))
  let work = @model.GeoWorkspace::new(data)
  let grad = FixedArray::make(data.n_params(), 0.0)
  let at_sigma = 3 * data.n_channels() + data.n_base()
  for log_sigma in [-800.0, 800.0] {
    let theta = start_of(Geo(data))
    theta[at_sigma] = log_sigma
    assert_false(@model.geo_logp_and_grad(theta, data, work, grad).is_finite())
  }
}

///|
test "the national series of a geo series is the sum over the geos, or the series itself" {
  let per_geo : @model.GeoSeries = PerGeo([[1.0, 2.0], [0.5, 0.0], [3.0, 4.0]])
  assert_eq(per_geo.national(), [4.5, 6.0])
  assert_eq(@model.GeoSeries::Nationwide([1.0, 2.0]).national(), [1.0, 2.0])
  assert_eq(@model.GeoSeries::PerGeo([]).national(), [])
}

///|
test "the country's average weighs each geo by its population, a national series is itself" {
  let series : @model.GeoSeries = PerGeo([[10.0, 20.0], [30.0, 0.0]])
  assert_eq(series.average([3.0, 1.0]), [15.0, 15.0])
  assert_eq(@model.GeoSeries::Nationwide([1.0, 2.0]).average([3.0, 1.0]), [
    1.0, 2.0,
  ])
}
