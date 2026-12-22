///|
/// A model of two periods and two channels described by `channels`; the
/// second has no spend when `unspent`.
fn small_model(
  channels : Array[@model.Channel],
  frequency~ : Array[FixedArray[Double]] = [],
  unspent~ : Bool = false,
  media~ : Array[FixedArray[Double]] = [[1.0, 2.0], [3.0, 5.0]],
  kpi~ : FixedArray[Double] = [1.0, 3.0],
) -> @model.ModelData raise {
  let spend : Array[FixedArray[Double]] = [
    [1.0, 2.0],
    if unspent {
      [0.0, 0.0]
    } else {
      [4.0, 4.0]
    },
  ]
  @model.build_channel_model_data(
    kpi,
    spend,
    [[1.0, 1.0]],
    2,
    channels,
    media~,
    frequency~,
  )
}

///|
/// The error `build` raises, if any.
fn refusal(build : () -> @model.ModelData raise) -> Error? {
  try {
    let _ = build()
    None
  } catch {
    e => Some(e)
  }
}

///|
test "build_channel_model_data reads each channel's variable, effect and frequency" {
  let rf = @model.Channel::new(variable=ReachFrequency, effect=Share)
  let frequency : Array[FixedArray[Double]] = [[], [0.0, 2.0]]
  let data = small_model(
    [@model.Channel::new(), rf],
    frequency~,
    unspent=true,
    media=[[1.0, 2.0], [0.0, 5.0]],
  )
  assert_eq(data.spec.rf_channels.length(), 1)
  assert_eq(data.n_params(), 2 * 3 + 1 + 1 + 1)
  assert_eq(data.spec.is_rf, [false, true])
  assert_eq(data.spec.is_share, [false, true])
  assert_eq(data.spec.rf_channels, [1])
  assert_eq(data.spec.slope_index, [-1, 0])
  assert_eq(data.frequency, [[], [0.0, 2.0]])
  assert_eq(data.log_frequency, [[], [0.0, @num.log(2.0)]])
  assert_eq(data.media[1], [0.0, 1.0])
  assert_eq(data.spec.spend_total, [3.0, 0.0])
  assert_eq(data.spec.kpi_total, 4.0)
  assert_eq(data.spec.effect_scale, [3.0, 4.0])
  assert_eq(data.spec.ec_mu, [@model.EC_MU, @model.RF_EC_MU])
  assert_eq(data.spec.share_log_beta[1], @num.log_beta(1.0, 99.0))
  assert_eq(data.spec.log_slope_sd[1], @num.log(@model.RF_SLOPE_SD))
}

///|
test "build_channel_model_data refuses a description that does not cover every channel" {
  let one = refusal(() => small_model([@model.Channel::new()]))
  assert_true(one is Some(@model.ChannelCount(expected=2, got=1)))
  let plain = [@model.Channel::new(), @model.Channel::new()]
  let spendless = refusal(() => {
    @model.build_channel_model_data([1.0, 3.0], [[1.0, 2.0]], [], 2, plain, media=[
      [1.0, 2.0],
      [3.0, 5.0],
    ])
  })
  assert_true(spendless is Some(@model.ChannelCount(expected=2, got=1)))
}

///|
test "build_channel_model_data refuses a reach-and-frequency channel without its frequency" {
  let channels = [
    @model.Channel::new(),
    @model.Channel::new(variable=ReachFrequency),
  ]
  assert_true(
    refusal(() => small_model(channels))
    is Some(@model.MissingFrequency(channel=1)),
  )
  let short : Array[FixedArray[Double]] = [[], [1.0]]
  assert_true(
    refusal(() => small_model(channels, frequency=short))
    is Some(@model.SeriesLength(Frequency(1))),
  )
  let first_only : Array[FixedArray[Double]] = [[1.0, 2.0]]
  assert_true(
    refusal(() => small_model(channels, frequency=first_only))
    is Some(@model.MissingFrequency(channel=1)),
  )
}

///|
test "build_channel_model_data refuses an ROI for a channel without spend" {
  let plain = [@model.Channel::new(), @model.Channel::new()]
  assert_true(
    refusal(() => small_model(plain, unspent=true))
    is Some(@model.RoiWithoutSpend(channel=1)),
  )
  let shared = [@model.Channel::new(), @model.Channel::new(effect=Share)]
  assert_true(refusal(() => small_model(shared, unspent=true)) is None)
}

