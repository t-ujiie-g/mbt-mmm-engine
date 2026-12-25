///|
test "data_flags: the data level follows the points per effect" {
  let series = (t : Int32) => {
    [FixedArray::makei(t, s => (s % 3 + 1).to_double())]
  }
  // T / (C + K): 4 / 1 is low, 5 / 1 medium, 15 / 1 high.
  assert_eq(inputs(series(4), 0).data_level, Low)
  assert_eq(inputs(series(5), 0).data_level, Medium)
  assert_eq(inputs(series(14), 0).data_level, Medium)
  assert_eq(inputs(series(15), 0).data_level, High)
  assert_eq(inputs(series(30), 1).points_per_effect, 15.0)
}

///|
test "data_flags: active periods, variation and the most correlated partner" {
  let t = 20
  let x = FixedArray::makei(t, s => {
    if s < 7 {
      (s + 1).to_double()
    } else {
      0.0
    }
  })
  let steady = FixedArray::makei(t, s => 10.0 + (s % 2).to_double())
  let twin = FixedArray::makei(t, s => 2.0 * x[s] + 1.0)
  let got = inputs([x, steady, twin], 2)
  assert_eq(got.channels[0].active_periods, 7)
  assert_eq(got.channels[0].flags, [FewActivePeriods, Collinear])
  assert_eq(got.channels[0].max_correlation_with, 2)
  assert_true(@num.within(got.channels[0].max_correlation, 1.0, 1.0e-12))
  assert_eq(got.channels[1].flags, [LowVariation])
  assert_eq(got.channels[2].flags, [Collinear])
  assert_eq(got.channels[2].max_correlation_with, 0)
}

///|
test "data_flags: a constant variable raises no flag from NaN and has no partner" {
  let constant = FixedArray::make(12, 0.0)
  let moving = FixedArray::makei(12, s => (s + 1).to_double())
  let got = inputs([constant, moving], 0)
  let zero = got.channels[0]
  assert_true(zero.variation.is_nan())
  assert_eq(zero.max_correlation_with, -1)
  assert_eq(zero.max_correlation, 0.0)
  assert_eq(zero.flags, [FewActivePeriods])
  assert_eq(got.channels[1].max_correlation_with, -1)
}

///|
test "data_flags: exactly 8 active periods and a variation of exactly 0.2 raise no flag" {
  // Mean 5, standard deviation 1.
  let x = FixedArray::makei(8, s => if s % 2 == 0 { 4.0 } else { 6.0 })
  let got = inputs([x], 0).channels[0]
  assert_eq(got.active_periods, 8)
  assert_eq(got.variation, 0.2)
  assert_eq(got.flags, [])
}

///|
test "data_flags: a correlation of exactly 0.8 is not collinear" {
  let got = inputs([[1.0, -1.0, 0.0, 0.0], [28.0, -28.0, 21.0, -21.0]], 0)
  assert_eq(got.channels[0].max_correlation, 0.8)
  assert_eq(got.channels[0].max_correlation_with, 1)
  assert_eq(got.channels[0].flags, [FewActivePeriods])
}

///|
test "data_flags clips a correlation rounded past 1 or -1" {
  // Unclipped these are 1.0000000000000002 and -1.0000000000000002.
  let rising = inputs(
    [[3.0, 9.0, 4.0, 1.0], [3.4000000000000004, 10.0, 4.5, 1.2000000000000002]],
    0,
  )
  assert_eq(rising.channels[0].max_correlation, 1.0)
  let x : FixedArray[Double] = [9.0, 3.0, 5.0, 5.0, 8.0]
  let falling = inputs([x, FixedArray::makei(5, s => -0.3 * x[s] + 0.1)], 0)
  assert_eq(falling.channels[0].max_correlation, 1.0)
}

///|
test "data_flags: the first of equally correlated channels is the partner, and an uncorrelated one none" {
  let x : FixedArray[Double] = [1.0, 2.0, 1.0, 2.0]
  let twin = FixedArray::makei(4, s => 2.0 * x[s] + 1.0)
  let tied = inputs([x, twin, twin.copy()], 0)
  assert_eq(tied.channels[0].max_correlation_with, 1)
  // Centred, [1, 1, 2, 2] is orthogonal to x: their correlation is 0.
  let apart = inputs([x, [1.0, 1.0, 2.0, 2.0]], 0)
  assert_eq(apart.channels[0].max_correlation, 0.0)
  assert_eq(apart.channels[0].max_correlation_with, -1)
}

///|
test "data_flags of no channel is the low data level with nothing per effect" {
  let got = inputs([], 2)
  assert_eq(got.points_per_effect, 0.0)
  assert_eq(got.data_level, Low)
  assert_eq(got.channels.length(), 0)
}

///|
/// `data_flags` with a constant KPI over a year of one period: no calendar
/// share, and the series are long enough to be checked.
fn inputs(
  variable : Array[FixedArray[Double]],
  n_base : Int32,
) -> @reliability.DataFlags {
  let t = if variable.length() > 0 { variable[0].length() } else { 0 }
  @reliability.data_flags(variable, n_base, FixedArray::make(t, 1.0), 1.0)
}

