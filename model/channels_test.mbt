///|
test "the model of a described dataset is what channels.json records, within 1e-12" {
  for case_ in channel_cases() {
    let (dataset, expected, _) = case_
    let data = channel_model_data(dataset, expected.config)
    assert_eq(data.n_times(), expected.n_times)
    assert_eq(data.n_channels(), expected.n_channels)
    assert_eq(data.spec.rf_channels.length(), expected.n_rf)
    assert_eq(data.n_base(), expected.base_columns.length())
    assert_eq(data.n_params(), expected.n_params)
    assert_eq(data.spec.kpi_value, expected.kpi_value)
    assert_true(@num.within(data.spec.kpi_total, expected.kpi_total, 1.0e-12))
    assert_true(@num.within(data.spec.y_mean, expected.kpi_mean, 1.0e-12))
    assert_true(@num.within(data.spec.y_std, expected.kpi_std, 1.0e-12))
    assert_true(
      @testdata.all_within(data.spec.spend_total, expected.spend_total, 1.0e-12),
    )
    assert_true(
      @testdata.all_within(
        data.spec.effect_scale,
        expected.effect_scale,
        1.0e-12,
      ),
    )
    assert_true(
      @testdata.all_within(data.spec.ec_log_norm, expected.ec_log_norm, 1.0e-12),
    )
    let mut slopes = 0
    for i, channel in expected.channels {
      assert_eq(data.spec.is_rf[i], channel.variable == "reach_frequency")
      assert_eq(data.spec.is_share[i], channel.effect == "share")
      if data.spec.is_rf[i] {
        assert_eq(data.spec.slope_index[i], slopes)
        assert_eq(data.spec.rf_channels[slopes], i)
        assert_eq(data.frequency[i], dataset.frequency[i])
        slopes += 1
      } else {
        assert_eq(data.spec.slope_index[i], -1)
        assert_eq(data.frequency[i].length(), 0)
      }
      let priors = channel.priors
      assert_true(@num.within(data.spec.roi_mu[i], priors.roi_mu, 1.0e-12))
      assert_true(@num.within(data.spec.roi_sd[i], priors.roi_sd, 1.0e-12))
      assert_true(@num.within(data.spec.share_a[i], priors.share_a, 1.0e-12))
      assert_true(@num.within(data.spec.share_b[i], priors.share_b, 1.0e-12))
      assert_true(@num.within(data.spec.alpha_a[i], priors.alpha_a, 1.0e-12))
      assert_true(@num.within(data.spec.alpha_b[i], priors.alpha_b, 1.0e-12))
      assert_true(@num.within(data.spec.ec_mu[i], priors.ec_mu, 1.0e-12))
      assert_true(@num.within(data.spec.ec_sd[i], priors.ec_sd, 1.0e-12))
      assert_true(@num.within(data.spec.slope_mu[i], priors.slope_mu, 1.0e-12))
      assert_true(@num.within(data.spec.slope_sd[i], priors.slope_sd, 1.0e-12))
      let median = expected.media_medians[i]
      for s, value in dataset.media[i] {
        assert_true(@num.within(data.media[i][s], value / median, 1.0e-12))
      }
    }
    assert_eq(slopes, expected.n_rf)
    assert_true(
      @testdata.all_within(start_of(National(data)), expected.start, 1.0e-12),
    )
  }
}

///|
test "logp_and_grad matches channels.json: value within 1e-10, gradient within 1e-8" {
  for case_ in channel_cases() {
    let (dataset, expected, _) = case_
    let data = channel_model_data(dataset, expected.config)
    let work = @model.Workspace::new(data)
    let grad = FixedArray::make(data.n_params(), 0.0)
    assert_eq(expected.points.length(), 8)
    for point in expected.points {
      let logp = @model.logp_and_grad(point.theta, data, work, grad)
      assert_true(@num.within(logp, point.logp, 1.0e-10))
      assert_true(@testdata.all_within(grad, point.grad, 1.0e-8))
    }
  }
}

