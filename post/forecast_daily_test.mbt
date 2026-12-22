///|
#derive(FromJson)
priv struct DailyForecast {
  draws : Array[FixedArray[Double]]
  media : Array[FixedArray[Double]]
  noise_seed : Int32
  future_base : Array[Array[Double]]
  assumed : Array[Int32]
  baseline : GoldenSummary
  contributions : GoldenSummary
  expected : GoldenSummary
  channel_totals : GoldenSummary
  uplift : GoldenSummary
  expected_total : GoldenSummary
  predicted : GoldenSummary
  predicted_total : GoldenSummary
}

///|
#derive(FromJson)
priv struct DailyModel {
  n_channels : Int32
  forecast : DailyForecast
}

///|
#derive(FromJson)
priv struct DailyConfig {
  n_knots : Int32
  fourier_order : Int32
  period : Double
  max_lag : Int32
  season_sd : Double
  season_power : Double
  first_weekday : Int32
}

///|
#derive(FromJson)
priv struct DailyDataset {
  kpi : FixedArray[Double]
  spend : FixedArray[Double]
  config : DailyConfig
}

///|
#derive(FromJson)
priv struct DailyGolden {
  dataset : DailyDataset
  models : Map[String, DailyModel]
}

///|
test "a forecast of a model of days continues its weekdays, with and without its channel, as daily.json" {
  let golden : DailyGolden = @json.from_json(
    @json.parse(@testdata.daily_golden),
  )
  let d = golden.dataset
  let c = d.config
  let config : @model.Config = {
    n_knots: c.n_knots,
    fourier_order: c.fourier_order,
    period: c.period,
    max_lag: c.max_lag,
    season_sd: c.season_sd,
    season_power: c.season_power,
    group_rho: 0.0,
    first_weekday: c.first_weekday,
  }
  let t = d.kpi.length()
  let base = @model.base_design(t, config, [])
  for name in ["no_channels", "one_channel"] {
    let entry = golden.models.get(name).unwrap()
    let want = entry.forecast
    let spend = if entry.n_channels == 0 { [] } else { [d.spend] }
    let data = @model.build_model_data(
      d.kpi,
      spend,
      base,
      config.max_lag,
      coef_sd=@model.coef_sd(config, base.length()),
    )
    let horizon = want.future_base.length()
    let (future, assumed) = @post.future_base_design(t, config, horizon, [], [])
    assert_eq(assumed, want.assumed)
    assert_eq(future.length(), data.n_base())
    for j, column in future {
      assert_true(
        all_close(column, want.future_base.map(row => row[j]), 1.0e-12),
      )
    }
    let got = @post.forecast(
      want.draws,
      National(data),
      future,
      want.media,
      noise_seed=want.noise_seed.to_uint64(),
    )
    let tolerance = 1.0e-10
    for h in 0..<horizon {
      let at = v => item(v, h)
      assert_true(summary_close(got.baseline[h], want.baseline, at, tolerance))
      assert_true(summary_close(got.expected[h], want.expected, at, tolerance))
      for i in 0..<entry.n_channels {
        assert_true(
          summary_close(
            got.contributions[i][h],
            want.contributions,
            v => item(item(v, h), i),
            tolerance,
          ),
        )
      }
    }
    assert_eq(got.channel_totals.length(), entry.n_channels)
    for i in 0..<entry.n_channels {
      assert_true(
        summary_close(
          got.channel_totals[i],
          want.channel_totals,
          v => item(v, i),
          tolerance,
        ),
      )
    }
    assert_true(summary_close(got.uplift, want.uplift, whole, tolerance))
    assert_true(
      summary_close(got.expected_total, want.expected_total, whole, tolerance),
    )
    guard (got.predicted, got.predicted_total) is (Some(series), Some(total)) else {
      fail("a forecast with a noise seed has a predicted KPI")
    }
    for h in 0..<horizon {
      assert_true(
        summary_close(series[h], want.predicted, v => item(v, h), tolerance),
      )
    }
    assert_true(summary_close(total, want.predicted_total, whole, tolerance))
  }
}
