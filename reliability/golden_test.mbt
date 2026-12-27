///|
#derive(FromJson)
priv struct GoldenChannelData {
  flags : Array[String]
  active_periods : Int32
  variation : Double
  max_correlation : Double
  max_correlation_with : Int32
  calendar_share : Json
  season_correlation : Json
}

///|
#derive(FromJson)
priv struct GoldenData {
  points_per_effect : Double
  data_level : String
  kpi_calendar_share : Json
  channels : Array[GoldenChannelData]
}

///|
#derive(FromJson)
priv struct GoldenPosterior {
  flags : Array[String]
  contraction : Double
  interval_ratio : Double
  rhat : Double
  ess_bulk : Double
}

///|
#derive(FromJson)
priv struct GoldenRun {
  divergent : Int32
  draws : Int32
  flags : Array[String]
  labels : Array[String]
}

///|
/// `effect_draws` is chains x draws x channels.
#derive(FromJson)
priv struct ReliabilityCase {
  channels : Array[String]
  n_base : Int32
  periods_per_year : Double
  data : GoldenData
  effect_draws : Array[Array[Array[Double]]]
  posterior : Array[GoldenPosterior]
  share_q50 : Array[Double]
  effect : Array[Array[String]]
  runs : Array[GoldenRun]
}

///|
#derive(FromJson)
priv struct ReliabilityGolden {
  weekly_3ch : ReliabilityCase
  weekly_low : ReliabilityCase
  weekly_short : ReliabilityCase
  weekly_mixed : ReliabilityCase
  weekly_count : ReliabilityCase
}

///|
/// Each dataset with its entry of reliability.json.
fn cases() -> Array[(@testdata.Dataset, ReliabilityCase)] raise {
  let golden : ReliabilityGolden = @json.from_json(
    @json.parse(@testdata.reliability_golden),
  )
  let read = @testdata.Dataset::parse
  [
    (read(@testdata.weekly_3ch_fixture), golden.weekly_3ch),
    (read(@testdata.weekly_low_fixture), golden.weekly_low),
    (read(@testdata.weekly_short_fixture), golden.weekly_short),
    (read(@testdata.weekly_mixed_fixture), golden.weekly_mixed),
    (read(@testdata.weekly_count_fixture), golden.weekly_count),
  ]
}

///|
/// The draws of channel `channel` in each chain.
fn channel_chains(
  draws : Array[Array[Array[Double]]],
  channel : Int32,
) -> Array[FixedArray[Double]] {
  draws.map(chain => FixedArray::makei(chain.length(), d => chain[d][channel]))
}

///|
fn names(flags : Array[@reliability.Flag]) -> Array[String] {
  flags.map(flag => flag.name())
}

///|
/// Whether `got` is within `tolerance` of a golden's number, or not a number
/// where the golden has null.
fn same_number(got : Double, want : Json, tolerance : Double) -> Bool {
  match want {
    Null => got.is_nan()
    Number(w, ..) => @num.within(got, w, tolerance)
    _ => false
  }
}

///|
fn inputs_of(
  dataset : @testdata.Dataset,
  expected : ReliabilityCase,
) -> @reliability.DataFlags {
  @reliability.data_flags(
    dataset.media,
    expected.n_base,
    dataset.kpi,
    expected.periods_per_year,
  )
}

///|
/// Checks data flags against a golden: flags, counts and partners identical,
/// values within 1e-9.
fn check_data_flags(
  got : @reliability.DataFlags,
  want : GoldenData,
) -> Unit raise {
  assert_eq(got.data_level.name(), want.data_level)
  assert_true(
    same_number(got.kpi_calendar_share, want.kpi_calendar_share, 1.0e-9),
  )
  assert_true(
    @num.within(got.points_per_effect, want.points_per_effect, 1.0e-12),
  )
  assert_eq(got.channels.length(), want.channels.length())
  for i, want in want.channels {
    let channel = got.channels[i]
    assert_eq(names(channel.flags), want.flags)
    assert_eq(channel.active_periods, want.active_periods)
    assert_eq(channel.max_correlation_with, want.max_correlation_with)
    assert_true(@num.within(channel.variation, want.variation, 1.0e-9))
    assert_true(
      @num.within(channel.max_correlation, want.max_correlation, 1.0e-9),
    )
    assert_true(
      same_number(channel.calendar_share, want.calendar_share, 1.0e-9),
    )
    assert_true(
      same_number(channel.season_correlation, want.season_correlation, 1.0e-9),
    )
  }
}

///|
test "data_flags match reliability.json: flags, counts and partners identical, values within 1e-9" {
  for case_ in cases() {
    let (dataset, expected) = case_
    assert_eq(expected.data.channels.length(), expected.channels.length())
    check_data_flags(inputs_of(dataset, expected), expected.data)
  }
}

///|
test "posterior_flags match reliability.json: flags identical, values within 1e-9" {
  for case_ in cases() {
    let (dataset, expected) = case_
    let data = dataset.fixture_model()
    assert_eq(data.n_base(), expected.n_base)
    for i, want in expected.posterior {
      let got = @reliability.posterior_flags(
        channel_chains(expected.effect_draws, i),
        data.spec,
        i,
      )
      assert_eq(names(got.flags), want.flags)
      assert_true(@num.within(got.contraction, want.contraction, 1.0e-9))
      assert_true(@num.within(got.interval_ratio, want.interval_ratio, 1.0e-9))
      assert_true(@num.within(got.rhat, want.rhat, 1.0e-9))
      assert_true(@num.within(got.ess_bulk, want.ess_bulk, 1.0e-8))
    }
  }
}

///|
test "labels match reliability.json under 0, 1 and 1% divergent transitions" {
  for case_ in cases() {
    let (dataset, expected) = case_
    let data = dataset.fixture_model()
    let inputs = inputs_of(dataset, expected)
    assert_eq(expected.runs.length(), 3)
    for run in expected.runs {
      let from_run = @reliability.run_flags(run.divergent, run.draws)
      assert_eq(names(from_run), run.flags)
      let labels = Array::makei(data.n_channels(), i => {
        let posterior = @reliability.posterior_flags(
          channel_chains(expected.effect_draws, i),
          data.spec,
          i,
        )
        let effect = @reliability.effect_flags(expected.share_q50[i])
        assert_eq(names(effect), expected.effect[i])
        let flags = [
          ..inputs.channels[i].flags,
          ..posterior.flags,
          ..effect,
          ..from_run,
        ]
        @reliability.label(inputs.data_level, flags).name()
      })
      assert_eq(labels, run.labels)
    }
  }
}