///|
test "constrain matches channels.json within 1e-12, with no ROI for a channel without spend" {
  for case_ in channel_cases() {
    let (dataset, expected, _) = case_
    let data = channel_model_data(dataset, expected.config)
    for point in expected.points {
      let params = @model.constrain(point.theta, data)
      let want = point.constrained
      assert_true(@testdata.all_within(params.effect, want.effect, 1.0e-12))
      assert_true(@testdata.all_within(params.share, want.share, 1.0e-12))
      assert_true(@testdata.all_within(params.alpha, want.alpha, 1.0e-12))
      assert_true(@testdata.all_within(params.ec, want.ec, 1.0e-12))
      assert_true(@testdata.all_within(params.slope, want.slope, 1.0e-12))
      assert_true(@testdata.all_within(params.b, want.b, 1.0e-12))
      assert_true(@num.within(params.sigma, want.sigma, 1.0e-12))
      assert_eq(params.roi.length(), want.roi.length())
      for i, roi in want.roi {
        match roi {
          Number(value, ..) =>
            assert_true(@num.within(params.roi[i], value, 1.0e-12))
          _ => {
            assert_true(roi is Null)
            assert_true(params.roi[i].is_nan())
            assert_eq(data.spec.spend_total[i], 0.0)
          }
        }
      }
    }
  }
}

///|
test "unconstrain inverts constrain for every kind of channel" {
  for case_ in channel_cases() {
    let (dataset, expected, _) = case_
    let data = channel_model_data(dataset, expected.config)
    for point in expected.points {
      let theta = @model.unconstrain(@model.constrain(point.theta, data), data)
      assert_eq(theta.length(), point.theta.length())
      for i, value in point.theta {
        assert_true((theta[i] - value).abs() <= 1.0e-12)
      }
    }
  }
}

///|
test "quick_start matches quick_channels.json and is the centre of each prior" {
  for case_ in channel_cases() {
    let (dataset, expected, quick) = case_
    let data = channel_model_data(dataset, expected.config)
    let start = start_of(National(data))
    assert_eq(start.length(), quick.start.length())
    for i, value in quick.start {
      assert_true((start[i] - value).abs() <= 1.0e-15)
    }
    let params = @model.constrain(start, data)
    for i in 0..<data.n_channels() {
      if data.spec.is_share[i] {
        let mean = data.spec.share_a[i] /
          (data.spec.share_a[i] + data.spec.share_b[i])
        assert_true(@num.within(params.effect[i], mean, 1.0e-14))
      } else {
        assert_true(
          @num.within(params.effect[i], @num.exp(data.spec.roi_mu[i]), 1.0e-15),
        )
      }
      assert_eq(params.alpha[i], 0.5)
      if data.spec.is_rf[i] {
        let excess = @num.exp(data.spec.ec_mu[i])
        assert_true(
          @num.within(params.ec[i], @model.RF_EC_SHIFT + excess, 1.0e-15),
        )
        assert_true(
          @num.within(params.slope[i], @num.exp(data.spec.slope_mu[i]), 1.0e-15),
        )
      } else {
        assert_true(@num.within(params.ec[i], data.spec.ec_mu[i], 1.0e-15))
      }
    }
    assert_eq(params.b, FixedArray::make(data.n_base(), 0.0))
    assert_eq(params.sigma, 1.0)
  }
}

///|
test "quick_estimate matches quick_channels.json: logp within 1e-6, parameters within 1e-3" {
  for case_ in channel_cases() {
    let (dataset, expected, quick) = case_
    let data = channel_model_data(dataset, expected.config)
    let found = @model.quick_estimate(data)
    assert_true(found.stop is (Gradient | Improvement))
    assert_true((found.logp - quick.logp).abs() <= 1.0e-6)
    assert_eq(found.theta.length(), quick.theta.length())
    for i, value in quick.theta {
      assert_true((found.theta[i] - value).abs() <= 1.0e-3)
    }
  }
}

///|
test "quick_estimate follows the path of quick_channels.json: evaluations equal, logp within 1e-9" {
  for case_ in channel_cases() {
    let (dataset, expected, quick) = case_
    let data = channel_model_data(dataset, expected.config)
    assert_eq(quick.path.length(), 20)
    for step in quick.path {
      let early = @model.quick_estimate(data, max_iterations=step.iterations)
      assert_true(early.stop is Iterations)
      assert_eq(early.iterations, step.iterations)
      assert_eq(early.evaluations, step.evaluations)
      assert_true(@num.within(early.logp, step.logp, 1.0e-9))
    }
  }
}

