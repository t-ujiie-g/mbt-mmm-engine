///|
#derive(FromJson)
priv struct GoldenMetrics {
  r2 : Json
  mape : Json
  mape_excluded : Int32
  wmape : Json
}

///|
#derive(FromJson)
priv struct GoldenHoldout {
  length : Int32
  draws : Array[FixedArray[Double]]
  fitted : Array[Double]
  metrics : GoldenMetrics
}

///|
#derive(FromJson)
priv struct FitEntry {
  config : GoldenConfig
  draws : Array[FixedArray[Double]]
  fitted : Array[Double]
  in_sample : GoldenMetrics
  holdout : GoldenHoldout
}

///|
#derive(FromJson)
priv struct FitGolden {
  weekly_3ch : FitEntry
  weekly_mixed : FitEntry
}

///|
fn metrics_close(
  got : @post.FitMetrics,
  want : GoldenMetrics,
  tolerance : Double,
) -> Bool raise {
  got.mape_excluded == want.mape_excluded &&
  close(got.r2, number(want.r2), tolerance) &&
  close(got.mape, number(want.mape), tolerance) &&
  close(got.wmape, number(want.wmape), tolerance)
}

///|
fn after(values : FixedArray[Double], n : Int32) -> FixedArray[Double] {
  FixedArray::makei(values.length() - n, t => values[n + t])
}

///|
/// A dataset's model of its whole data and of its first `n` periods, with
/// the dataset.
priv struct Split {
  whole : @model.ModelData
  train : @model.ModelData
  dataset : @testdata.Dataset
}

///|
fn split(fixture : String, config : GoldenConfig, n : Int32) -> Split raise {
  let dataset = @testdata.Dataset::parse(fixture)
  {
    whole: dataset.model(to_config(config)),
    train: dataset.head(n).model(to_config(config)),
    dataset,
  }
}

///|
fn fit_cases() -> Array[(Split, FitEntry)] raise {
  let golden : FitGolden = @json.from_json(@json.parse(@testdata.fit_golden))
  let n = (entry : FitEntry) => {
    let t = entry.fitted.length()
    t - @post.holdout_length(t)
  }
  [
    (
      split(
        @testdata.weekly_3ch_fixture,
        golden.weekly_3ch.config,
        n(golden.weekly_3ch),
      ),
      golden.weekly_3ch,
    ),
    (
      split(
        @testdata.weekly_mixed_fixture,
        golden.weekly_mixed.config,
        n(golden.weekly_mixed),
      ),
      golden.weekly_mixed,
    ),
  ]
}

///|
test "fitted and the in-sample metrics match fit.json within 1e-10" {
  for case_ in fit_cases() {
    let (split, want) = case_
    let got = @post.fitted(want.draws, National(split.whole))
    assert_true(all_close(got, want.fitted, 1.0e-10))
    let metrics = @post.fit_metrics(split.dataset.kpi, got)
    assert_true(metrics_close(metrics, want.in_sample, 1.0e-10))
  }
}

///|
test "the holdout, refitted on the earlier periods and forecast from the actual plan, matches fit.json within 1e-10" {
  for case_ in fit_cases() {
    let (split, want) = case_
    let t = split.dataset.kpi.length()
    let h = @post.holdout_length(t)
    assert_eq(h, want.holdout.length)
    let n = t - h
    let config = to_config(want.config)
    let (base, assumed) = @post.future_base_design(
      n,
      config,
      h,
      split.dataset.head(n).controls,
      split.dataset.controls.map(v => Some(after(v, n))),
    )
    assert_eq(assumed, [])
    let forecast = @post.forecast(
      want.holdout.draws,
      National(split.train),
      base,
      split.dataset.media.map(v => after(v, n)),
      frequency=split.dataset.frequency.map(v => after(v, n)),
    )
    let held = FixedArray::makei(h, k => forecast.expected[k].mean)
    assert_true(all_close(held, want.holdout.fitted, 1.0e-10))
    let metrics = @post.fit_metrics(after(split.dataset.kpi, n), held)
    assert_true(metrics_close(metrics, want.holdout.metrics, 1.0e-10))
  }
}

///|
test "holdout_length is a tenth of the periods, rounded up" {
  let lengths = [1, 9, 10, 11, 104, 130, 156].map(@post.holdout_length)
  assert_eq(lengths, [1, 1, 1, 2, 11, 13, 16])
}

///|
test "fit_metrics leaves the periods with no KPI out of MAPE alone" {
  let got = @post.fit_metrics([0.0, 2.0, 4.0, 0.0, 5.0], [
    1.0, 2.0, 3.0, 0.0, 6.0,
  ])
  // Mean 2.2: squares of the residuals 3, of the spread 20.8.
  assert_true(@num.within(got.r2, 1.0 - 3.0 / 20.8, 1.0e-15))
  assert_eq(got.mape, (0.0 + 0.25 + 0.2) / 3.0)
  assert_eq(got.mape_excluded, 2)
  assert_eq(got.wmape, 3.0 / 11.0)
}

///|
test "fit_metrics of a perfect fit, and NaN where there is nothing to divide by" {
  let perfect = @post.fit_metrics([1.0, 3.0], [1.0, 3.0])
  assert_eq((perfect.r2, perfect.mape, perfect.wmape), (1.0, 0.0, 0.0))
  let constant = @post.fit_metrics([2.0, 2.0], [1.0, 3.0])
  assert_true(constant.r2.is_nan())
  assert_eq(constant.wmape, 0.5)
  let zeros = @post.fit_metrics([0.0, 0.0], [1.0, 0.0])
  assert_true(zeros.r2.is_nan() && zeros.mape.is_nan() && zeros.wmape.is_nan())
  assert_eq(zeros.mape_excluded, 2)
  let empty = @post.fit_metrics([], [])
  assert_true(empty.r2.is_nan() && empty.mape.is_nan() && empty.wmape.is_nan())
}

///|
test "fit_metrics raises on series of different lengths" {
  let raised = try {
    let _ = @post.fit_metrics([1.0, 2.0], [1.0])
    false
  } catch {
    FitLength(expected=2, got=1) => true
    FitLength(..) => false
  }
  assert_true(raised)
}

///|
test "fitted is the mean of baseline plus contributions, and raises on a short draw" {
  let (split, want) = fit_cases()[0]
  let one = @post.fitted([want.draws[0]], National(split.whole))
  let parts = national_draw(want.draws[0], split.whole).decompose()
  for s in 0..<split.whole.n_times() {
    let sum = parts.contributions.fold(init=parts.baseline[s], (a, c) => {
      a + c[s]
    })
    assert_true(@num.within(one[s], sum, 1.0e-12))
  }
  let raised = try {
    let _ = @post.fitted([FixedArray::make(2, 0.0)], National(split.whole))
    false
  } catch {
    @model.ThetaLength(..) => true
    _ => false
  }
  assert_true(raised)
}

///|
test "fit_metrics takes MAPE from a single period with a KPI" {
  let got = @post.fit_metrics([0.0, 4.0, 0.0], [1.0, 3.0, 0.0])
  assert_eq(got.mape, 0.25)
  assert_eq(got.mape_excluded, 2)
}

///|
test "fit_metrics measures the spread around the mean of a KPI far from 0" {
  // A fit at the mean explains nothing: R² is 0, as in exact arithmetic.
  // The spread as a difference of squares would leave 1.7e-8 instead.
  let level = 1.0e8
  let got = @post.fit_metrics([level + 0.1, level - 0.3, level + 0.2], [
    level, level, level,
  ])
  assert_true(@num.within(got.r2, 0.0, 1.0e-12))
}