///|
test "calendar_share: 1 for a year repeated exactly, 0 with one bin, NaN when it cannot be read" {
  let year = FixedArray::makei(12, m => (m * m % 7).to_double())
  let three = FixedArray::makei(36, t => year[t % 12])
  assert_true(
    @num.within(@reliability.calendar_share(three, 12.9), 1.0, 1.0e-12),
  )
  let x : FixedArray[Double] = [3.0, 1.0, 4.0, 1.0, 5.0]
  assert_true(@num.within(@reliability.calendar_share(x, 1.5), 0.0, 1.0e-15))
  assert_true(
    @reliability.calendar_share(FixedArray::makei(23, t => t.to_double()), 12.0).is_nan(),
  )
  assert_true(
    @reliability.calendar_share(FixedArray::make(24, 2.0), 12.0).is_nan(),
  )
  assert_true(@reliability.calendar_share(x, 0.5).is_nan())
  // Exactly two years is enough.
  assert_true(
    @num.within(
      @reliability.calendar_share([1.0, 2.0, 3.0, 1.5, 2.5, 2.0], 3.0),
      0.5,
      1.0e-15,
    ),
  )
}

///|
test "calendar_share: by its definition on two years and a half of months" {
  let x = FixedArray::makei(30, t => {
    ((t * 7 + 3) % 11).to_double() + (t % 12).to_double()
  })
  let p = 12
  let profile = FixedArray::makei(p, b => {
    let members = (0).until(30).filter(t => t % p == b).map(t => x[t]).collect()
    members.fold(init=0.0, (a, v) => a + v) / members.length().to_double()
  })
  let m = @num.sum(x) / 30.0
  let mut ssr = 0.0
  let mut sst = 0.0
  for t in 0..<30 {
    ssr += (x[t] - profile[t % p]) * (x[t] - profile[t % p])
    sst += (x[t] - m) * (x[t] - m)
  }
  let want = 1.0 - ssr / 18.0 / (sst / 29.0)
  assert_true(@num.within(@reliability.calendar_share(x, 12.0), want, 1.0e-12))
}

///|
test "data_flags: a channel's calendar share overlaps only under a KPI with a season, and under two years every channel is season_unchecked" {
  let peaks = FixedArray::makei(36, t => if t % 12 < 2 { 1.0 } else { 0.0 })
  let seasonal = FixedArray::makei(36, t => {
    1.0 + 3.0 * peaks[t] + 0.01 * (t % 5).to_double()
  })
  let flat = FixedArray::makei(36, t => 1.0 + (t * 7 % 5).to_double())
  let kpi = FixedArray::makei(36, t => {
    10.0 + 5.0 * peaks[t] + 0.1 * (t % 3).to_double()
  })
  let with_season = @reliability.data_flags([seasonal, flat], 0, kpi, 12.0)
  assert_true(with_season.kpi_calendar_share >= @reliability.KPI_SEASON_SHARE)
  assert_true(
    with_season.channels[0].calendar_share >= @reliability.CHANNEL_SEASON_SHARE,
  )
  assert_eq(with_season.channels[0].flags, [SeasonalOverlap])
  assert_eq(with_season.channels[1].flags, [])
  let quiet = @reliability.data_flags([seasonal, flat], 0, flat, 12.0)
  assert_true(quiet.kpi_calendar_share < @reliability.KPI_SEASON_SHARE)
  assert_eq(quiet.channels[0].flags, [])
  let short = @reliability.data_flags(
    [
      FixedArray::makei(23, t => seasonal[t]),
      FixedArray::makei(23, t => flat[t]),
    ],
    0,
    FixedArray::makei(23, t => kpi[t]),
    12.0,
  )
  assert_true(short.kpi_calendar_share.is_nan())
  assert_eq(short.channels.map(ch => ch.flags), [
    [SeasonUnchecked],
    [SeasonUnchecked],
  ])
}

///|
test "season_correlation: across the whole years alone, NaN when it cannot be read" {
  let year : FixedArray[Double] = [0.0, 1.0, 3.0, 1.0]
  let season = FixedArray::makei(8, t => year[t % 4])
  let of = (x, kpi) => @reliability.season_correlation(x, kpi, 4.9)
  assert_true(@num.within(of(season, season), 1.0, 1.0e-12))
  assert_true(@num.within(of(season, season.map(v => 2.0 - v)), -1.0, 1.0e-12))
  // The periods after the last whole year are left out.
  let longer = FixedArray::makei(11, t => if t < 8 { season[t] } else { 99.0 })
  assert_eq(of(longer, longer), of(season, season))
  // x follows the KPI of the same year and nothing across years: [0, 1, 3, 1] and
  // [1, 0, 1, 3] centred have the product -0.25 and the squares 4.75.
  let other = FixedArray::makei(8, t => {
    if t < 4 {
      year[t]
    } else {
      year[(t + 3) % 4]
    }
  })
  assert_true(@num.within(of(other, other), -0.25 / 4.75, 1.0e-12))
  // A year without spend counts as 0, so one of the two pairs is left.
  let once = FixedArray::makei(8, t => if t < 4 { year[t] } else { 0.0 })
  assert_true(@num.within(of(once, season), 0.5, 1.0e-12))
  let flat = FixedArray::make(8, 19.99)
  assert_true(of(flat, season).is_nan())
  assert_true(of(season, flat).is_nan())
  let short = FixedArray::makei(7, t => season[t])
  assert_true(of(short, short).is_nan())
  assert_true(@reliability.season_correlation(season, season, 0.5).is_nan())
}

