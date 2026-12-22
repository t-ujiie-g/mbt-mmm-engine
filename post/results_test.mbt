///|
test "results match results.json within 1e-10, NaN where it has null" {
  for case_ in results_cases() {
    let (data, expected) = case_
    let got = @post.results(
      expected.draws,
      National(data),
      expected.multipliers,
    )
    let first = national_draw(expected.draws[0], data)
    let t = data.n_times()
    let c = data.n_channels()
    assert_eq(got.baseline.length(), t)
    assert_eq(got.contributions.length(), c)
    assert_eq(got.channels.length(), c)
    assert_true(
      summary_close(
        got.baseline_share,
        expected.baseline_share,
        v => v,
        1.0e-10,
      ),
    )
    for s in 0..<t {
      assert_true(
        summary_close(
          got.baseline[s],
          expected.baseline,
          v => item(v, s),
          1.0e-10,
        ),
      )
    }
    for i in 0..<c {
      assert_eq(got.contributions[i].length(), t)
      for s in 0..<t {
        assert_true(
          summary_close(
            got.contributions[i][s],
            expected.contributions,
            v => item(item(v, s), i),
            1.0e-10,
          ),
        )
      }
      let channel = got.channels[i]
      let at = v => item(v, i)
      assert_true(
        summary_close(channel.contribution, expected.contribution, at, 1.0e-10),
      )
      assert_true(summary_close(channel.roi, expected.roi, at, 1.0e-10))
      assert_true(summary_close(channel.share, expected.share, at, 1.0e-10))
      assert_true(
        summary_close(channel.marginal_roi, expected.marginal_roi, at, 1.0e-10),
      )
      assert_eq(channel.response_curve.length(), expected.multipliers.length())
      for k, summary in channel.response_curve {
        assert_true(
          summary_close(
            summary,
            expected.response_curves,
            v => item(item(v, i), k),
            1.0e-10,
          ),
        )
      }
      assert_true(
        close(
          first.marginal_roi(i),
          number(expected.marginal_roi_first[i]),
          1.0e-10,
        ),
      )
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
    ThetaLength(..) => true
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
test "the baseline share is the baseline over baseline and contributions" {
  assert_eq(@post.baseline_share([3.0, 1.0], [1.0, 3.0]), 0.5)
  assert_eq(@post.baseline_share([-1.0, 0.0], [2.0]), -1.0)
  assert_eq(@post.baseline_share([2.0], []), 1.0)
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
