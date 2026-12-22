///|
test "the geo model of a geo dataset is what geo.json records, within 1e-12" {
  for case_ in geo_cases() {
    let (dataset, expected, _) = case_
    let data = geo_data(dataset)
    let spec = data.spec
    assert_eq(data.n_geos(), expected.n_geos)
    assert_eq(data.n_times(), expected.n_times)
    assert_eq(data.n_channels(), expected.n_channels)
    assert_eq(spec.rf_channels.length(), expected.n_rf)
    assert_eq(data.shared.length(), expected.n_shared)
    assert_eq(data.shared.length(), expected.base_columns.length())
    assert_eq(data.controls.length(), expected.n_controls)
    assert_eq(data.n_base(), expected.n_shared + expected.n_controls)
    assert_eq(data.n_params(), expected.n_params)
    assert_eq(data.baseline_geo, expected.baseline_geo)
    assert_true(@testdata.all_within(data.population, expected.population, 0.0))
    assert_true(
      @num.within(data.total_population, expected.total_population, 1.0e-12),
    )
    assert_eq(spec.kpi_value, expected.kpi_value)
    assert_true(@num.within(spec.kpi_total, expected.kpi_total, 1.0e-12))
    assert_true(@num.within(spec.y_mean, expected.kpi_mean, 1.0e-12))
    assert_true(@num.within(spec.y_std, expected.kpi_std, 1.0e-12))
    assert_true(
      @testdata.all_within(spec.spend_total, expected.spend_total, 1.0e-12),
    )
    assert_true(
      @testdata.all_within(spec.media_median, expected.media_medians, 1.0e-12),
    )
    assert_true(
      @testdata.all_within(spec.effect_scale, expected.effect_scale, 1.0e-12),
    )
    assert_true(
      @testdata.all_within(spec.ec_log_norm, expected.ec_log_norm, 1.0e-12),
    )
    assert_true(@testdata.all_within(spec.coef_sd, expected.coef_sd, 1.0e-12))
    for k, national in expected.control_national {
      assert_eq(dataset.controls[k] is Nationwide(_), national)
      assert_eq(data.controls[k].length(), data.n_geos())
    }
    for i, channel in expected.channels {
      assert_eq(data.national[i], channel.national)
      assert_eq(spec.is_rf[i], channel.variable == "reach_frequency")
      assert_eq(spec.is_share[i], channel.effect == "share")
      let pieces = if channel.national { 1 } else { data.n_geos() }
      assert_eq(data.media[i].length(), pieces)
      let row = if spec.is_rf[i] { data.media[i][0].length() } else { 0 }
      for series in [data.frequency[i], data.log_frequency[i]] {
        assert_eq(series.map(x => x.length()), Array::make(pieces, row))
      }
      let priors = channel.priors
      assert_true(@num.within(spec.roi_mu[i], priors.roi_mu, 1.0e-12))
      assert_true(@num.within(spec.roi_sd[i], priors.roi_sd, 1.0e-12))
      assert_true(@num.within(spec.alpha_a[i], priors.alpha_a, 1.0e-12))
      assert_true(@num.within(spec.alpha_b[i], priors.alpha_b, 1.0e-12))
      assert_true(@num.within(spec.ec_mu[i], priors.ec_mu, 1.0e-12))
      assert_true(@num.within(spec.ec_sd[i], priors.ec_sd, 1.0e-12))
      assert_true(@num.within(spec.slope_mu[i], priors.slope_mu, 1.0e-12))
      assert_true(@num.within(spec.slope_sd[i], priors.slope_sd, 1.0e-12))
    }
    assert_true(
      @testdata.all_within(start_of(Geo(data)), expected.start, 1.0e-12),
    )
  }
}

///|
test "each geo's series are its per-capita values divided by the channel's median" {
  for case_ in geo_cases() {
    let (dataset, expected, _) = case_
    let data = geo_data(dataset)
    let t = data.n_times()
    for i, series in dataset.media {
      let median = expected.media_medians[i]
      match series {
        Nationwide(values) =>
          for s in 0..<t {
            let want = values[s] / expected.total_population / median
            assert_true(@num.within(data.media[i][0][s], want, 1.0e-12))
          }
        PerGeo(rows) =>
          for g, row in rows {
            for s in 0..<t {
              let want = row[s] / expected.population[g] / median
              assert_true(@num.within(data.media[i][g][s], want, 1.0e-12))
            }
          }
      }
    }
    for g, row in dataset.kpi {
      for s in 0..<t {
        let scaled = (row[s] / expected.population[g] - expected.kpi_mean) /
          expected.kpi_std
        assert_true((data.y[g][s] - scaled).abs() <= 1.0e-12)
      }
    }
  }
}

///|
test "geo_logp_and_grad matches geo.json: value within 1e-10, gradient within 1e-8" {
  for case_ in geo_cases() {
    let (dataset, expected, _) = case_
    let data = geo_data(dataset)
    let work = @model.GeoWorkspace::new(data)
    let grad = FixedArray::make(data.n_params(), 0.0)
    assert_eq(expected.points.length(), 8)
    for point in expected.points {
      let logp = @model.geo_logp_and_grad(point.theta, data, work, grad)
      assert_true(@num.within(logp, point.logp, 1.0e-10))
      assert_true(@testdata.all_within(grad, point.grad, 1.0e-8))
    }
  }
}