///|
test "build_channel_model_data refuses a constant KPI and a variable that is always zero" {
  let plain = [@model.Channel::new(), @model.Channel::new()]
  assert_true(
    refusal(() => small_model(plain, kpi=[2.0, 2.0]))
    is Some(@transform.ConstantKpi),
  )
  assert_true(
    refusal(() => small_model(plain, media=[[1.0, 2.0], [0.0, 0.0]]))
    is Some(@transform.NoSpend),
  )
}

///|
test "build_channel_model_data refuses a prior parameter out of range" {
  let wide = { ..@model.Priors::default(), roi_sd: 0.0, }
  let channels = [@model.Channel::new(), @model.Channel::new(priors=wide)]
  assert_true(
    refusal(() => small_model(channels))
    is Some(@model.PriorOutOfRange(channel=1)),
  )
}

///|
test "paid_total_prior wants a KPI total and spend totals above 0" {
  let nan = @double.not_a_number
  assert_true(@model.paid_total_prior(10.0, [1.0, 2.0]) is Some(_))
  assert_true(@model.paid_total_prior(0.0, [1.0]) is None)
  assert_true(@model.paid_total_prior(-1.0, [1.0]) is None)
  assert_true(@model.paid_total_prior(nan, [1.0]) is None)
  assert_true(@model.paid_total_prior(10.0, []) is None)
  assert_true(@model.paid_total_prior(10.0, [1.0, 0.0]) is None)
  assert_true(@model.paid_total_prior(10.0, [@double.infinity]) is None)
}

///|
/// The error `build_model_data` raises for two periods and two channels.
fn simple_refusal(
  kpi : FixedArray[Double],
  spend : Array[FixedArray[Double]],
  base : Array[FixedArray[Double]],
) -> Error? {
  refusal(() => @model.build_model_data(kpi, spend, base, 2))
}

///|
/// The same for `build_channel_model_data` with two plain channels.
fn described_refusal(
  spend : Array[FixedArray[Double]],
  media : Array[FixedArray[Double]],
) -> Error? {
  let plain = [@model.Channel::new(), @model.Channel::new()]
  refusal(() => {
    @model.build_channel_model_data(
      [1.0, 3.0],
      spend,
      [[1.0, 1.0]],
      2,
      plain,
      media~,
    )
  })
}

///|
test "both builders refuse a series of the wrong length, a number that is not finite and a negative one" {
  let nan = @double.not_a_number
  let inf = @double.infinity
  let good : Array[FixedArray[Double]] = [[1.0, 2.0], [3.0, 5.0]]
  let kpi : FixedArray[Double] = [1.0, 3.0]
  let base : Array[FixedArray[Double]] = [[1.0, 1.0]]
  assert_true(simple_refusal(kpi, good, base) is None)
  assert_true(described_refusal(good, good) is None)
  assert_true(simple_refusal([], [], []) is Some(@model.SeriesLength(Kpi)))
  assert_true(
    simple_refusal([1.0, nan], good, base) is Some(@model.NotFinite(Kpi)),
  )
  assert_true(
    simple_refusal([1.0, inf], good, base) is Some(@model.NotFinite(Kpi)),
  )
  assert_true(
    simple_refusal([1.7e308, 1.7e308], good, base)
    is Some(@model.NotFinite(Kpi)),
  )
  assert_true(
    described_refusal([[1.0, 2.0], [1.7e308, 1.7e308]], good)
    is Some(@model.NotFinite(Spend(1))),
  )
  assert_true(
    simple_refusal(kpi, [[1.0, 2.0], [3.0]], base)
    is Some(@model.SeriesLength(Spend(1))),
  )
  assert_true(
    simple_refusal(kpi, [[1.0, 2.0, 4.0], [3.0, 5.0]], base)
    is Some(@model.SeriesLength(Spend(0))),
  )
  assert_true(
    simple_refusal(kpi, [[1.0, nan], [3.0, 5.0]], base)
    is Some(@model.NotFinite(Spend(0))),
  )
  assert_true(
    simple_refusal(kpi, [[1.0, 2.0], [-3.0, 5.0]], base)
    is Some(@model.Negative(Spend(1))),
  )
  assert_true(
    simple_refusal(kpi, good, [[1.0, 1.0], [1.0]])
    is Some(@model.SeriesLength(Base(1))),
  )
  assert_true(
    simple_refusal(kpi, good, [[1.0, inf]]) is Some(@model.NotFinite(Base(0))),
  )
  assert_true(simple_refusal(kpi, good, [[1.0, -4.0]]) is None)
  assert_true(
    described_refusal(good, [[1.0, 2.0], [3.0]])
    is Some(@model.SeriesLength(Media(1))),
  )
  assert_true(
    described_refusal(good, [[1.0, 2.0], [3.0, nan]])
    is Some(@model.NotFinite(Media(1))),
  )
  assert_true(
    described_refusal(good, [[-1.0, 2.0], [3.0, 5.0]])
    is Some(@model.Negative(Media(0))),
  )
  assert_true(
    described_refusal([[1.0, 2.0], [3.0, -5.0]], good)
    is Some(@model.Negative(Spend(1))),
  )
}