///|
test "channels described as the default give the bits of the model of spend alone" {
  for case_ in cases() {
    let (dataset, expected) = case_
    let config = @testdata.fixture_config(
      dataset.kpi.length(),
      @testdata.weeks_per_year,
    )
    let base = @model.base_design(
      dataset.kpi.length(),
      config,
      dataset.controls,
    )
    let plain = @model.build_model_data(
      dataset.kpi,
      dataset.spend,
      base,
      config.max_lag,
    )
    let described = @model.build_channel_model_data(
      dataset.kpi,
      dataset.spend,
      base,
      config.max_lag,
      dataset.spend.map(_ => @model.Channel::new()),
      media=dataset.spend,
    )
    assert_eq(described.spec.rf_channels.length(), 0)
    assert_eq(described.n_params(), plain.n_params())
    assert_eq(start_of(National(described)), start_of(National(plain)))
    let work = @model.Workspace::new(plain)
    let work_described = @model.Workspace::new(described)
    let grad = FixedArray::make(plain.n_params(), 0.0)
    let grad_described = FixedArray::make(plain.n_params(), 0.0)
    for point in expected.points {
      let logp = @model.logp_and_grad(point.theta, plain, work, grad)
      let logp_described = @model.logp_and_grad(
        point.theta,
        described,
        work_described,
        grad_described,
      )
      assert_eq(logp_described, logp)
      assert_eq(grad_described, grad)
    }
  }
}

///|
test "the model of spend alone has the default priors and their constants" {
  let (dataset, _) = cases()[0]
  let data = dataset.fixture_model()
  let c = data.n_channels()
  let all = (value : Double) => FixedArray::make(c, value)
  assert_eq(data.spec.is_rf, FixedArray::make(c, false))
  assert_eq(data.spec.is_share, FixedArray::make(c, false))
  assert_eq(data.spec.rf_channels.length(), 0)
  assert_eq(data.spec.kpi_value, 1.0)
  assert_eq(data.spec.kpi_total, @num.sum(dataset.kpi))
  assert_eq(data.spec.effect_scale, data.spec.spend_total)
  assert_eq(data.spec.roi_mu, all(@model.ROI_MU))
  assert_eq(data.spec.roi_sd, all(@model.ROI_SD))
  assert_eq(data.spec.alpha_a, all(@model.ALPHA_A))
  assert_eq(data.spec.alpha_b, all(@model.ALPHA_B))
  assert_eq(data.spec.ec_mu, all(@model.EC_MU))
  assert_eq(data.spec.ec_sd, all(@model.EC_SD))
  assert_eq(data.spec.alpha_log_beta, all(0.0))
  assert_eq(data.spec.ec_log_norm, all(@model.EC_LOG_NORM))
  assert_eq(data.spec.log_roi_sd, all(@num.log(@model.ROI_SD)))
  assert_eq(data.spec.log_ec_sd, all(@num.log(@model.EC_SD)))
}

///|
test "an ROI and the share it amounts to describe the same contribution" {
  let (dataset, expected, _) = channel_cases()[0]
  let channels = dataset.channels()
  let by_roi = channel_model_data(dataset, expected.config)
  let search_as_share = channels.mapi((i, channel) => {
    if i == 0 {
      @model.Channel::new(effect=Share)
    } else {
      channel
    }
  })
  let by_share = channel_model_data(
    dataset,
    expected.config,
    channels=search_as_share,
  )
  let n = by_roi.n_params()
  let first_b = n - 1 - by_roi.n_base()
  let grad_roi = FixedArray::make(n, 0.0)
  let grad_share = FixedArray::make(n, 0.0)
  for point in expected.points {
    let params = @model.constrain(point.theta, by_roi)
    for i in 0..<by_roi.n_channels() {
      if by_roi.spec.spend_total[i] > 0.0 {
        let from_roi = params.roi[i] *
          by_roi.spec.spend_total[i] /
          by_roi.spec.kpi_value
        let from_share = params.share[i] * by_roi.spec.kpi_total
        assert_true(@num.within(from_roi, from_share, 1.0e-14))
      }
    }
    let theta = point.theta.copy()
    theta[0] = @num.log(params.share[0]) - @num.log1p(-params.share[0])
    let same = @model.constrain(theta, by_share)
    assert_true(@num.within(same.effect[0], params.share[0], 1.0e-13))
    assert_true(@num.within(same.roi[0], params.roi[0], 1.0e-13))
    // The mean of the two models is the same, so every derivative that sees
    // the channels through the residuals alone is too.
    let _ = @model.logp_and_grad(
      point.theta,
      by_roi,
      @model.Workspace::new(by_roi),
      grad_roi,
    )
    let _ = @model.logp_and_grad(
      theta,
      by_share,
      @model.Workspace::new(by_share),
      grad_share,
    )
    for i in first_b..<n {
      assert_true(@num.within(grad_share[i], grad_roi[i], 1.0e-9))
    }
  }
}