///|
test "geo_constrain matches geo.json within 1e-12" {
  for case_ in geo_cases() {
    let (dataset, expected, _) = case_
    let data = geo_data(dataset)
    for point in expected.points {
      let params = @model.geo_constrain(point.theta, data)
      assert_eq(params.sigma.length(), expected.n_sigma)
      let want = point.constrained
      assert_true(@testdata.all_within(params.effect, want.effect, 1.0e-12))
      assert_true(@testdata.all_within(params.share, want.share, 1.0e-12))
      assert_true(@testdata.all_within(params.alpha, want.alpha, 1.0e-12))
      assert_true(@testdata.all_within(params.ec, want.ec, 1.0e-12))
      assert_true(@testdata.all_within(params.slope, want.slope, 1.0e-12))
      assert_true(@testdata.all_within(params.b, want.b, 1.0e-12))
      assert_true(@testdata.all_within(params.sigma, want.sigma, 1.0e-12))
      assert_true(@testdata.all_within(params.eta, want.eta, 1.0e-12))
      assert_true(rows_within(params.z, want.z, 1.0e-12))
      assert_true(@testdata.all_within(params.tau, want.tau, 1.0e-12))
      assert_eq(params.tau[data.baseline_geo], 0.0)
      assert_true(@testdata.all_within(params.xi, want.xi, 1.0e-12))
      assert_true(rows_within(params.dev, want.dev, 1.0e-12))
      assert_true(rows_within(params.gamma, want.gamma, 1.0e-12))
      for i, roi in want.roi {
        guard roi is Number(value, ..) else { fail("every channel has spend") }
        assert_true(@num.within(params.roi[i], value, 1.0e-12))
      }
    }
  }
}

///|
test "geo_unconstrain inverts geo_constrain" {
  for case_ in geo_cases() {
    let (dataset, expected, _) = case_
    let data = geo_data(dataset)
    for point in expected.points {
      let theta = @model.geo_unconstrain(
        @model.geo_constrain(point.theta, data),
        data,
      )
      assert_eq(theta.length(), point.theta.length())
      for i, value in point.theta {
        assert_true((theta[i] - value).abs() <= 1.0e-12)
      }
    }
  }
}

///|
test "each geo's baseline and contributions match geo.json within 1e-10" {
  for case_ in geo_cases() {
    let (dataset, expected, _) = case_
    let data = geo_data(dataset)
    let kept = expected.decomposition
    let theta = expected.points[kept.point].theta
    assert_true(
      rows_within(@model.geo_baseline(theta, data), kept.baseline, 1.0e-10),
    )
    let contributions = @model.geo_contributions(theta, data)
    let t = data.n_times()
    for i, series in contributions {
      for at, value in series {
        let want = kept.contributions[at / t][at % t][i]
        assert_true(@num.within(value, want, 1.0e-10))
      }
      assert_true(
        @num.within(@num.sum(series), kept.contribution_totals[i], 1.0e-10),
      )
    }
  }
}

///|
test "the quick estimate of a geo model starts where quick_geo.json does, the hierarchy at 0" {
  for case_ in geo_cases() {
    let (dataset, _, quick) = case_
    let data = geo_data(dataset)
    let start = start_of(Geo(data))
    assert_eq(start.length(), quick.start.length())
    for i, value in quick.start {
      assert_true((start[i] - value).abs() <= 1.0e-15)
    }
    let first_sigma = 3 * data.n_channels() +
      data.spec.rf_channels.length() +
      data.n_base()
    for i in first_sigma..<start.length() {
      assert_eq(start[i], 0.0)
    }
  }
}

///|
test "the quick estimate of a geo model follows the path of quick_geo.json: evaluations equal, logp within 1e-9" {
  for case_ in geo_cases() {
    let (dataset, _, quick) = case_
    let data = geo_data(dataset)
    assert_eq(quick.path.length(), 20)
    for step in quick.path {
      let early = @model.Model::Geo(data).quick_estimate(
        max_iterations=step.iterations,
      )
      assert_true(early.stop is Iterations)
      assert_eq(early.iterations, step.iterations)
      assert_eq(early.evaluations, step.evaluations)
      assert_true(@num.within(early.logp, step.logp, 1.0e-9))
    }
  }
}

///|
test "the quick estimate of a geo model matches quick_geo.json: logp within 1e-5, parameters within 1e-2" {
  for case_ in geo_cases() {
    let (dataset, _, quick) = case_
    let data = geo_data(dataset)
    let found = @model.Model::Geo(data).quick_estimate()
    assert_eq(quick.stop, "improvement")
    assert_true(found.stop is Improvement)
    assert_true((found.logp - quick.logp).abs() <= 1.0e-5)
    assert_eq(found.theta.length(), quick.theta.length())
    for i, value in quick.theta {
      assert_true((found.theta[i] - value).abs() <= 1.0e-2)
    }
  }
}