///|
test "both builders want a max_lag from 0 to the number of periods and a positive value of a unit" {
  let good : Array[FixedArray[Double]] = [[1.0, 2.0]]
  let lagged = (max_lag : Int32) => {
    refusal(() => @model.build_model_data([1.0, 3.0], good, [], max_lag))
  }
  assert_true(lagged(0) is None)
  assert_true(lagged(2) is None)
  assert_true(lagged(-1) is Some(@model.MaxLag(-1)))
  assert_true(lagged(3) is Some(@model.MaxLag(3)))
  let valued = (kpi_value : Double) => {
    refusal(() => {
      @model.build_channel_model_data(
        [1.0, 3.0],
        good,
        [],
        2,
        [@model.Channel::new()],
        media=good,
        kpi_value~,
      )
    })
  }
  assert_true(valued(2.5) is None)
  for bad in [0.0, -1.0, @double.not_a_number, @double.infinity] {
    assert_true(valued(bad) is Some(@model.KpiValue))
  }
}

///|
test "build_channel_model_data wants a frequency that is 0 exactly where the reach is 0" {
  let channels = [
    @model.Channel::new(),
    @model.Channel::new(variable=ReachFrequency),
  ]
  let media : Array[FixedArray[Double]] = [[1.0, 2.0], [0.0, 5.0]]
  let with_frequency = (second : FixedArray[Double]) => {
    refusal(() => small_model(channels, media~, frequency=[[], second]))
  }
  assert_true(with_frequency([0.0, 2.0]) is None)
  assert_true(
    with_frequency([0.0, 0.0]) is Some(@model.FrequencyWithoutReach(channel=1)),
  )
  assert_true(
    with_frequency([1.5, 2.0]) is Some(@model.FrequencyWithoutReach(channel=1)),
  )
  assert_true(
    with_frequency([0.0, -2.0]) is Some(@model.Negative(Frequency(1))),
  )
  assert_true(
    with_frequency([0.0, @double.not_a_number])
    is Some(@model.NotFinite(Frequency(1))),
  )
  assert_true(
    with_frequency([0.0, @double.infinity])
    is Some(@model.NotFinite(Frequency(1))),
  )
}

///|
test "build_channel_model_data refuses a share of a KPI whose total is not positive" {
  let shared = [@model.Channel::new(), @model.Channel::new(effect=Share)]
  assert_true(
    refusal(() => small_model(shared, kpi=[-3.0, 1.0]))
    is Some(@model.ShareOfNoKpi(channel=1)),
  )
  assert_true(
    refusal(() => small_model(shared, kpi=[-1.0, 1.0]))
    is Some(@model.ShareOfNoKpi(channel=1)),
  )
  let plain = [@model.Channel::new(), @model.Channel::new()]
  assert_true(refusal(() => small_model(plain, kpi=[-3.0, 1.0])) is None)
}

///|
test "build_channel_model_data refuses an ROI for a first channel without spend" {
  let build = (channels : Array[@model.Channel]) => {
    @model.build_channel_model_data(
      [1.0, 3.0],
      [[0.0, 0.0], [4.0, 4.0]],
      [[1.0, 1.0]],
      2,
      channels,
      media=[[1.0, 2.0], [3.0, 5.0]],
    )
  }
  let plain = [@model.Channel::new(), @model.Channel::new()]
  assert_true(
    refusal(() => build(plain)) is Some(@model.RoiWithoutSpend(channel=0)),
  )
  let shared = [@model.Channel::new(effect=Share), @model.Channel::new()]
  assert_true(refusal(() => build(shared)) is None)
}