///|
test "season_overlaps: by the calendar shares of both, or by the season correlation alone" {
  let kpi = FixedArray::makei(24, t => {
    10.0 + (t % 12 - 6).abs().to_double() + 0.1 * (t % 5).to_double()
  })
  // Every other month, which the KPI does not follow.
  let flights = FixedArray::makei(24, t => {
    if t % 2 == 0 {
      5.0
    } else {
      0.1 * (t % 5).to_double()
    }
  })
  // The KPI's season under noise as large.
  let noisy = FixedArray::makei(24, t => {
    (t % 12 - 6).abs().to_double() + (t * 5 % 7).to_double()
  })
  let got = @reliability.season_overlaps(kpi, [flights, noisy], 12.0)
  assert_true(got[0].calendar_share >= @reliability.CHANNEL_SEASON_SHARE)
  assert_true(got[0].correlation < @reliability.SEASON_CORRELATION)
  assert_true(got[0].overlaps)
  assert_true(got[1].calendar_share < @reliability.CHANNEL_SEASON_SHARE)
  assert_true(got[1].correlation >= @reliability.SEASON_CORRELATION)
  assert_true(got[1].overlaps)
  // Under a KPI without a season the flights alone raise nothing.
  let flat = FixedArray::makei(24, t => (t * 5 % 7).to_double())
  assert_true(
    @reliability.calendar_share(flat, 12.0) < @reliability.KPI_SEASON_SHARE,
  )
  let quiet = @reliability.season_overlaps(flat, [flights], 12.0)
  assert_true(!quiet[0].overlaps)
}

///|
test "data_flags: exactly two years is checked, and a KPI's calendar share of exactly 0.4 overlaps" {
  // 1 - (SSR / 3) / (SST / 5) is exactly 0.4 for this series with 3 periods a year.
  let kpi : FixedArray[Double] = [3.0, 5.0, 4.0, 1.0, 7.0, 0.0]
  assert_eq(
    @reliability.calendar_share(kpi, 3.0),
    @reliability.KPI_SEASON_SHARE,
  )
  // The same every year, against the KPI's season.
  let x : FixedArray[Double] = [2.0, 0.0, 2.0, 2.0, 0.0, 2.0]
  let flags = @reliability.data_flags([x], 0, kpi, 3.0)
  assert_true(
    flags.channels[0].season_correlation < @reliability.SEASON_CORRELATION,
  )
  assert_true(flags.channels[0].flags.contains(SeasonalOverlap))
  assert_true(!flags.channels[0].flags.contains(SeasonUnchecked))
  let five = FixedArray::makei(5, t => kpi[t])
  let short = @reliability.data_flags([five], 0, five, 3.0)
  assert_true(short.channels[0].flags.contains(SeasonUnchecked))
}

///|
test "season_overlaps: a season correlation of exactly 0.4, or a channel share of exactly 0.6, overlaps" {
  // The pairs of years correlate by 0.8 and, the second year being constant, 0.
  let by_correlation = @reliability.season_overlaps(
      [-28.0, 28.0, -21.0, 21.0, 28.0, -28.0, 21.0, -21.0],
      [[1.0, -1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]],
      4.0,
    )[0]
  assert_eq(by_correlation.correlation, @reliability.SEASON_CORRELATION)
  assert_true(by_correlation.calendar_share < @reliability.CHANNEL_SEASON_SHARE)
  assert_true(by_correlation.overlaps)
  let by_share = @reliability.season_overlaps(
      [3.0, 5.0, 4.0, 1.0, 7.0, 0.0],
      [[0.0, 2.0, 3.0, 0.0, 2.0, 7.0]],
      3.0,
    )[0]
  assert_eq(by_share.calendar_share, @reliability.CHANNEL_SEASON_SHARE)
  assert_true(by_share.correlation < @reliability.SEASON_CORRELATION)
  assert_true(by_share.overlaps)
}

///|
test "a series of one decimal neither correlates nor repeats with the calendar" {
  let price = FixedArray::make(104, 19.99)
  let moving = FixedArray::makei(104, t => (t * t).to_double())
  assert_true(@reliability.calendar_share(price, 52.0).is_nan())
  assert_true(@reliability.control_correlations(moving, [price])[0].is_nan())
  let got = @reliability.data_flags([price, moving], 3, moving, 52.0)
  assert_eq(got.channels.map(c => c.max_correlation_with), [-1, -1])
  let pairs = @reliability.trade_offs([price, moving], [0, 0])
  assert_eq(pairs.map(pair => pair.partner), [-1, -1])
}