///|
test "kpi_value turns an ROI in currency into units of the KPI" {
  let build = (kpi_value : Double) => {
    @model.build_channel_model_data(
      [10.0, 30.0],
      [[2.0, 6.0]],
      [[1.0, 1.0]],
      2,
      [@model.Channel::new()],
      media=[[2.0, 6.0]],
      kpi_value~,
    )
  }
  let data = build(4.0)
  assert_eq(data.spec.kpi_value, 4.0)
  assert_eq(data.spec.kpi_total, 40.0)
  assert_eq(data.spec.effect_scale, [2.0])
  let params = @model.constrain([@num.log(3.0), 0.0, 0.0, 0.0, 0.0], data)
  assert_true(@num.within(params.roi[0], 3.0, 1.0e-15))
  assert_true(@num.within(params.share[0], 3.0 * 8.0 / 4.0 / 40.0, 1.0e-15))
  assert_eq(build(1.0).spec.effect_scale, [8.0])
}

///|
test "logp_and_grad gives the same answer when the workspace of every kind of channel is reused" {
  let (dataset, expected, _) = channel_cases()[0]
  let data = channel_model_data(dataset, expected.config)
  let work = @model.Workspace::new(data)
  let first = FixedArray::make(data.n_params(), 0.0)
  let again = FixedArray::make(data.n_params(), 0.0)
  let logp = @model.logp_and_grad(expected.points[0].theta, data, work, first)
  let _ = @model.logp_and_grad(expected.points[1].theta, data, work, again)
  let logp_again = @model.logp_and_grad(
    expected.points[0].theta,
    data,
    work,
    again,
  )
  assert_eq(logp_again, logp)
  assert_eq(again, first)
}

///|
/// The priors of a channel, none at its default.
fn moved_priors(variable : @model.Variable) -> @model.Priors {
  let (ec_mu, ec_sd) = match variable {
    Media | Linear => (1.3, 0.5)
    ReachFrequency => (0.4, 0.6)
  }
  {
    roi_mu: -0.3,
    roi_sd: 0.6,
    share_a: 2.0,
    share_b: 30.0,
    alpha_a: 2.5,
    alpha_b: 1.5,
    ec_mu,
    ec_sd,
    slope_mu: 0.2,
    slope_sd: 0.7,
  }
}

///|
test "the gradient under priors set per channel is the slope of the log density: central differences within 1e-6" {
  let (dataset, expected, _) = channel_cases()[0]
  let channels = dataset.specs
    .map(@testdata.channel_of)
    .map(channel => {
      @model.Channel::new(
        variable=channel.variable,
        effect=channel.effect,
        priors=moved_priors(channel.variable),
      )
    })
  let data = channel_model_data(dataset, expected.config, channels~)
  let n = data.n_params()
  let work = @model.Workspace::new(data)
  let grad = FixedArray::make(n, 0.0)
  let scratch = FixedArray::make(n, 0.0)
  let step = 1.0e-5
  for p in 0..<2 {
    let theta = expected.points[p].theta.copy()
    let _ = @model.logp_and_grad(theta, data, work, grad)
    for i in 0..<n {
      let at = theta[i]
      theta[i] = at + step
      let above = @model.logp_and_grad(theta, data, work, scratch)
      theta[i] = at - step
      let below = @model.logp_and_grad(theta, data, work, scratch)
      theta[i] = at
      let slope = (above - below) / (2.0 * step)
      let size = if grad[i].abs() > 1.0 { grad[i].abs() } else { 1.0 }
      assert_true((slope - grad[i]).abs() <= 1.0e-6 * size)
    }
  }
}

