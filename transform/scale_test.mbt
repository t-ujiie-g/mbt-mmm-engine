///|
test "scales of weekly_3ch match transforms.json within 1e-12" {
  let expected = golden().scale
  let dataset = @testdata.Dataset::parse(@testdata.weekly_3ch_fixture)
  assert_eq(dataset.name, expected.dataset)
  let (_, kpi_mean, kpi_std) = @transform.scale_kpi(dataset.kpi)
  assert_true(@num.within(kpi_mean, expected.kpi_mean, 1.0e-12))
  assert_true(@num.within(kpi_std, expected.kpi_std, 1.0e-12))
  assert_eq(dataset.spend.length(), expected.media_medians.length())
  for c, series in dataset.spend {
    let (_, median) = @transform.scale_media(series)
    assert_true(@num.within(median, expected.media_medians[c], 1.0e-12))
  }
}

///|
test "scale_kpi centres on the mean and divides by the population sd" {
  let (scaled, mean, std) = @transform.scale_kpi([
    2.0, 4.0, 4.0, 4.0, 5.0, 5.0, 7.0, 9.0,
  ])
  assert_eq(mean, 5.0)
  assert_eq(std, 2.0)
  assert_eq(scaled, [-1.5, -0.5, -0.5, -0.5, 0.0, 0.0, 1.0, 2.0])
}

///|
test "scale_kpi refuses a constant KPI" {
  let constant = Ok(@transform.scale_kpi([3.0, 3.0, 3.0])) catch { e => Err(e) }
  assert_true(constant is Err(ConstantKpi))
  let price = Ok(@transform.scale_kpi(FixedArray::make(104, 19.99))) catch {
    e => Err(e)
  }
  assert_true(price is Err(ConstantKpi))
}

///|
test "scale_media divides by the median of the non-zero values" {
  let (odd, odd_median) = @transform.scale_media([0.0, 8.0, 2.0, 0.0, 4.0])
  assert_eq(odd_median, 4.0)
  assert_eq(odd, [0.0, 2.0, 0.5, 0.0, 1.0])
  let (_, even_median) = @transform.scale_media([6.0, 0.0, 2.0, 4.0, 10.0])
  assert_eq(even_median, 5.0)
}

///|
test "scale_media takes a channel whose only spend is in the first period" {
  assert_eq(@transform.scale_media([2.0, 0.0]), ([1.0, 0.0], 2.0))
  assert_eq(
    @transform.scale_media([0.0, 3.0, 0.0], history=1),
    ([0.0, 1.0, 0.0], 3.0),
  )
}

///|
test "scale_media refuses a channel without spend" {
  let empty = Ok(@transform.scale_media([0.0, 0.0])) catch { e => Err(e) }
  assert_true(empty is Err(NoSpend))
}

///|
test "scale_media counts the history in the median, but not as spend of the periods" {
  // Two rows of one value before the periods and two in them.
  let (scaled, median) = @transform.scale_media(
    [8.0, 0.0, 0.0, 2.0, 0.0, 4.0],
    history=1,
    rows=2,
  )
  assert_eq(median, 4.0)
  assert_eq(scaled, [2.0, 0.0, 0.0, 0.5, 0.0, 1.0])
  let early = Ok(
    @transform.scale_media([8.0, 0.0, 0.0, 2.0, 0.0, 0.0], history=1, rows=2),
  ) catch {
    e => Err(e)
  }
  assert_true(early is Err(NoSpend))
}

///|
test "standardize centres and scales, and turns a constant column into zeros" {
  assert_eq(@transform.standardize([2.0, 6.0]), [-1.0, 1.0])
  assert_eq(@transform.standardize([4.0, 4.0, 4.0]), [0.0, 0.0, 0.0])
  let price = FixedArray::make(104, 19.99)
  assert_eq(@transform.standardize(price), FixedArray::make(104, 0.0))
  assert_eq(@transform.standardize_like([17.99], price), [0.0])
}

///|
test "standardize_like scales values with the statistics of a history" {
  assert_eq(@transform.standardize_like([4.0, 0.0, 8.0], [2.0, 6.0]), [
    0.0, -2.0, 2.0,
  ])
  assert_eq(@transform.standardize_like([1.0, 9.0], [4.0, 4.0]), [0.0, 0.0])
  let xs : FixedArray[Double] = [1.0, 2.5, 7.0]
  assert_eq(@transform.standardize_like(xs, xs), @transform.standardize(xs))
}
