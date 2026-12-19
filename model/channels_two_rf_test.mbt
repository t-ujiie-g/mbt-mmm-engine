///|
/// A model of ten periods whose first and last channels are reach and
/// frequency, the first with a share and no spend, around a channel of spend;
/// no prior is at its default. The expected values of the tests below are the
/// reference's for the same inputs.
fn two_rf_model() -> @model.ModelData raise {
  let none = FixedArray::make(10, 0.0)
  let media : Array[FixedArray[Double]] = [
    [4.0, 0.0, 6.0, 3.0, 0.0, 5.0, 2.0, 7.0, 1.0, 3.0],
    [3.0, 8.0, 0.0, 2.0, 5.0, 9.0, 1.0, 4.0, 6.0, 2.0],
    [2.0, 5.0, 1.0, 0.0, 4.0, 3.0, 6.0, 0.0, 2.0, 8.0],
  ]
  let frequency : Array[FixedArray[Double]] = [
    [1.5, 0.0, 2.5, 1.2, 0.0, 3.0, 1.1, 2.2, 1.0, 1.8],
    none,
    [1.3, 2.8, 1.0, 0.0, 2.1, 1.6, 3.4, 0.0, 1.2, 2.6],
  ]
  let spend : Array[FixedArray[Double]] = [
    none,
    media[1],
    [1.0, 2.0, 1.0, 0.0, 2.0, 1.0, 3.0, 0.0, 1.0, 4.0],
  ]
  let base : Array[FixedArray[Double]] = [
    FixedArray::make(10, 1.0),
    [
      -1.0, -0.7777777777777778, -0.5555555555555556, -0.33333333333333337, -0.11111111111111116,
      0.11111111111111116, 0.33333333333333326, 0.5555555555555554, 0.7777777777777777,
      1.0,
    ],
  ]
  let d = @model.Priors::default()
  let channels = [
    @model.Channel::new(variable=ReachFrequency, effect=Share, priors={
      ..d,
      share_a: 2.0,
      share_b: 30.0,
      alpha_a: 2.5,
      alpha_b: 1.5,
      ec_mu: 0.4,
      ec_sd: 0.6,
      slope_mu: 0.2,
      slope_sd: 0.7,
    }),
    @model.Channel::new(priors={
      ..d,
      roi_mu: -0.3,
      roi_sd: 0.6,
      alpha_a: 1.0,
      alpha_b: 3.0,
      ec_mu: 9.0,
      ec_sd: 2.0,
    }),
    @model.Channel::new(variable=ReachFrequency, priors={
      ..d,
      roi_mu: 0.5,
      roi_sd: 0.8,
      alpha_a: 3.0,
      alpha_b: 2.0,
      ec_mu: 0.9,
      ec_sd: 0.3,
      slope_mu: 1.1,
      slope_sd: 0.5,
    }),
  ]
  @model.build_channel_model_data(
    [12.0, 30.0, 21.0, 9.0, 17.0, 26.0, 14.0, 22.0, 11.0, 19.0],
    spend,
    base,
    3,
    channels,
    media~,
    frequency~,
    kpi_value=2.0,
  )
}

///|
let two_rf_thetas : Array[FixedArray[Double]] = [
  [-2.1, 0.3, 0.8, 0.4, -0.7, 1.1, 0.2, 0.9, -0.5, 0.35, 0.6, 0.25, -0.4, -0.3],
  [-3.4, -0.6, -0.2, -1.2, 0.5, -0.4, 0.9, -1.5, 0.3, -0.3, 1.4, -0.6, 0.7, 0.4],
]

///|
test "two channels of reach and frequency have a slope each, in channel order" {
  let data = two_rf_model()
  assert_eq(data.rf_channels.length(), 2)
  assert_eq(data.n_params(), 14)
  assert_eq(data.rf_channels, [0, 2])
  assert_eq(data.slope_index, [0, -1, 1])
  assert_true(@num.within(data.ec_log_norm[1], -0.36895262463195483, 1.0e-13))
  let start : Array[Double] = [
    -2.70805020110221, -0.3, 0.5, 0.5108256237659907, -1.0986122886681098, 0.4054651081081645,
    0.4, 2.186051276738094, 0.9, 0.2, 1.1, 0.0, 0.0, 0.0,
  ]
  assert_true(@testdata.all_within(@model.quick_start(data), start, 1.0e-14))
}