///|
test "priors set per channel change the log density by their own densities" {
  let (dataset, expected, _) = channel_cases()[0]
  let channels = dataset.channels()
  let moved = channels.map(channel => {
    @model.Channel::new(
      variable=channel.variable,
      effect=channel.effect,
      priors=moved_priors(channel.variable),
    )
  })
  let data = channel_model_data(dataset, expected.config)
  let data_moved = channel_model_data(dataset, expected.config, channels=moved)
  let n = data.n_params()
  let c = data.n_channels()
  let grad = FixedArray::make(n, 0.0)
  let normal = (x : Double, mu : Double, sd : Double) => {
    let z = (x - mu) / sd
    -0.5 * z * z - @num.log(sd) - 0.5 * @num.log(2.0 * 3.141592653589793)
  }
  let beta = (x : Double, a : Double, b : Double) => {
    (a - 1.0) * @num.log(x) + (b - 1.0) * @num.log1p(-x) - @num.log_beta(a, b)
  }
  let truncated = (x : Double, mu : Double, sd : Double) => {
    let mass = @num.norm_cdf((@model.EC_HI - mu) / sd) -
      @num.norm_cdf((@model.EC_LO - mu) / sd)
    normal(x, mu, sd) - @num.log(mass)
  }
  // The density of each parameter on its own scale: the Jacobians of the
  // unconstrained coordinates are the same in both models and cancel.
  let prior = (model : @model.ModelData, theta : FixedArray[Double]) => {
    let params = @model.constrain(theta, model) catch { _ => panic() }
    let mut total = 0.0
    for i in 0..<c {
      total += if model.spec.is_share[i] {
        beta(params.effect[i], model.spec.share_a[i], model.spec.share_b[i])
      } else {
        normal(theta[i], model.spec.roi_mu[i], model.spec.roi_sd[i])
      }
      total += beta(
        params.alpha[i],
        model.spec.alpha_a[i],
        model.spec.alpha_b[i],
      )
      if model.spec.is_rf[i] {
        let j = model.spec.slope_index[i]
        total += normal(
          theta[2 * c + i],
          model.spec.ec_mu[i],
          model.spec.ec_sd[i],
        )
        total += normal(
          theta[3 * c + j],
          model.spec.slope_mu[i],
          model.spec.slope_sd[i],
        )
      } else {
        total += truncated(
          params.ec[i],
          model.spec.ec_mu[i],
          model.spec.ec_sd[i],
        )
      }
    }
    total
  }
  for point in expected.points {
    let theta = point.theta
    let logp = @model.logp_and_grad(
      theta,
      data,
      @model.Workspace::new(data),
      grad,
    )
    let logp_moved = @model.logp_and_grad(
      theta,
      data_moved,
      @model.Workspace::new(data_moved),
      grad,
    )
    let expected_change = prior(data_moved, theta) - prior(data, theta)
    assert_true((logp_moved - logp - expected_change).abs() <= 1.0e-9)
  }
}

///|
test "quick_start keeps the ec of a media channel inside its range" {
  let d = @model.Priors::default()
  let channels = [
    @model.Channel::new(priors={ ..d, ec_mu: -1.0, ec_sd: 1.0, }),
    @model.Channel::new(priors={ ..d, ec_mu: 10.5, ec_sd: 1.0, }),
    @model.Channel::new(priors={ ..d, ec_mu: 0.15, }),
  ]
  let spend : Array[FixedArray[Double]] = [
    [1.0, 2.0, 3.0, 4.0],
    [2.0, 1.0, 0.0, 5.0],
    [3.0, 3.0, 1.0, 2.0],
  ]
  let data = @model.build_channel_model_data(
    [5.0, 9.0, 7.0, 12.0],
    spend,
    [[1.0, 1.0, 1.0, 1.0]],
    2,
    channels,
    media=spend,
  )
  let start = start_of(National(data))
  let ec = @model.constrain(start, data).ec
  let span = @model.EC_HI - @model.EC_LO
  assert_true(@num.within(ec[0], @model.EC_LO + 0.01 * span, 1.0e-12))
  assert_true(@num.within(ec[1], @model.EC_HI - 0.01 * span, 1.0e-12))
  assert_true(@num.within(ec[2], @model.EC_LO + 0.01 * span, 1.0e-12))
  let work = @model.Workspace::new(data)
  let grad = FixedArray::make(data.n_params(), 0.0)
  let value = @model.logp_and_grad(start, data, work, grad)
  assert_false(value.is_nan() || value.is_inf())
  for g in grad {
    assert_false(g.is_nan() || g.is_inf())
  }
  assert_eq(@model.EC_START_INSET, 0.01)
}
