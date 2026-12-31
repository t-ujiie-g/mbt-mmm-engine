///|
#derive(FromJson)
priv struct GeoFit {
  fitted : Array[Double]
  in_sample : GoldenMetrics
  holdout : GoldenHoldout
}

///|
/// What geo_results.json holds for a dataset; the forecasts are those of
/// `check_planned_forecast`, `forecast_sigma_per_geo` with its own draws.
#derive(FromJson)
priv struct GeoCase {
  config : GoldenConfig
  draws : Array[FixedArray[Double]]
  kpi : Array[Json]
  spend : Array[Array[Double]]
  multipliers : FixedArray[Double]
  results : GoldenResults
  pooled_roi : Array[GoldenPooled]
  spans : Array[GoldenSpan]
  per_geo : Array[GoldenPerGeo]
  period_multipliers : FixedArray[Double]
  period_sets : Array[GoldenPeriodSet]
  reallocation : Array[GoldenReallocation]
  forecast : Array[Json]
  next_move : GoldenGeoMove
  forecast_sigma_per_geo : Json
  fit : GeoFit
}

///|
#derive(FromJson)
priv struct GeoResultsGolden {
  geo_small : GeoCase
  geo_skewed : GeoCase
}

///|
#derive(FromJson)
priv struct GeoDraws {
  draws : Array[FixedArray[Double]]
}

///|
#derive(FromJson)
priv struct RecordedGeoResults {
  results : GeoCase
}

///|
/// Each geo dataset with its entry of geo_results.json, and one without a KPI in some periods
/// with that of recorded.json.
fn geo_cases() -> Array[(@testdata.GeoDataset, GeoCase)] raise {
  let golden : GeoResultsGolden = @json.from_json(
    @json.parse(@testdata.geo_results_golden),
  )
  let (gapped, entry) = @testdata.recorded_geo()
  let recorded : RecordedGeoResults = @json.from_json(entry)
  [
    (gapped, recorded.results),
    (@testdata.GeoDataset::parse(@testdata.geo_small_fixture), golden.geo_small),
    (
      @testdata.GeoDataset::parse(@testdata.geo_skewed_fixture),
      golden.geo_skewed,
    ),
  ]
}

///|
/// The KPI of the country.
fn country_kpi(dataset : @testdata.GeoDataset) -> FixedArray[Double] {
  @model.GeoSeries::PerGeo(dataset.kpi).national()
}

///|
/// Each channel's spend in the country.
fn country_spend(dataset : @testdata.GeoDataset) -> Array[FixedArray[Double]] {
  dataset.spend.map(series => series.national())
}

///|
test "the results of a geo model match geo_results.json within 1e-10" {
  for case_ in geo_cases() {
    let (dataset, golden) = case_
    let model = dataset.model()
    let got = @post.results(golden.draws, model, golden.multipliers)
    assert_eq(got.baseline.length(), dataset.kpi[0].length())
    assert_eq(got.contributions.length(), dataset.spend.length())
    check_results(got, golden.results)
    for pooled in golden.pooled_roi {
      let roi = @post.pooled_roi(golden.draws, model, pooled.members)
      assert_true(summary_close(roi, pooled.roi, 1.0e-10))
    }
  }
}

///|
test "the spans of a geo model match geo_results.json within 1e-10, KPI and spend within 1e-12" {
  for case_ in geo_cases() {
    let (dataset, golden) = case_
    let kpi = country_kpi(dataset)
    let spend = country_spend(dataset)
    for t, want in golden.kpi {
      match want {
        Number(want, ..) => assert_true(@num.within(kpi[t], want, 1.0e-12))
        _ => assert_true(kpi[t].is_nan())
      }
    }
    for i, series in spend {
      assert_true(all_close(series, column(golden.spend, i), 1.0e-12))
    }
    check_spans(golden.draws, dataset.model(), kpi, spend, golden.spans)
  }
}

///|
test "the period curves and trials of a geo model match geo_results.json within 1e-10, spend within 1e-12" {
  for case_ in geo_cases() {
    let (dataset, golden) = case_
    let model = dataset.model()
    let spend = country_spend(dataset)
    check_period_sets(
      golden.draws,
      model,
      spend,
      golden.period_multipliers,
      golden.period_sets,
    )
  }
}

///|
test "the reallocation of a geo model matches geo_results.json: steps equal, spend within 1e-12, summaries within 1e-10" {
  for case_ in geo_cases() {
    let (dataset, golden) = case_
    let model = dataset.model()
    assert_eq(golden.reallocation.map(r => r.name), ["defaults", "wider"])
    for want in golden.reallocation {
      check_reallocation(run_reallocation(golden.draws, model, want), want)
    }
  }
}

///|
test "the forecasts of a geo model match geo_results.json, with one sigma and with one per geo" {
  for case_ in geo_cases() {
    let (dataset, golden) = case_
    let check = (
      want : Json,
      draws : Array[FixedArray[Double]],
      model : @model.Model,
    ) => {
      check_planned_forecast(
        want,
        draws,
        model,
        dataset.kpi[0].length(),
        dataset.controls,
        golden.config,
      )
    }
    let names = []
    for want in golden.forecast {
      let { name, .. } : GoldenMediaPlan = @json.from_json(want)
      names.push(name)
      check(want, golden.draws, dataset.model())
    }
    assert_eq(names, ["controls_at_mean", "controls_planned"])
    let want = golden.forecast_sigma_per_geo
    let { draws, } : GeoDraws = @json.from_json(want)
    check(want, draws, dataset.model(sigma_per_geo=true))
  }
}

///|
test "the fit of a geo model and its holdout match geo_results.json within 1e-10" {
  for case_ in geo_cases() {
    let (dataset, golden) = case_
    let kpi = country_kpi(dataset)
    let t = kpi.length()
    let recorded = if dataset.recorded.is_empty() {
      FixedArray::make(t, true)
    } else {
      dataset.recorded
    }
    let metrics = (fitted : FixedArray[Double]) => {
      let from = t - fitted.length()
      let known = FixedArray::makei(fitted.length(), i => recorded[from + i])
      @post.fit_metrics(
        @num.select(after(kpi, from), known),
        @num.select(fitted, known),
      )
    }
    let fitted = @post.fitted(golden.draws, dataset.model())
    assert_true(all_close(fitted, golden.fit.fitted, 1.0e-10))
    assert_true(metrics_close(metrics(fitted), golden.fit.in_sample, 1.0e-10))
    let want = golden.fit.holdout
    let h = @post.holdout_length(recorded)
    assert_eq(h, want.length)
    let train = dataset.head(t - h)
    let config = to_config(golden.config)
    let held = @post.held_out(
      want.draws,
      train.model(config~),
      config,
      train.controls,
      actual_after(dataset, t - h),
      h,
    )
    assert_true(all_close(held, want.fitted, 1.0e-10))
    assert_true(metrics_close(metrics(held), want.metrics, 1.0e-10))
  }
}