///|
test "logp_and_grad with two channels of reach and frequency matches the reference: value within 1e-10, gradient within 1e-8" {
  let data = two_rf_model()
  let work = @model.Workspace::new(data)
  let grad = FixedArray::make(data.n_params(), 0.0)
  let expected : Array[(Double, Array[Double])] = [
    (
      -53.4146482234615,
      [
        -7.622935249713466, -9.61589991859888, -5.773634139876685, -0.09340073543636021,
        -0.687464307742945, -0.9966119834668207, 0.6723215796084012, 0.5768845591802607,
        15.587504391091812, -0.1884051679316523, 2.0066695067956917, -22.466880577176497,
        -0.3730869625402857, 32.07295218474127,
      ],
    ),
    (
      -42.180010847986516,
      [
        1.0743569001288256, 1.0522085427829304, 1.216935853750773, 1.5376563996714059,
        -1.5486190347576392, 0.9616006588812794, -1.3816964777679253, 3.26218351163919,
        6.657778527437088, 1.0460001335606157, -1.1897679451468246, 1.1220288110330967,
        -1.7983455461894848, -3.1500523254906847,
      ],
    ),
  ]
  for p, point in expected {
    let logp = @model.logp_and_grad(two_rf_thetas[p], data, work, grad)
    assert_true(@num.within(logp, point.0, 1.0e-10))
    assert_true(@testdata.all_within(grad, point.1, 1.0e-8))
  }
}

///|
test "constrain reads the slope of each channel of reach and frequency, and unconstrain puts it back" {
  let data = two_rf_model()
  let params = @model.constrain(two_rf_thetas[0], data)
  assert_true(
    @testdata.all_within(
      params.effect,
      [0.10909682119561293, 1.3498588075760032, 2.225540928492468],
      1.0e-13,
    ),
  )
  assert_true(params.roi[0].is_nan())
  assert_true(@num.within(params.roi[1], 1.3498588075760032, 1.0e-13))
  assert_true(@num.within(params.roi[2], 2.225540928492468, 1.0e-13))
  assert_true(
    @testdata.all_within(
      params.share,
      [0.10909682119561293, 0.14915566934541472, 0.09221854676073761],
      1.0e-13,
    ),
  )
  assert_true(
    @testdata.all_within(
      params.alpha,
      [0.598687660112452, 0.3318122278318339, 0.7502601055951177],
      1.0e-13,
    ),
  )
  assert_true(
    @testdata.all_within(
      params.ec,
      [1.32140275816017, 7.138400075987539, 0.7065306597126334],
      1.0e-13,
    ),
  )
  assert_true(
    @testdata.all_within(
      params.slope,
      [1.4190675485932571, 1.0, 1.8221188003905089],
      1.0e-13,
    ),
  )
  assert_eq(params.b, [0.25, -0.4])
  assert_true(@num.within(params.sigma, 0.7408182206817179, 1.0e-13))
  for theta in two_rf_thetas {
    let back = @model.unconstrain(@model.constrain(theta, data), data)
    assert_eq(back.length(), theta.length())
    for i, value in theta {
      assert_true((back[i] - value).abs() <= 1.0e-12)
    }
  }
}

///|
test "quick_estimate with two channels of reach and frequency follows the reference: evaluations equal, logp within 1e-9" {
  let data = two_rf_model()
  let path : Array[(Int32, Int32, Double)] = [
    (1, 2, -29.019083373938678),
    (2, 3, -27.565445064405615),
    (3, 5, -27.043933094277023),
    (5, 7, -26.653528119759514),
    (8, 10, -26.539494354508157),
    (12, 14, -26.53775319557482),
  ]
  for step in path {
    let early = @model.quick_estimate(data, max_iterations=step.0)
    assert_true(early.stop is Iterations)
    assert_eq(early.evaluations, step.1)
    assert_true(@num.within(early.logp, step.2, 1.0e-9))
  }
  let found = @model.quick_estimate(data)
  assert_true(found.stop is (Gradient | Improvement))
  assert_true((found.logp - -26.53772913036733).abs() <= 1.0e-6)
}
