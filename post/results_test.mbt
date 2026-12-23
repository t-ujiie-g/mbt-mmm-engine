///|
test "results match results.json within 1e-10, NaN where it has null" {
  let golden : Map[String, GoldenResults] = @json.from_json(
    @json.parse(@testdata.results_golden),
  )
  let names = ["weekly_3ch", "weekly_mixed", "weekly_count"]
  for j, case_ in results_cases() {
    let (data, { draws, multipliers, marginal_roi_first, .. }) = case_
    let got = @post.results(draws, National(data), multipliers)
    assert_eq(got.baseline.length(), data.n_times())
    assert_eq(got.channels.length(), data.n_channels())
    check_results(got, golden[names[j]])
    let first = marginal_rois(draws[0], National(data))
    assert_eq(first.length(), marginal_roi_first.length())
    for i, want in marginal_roi_first {
      assert_true(close(first[i], number(want), 1.0e-10))
    }
  }
}

///|
test "results raises on a draw of the wrong length" {
  let (data, expected) = results_cases()[0]
  let short = [expected.draws[0], FixedArray::make(3, 0.0)]
  let raised = try {
    let _ = @post.results(short, National(data), expected.multipliers)
    false
  } catch {
    error => error is @model.ThetaLength(..)
  }
  assert_true(raised)
}

///|
test "results of no draw are NaN, with the shape of the data" {
  let (data, expected) = results_cases()[1]
  let got = @post.results([], National(data), expected.multipliers)
  assert_eq(got.baseline.length(), data.n_times())
  assert_true(got.baseline[0].mean.is_nan())
  assert_true(got.channels[0].roi.q50.is_nan())
  assert_true(got.baseline_share.q50.is_nan())
  assert_eq(got.channels[0].response_curve.length(), 5)
}

///|
test "results give every point of a response curve, the first included" {
  let (data, expected) = results_cases()[1]
  let got = @post.results(expected.draws, National(data), [1.0, 0.0])
  for channel in got.channels {
    // At a multiplier of 1 the curve is the channel's total contribution.
    let at_one = channel.response_curve[0]
    let total = channel.contribution
    assert_true(@num.within(at_one.mean, total.mean, 1.0e-12))
    assert_true(@num.within(at_one.q05, total.q05, 1.0e-12))
    assert_true(@num.within(at_one.q95, total.q95, 1.0e-12))
    assert_eq(channel.response_curve[1].mean, 0.0)
  }
}
