///|
/// What the inputs say about one channel: `variation` is its coefficient of variation, and
/// `max_correlation` its strongest absolute correlation with another channel's variable,
/// `max_correlation_with` that channel (-1 when there is none or every correlation is NaN).
pub struct ChannelData {
  flags : Array[Flag]
  points_per_effect : Double
  data_level : Level
  active_periods : Int32
  variation : Double
  max_correlation : Double
  max_correlation_with : Int32
  calendar_share : Double
  season_correlation : Double
}

///|
/// What the inputs say: the data points per effect and the data level they give, those of the
/// channel that has the most, the calendar share of the KPI, and each channel.
pub struct DataFlags {
  points_per_effect : Double
  data_level : Level
  kpi_calendar_share : Double
  channels : Array[ChannelData]
}

///|
/// The whole number of periods in a year, `floor(periods_per_year)`.
fn periods_in_year(periods_per_year : Double) -> Int32 {
  periods_per_year.floor().to_int()
}

///|
/// How much of `x` repeats with the calendar, net of what noise gives (MODEL.md "Reliability
/// labels"): `1 - (SSR / (T - P)) / (SST / (T - 1))` over bins `t mod P`, sums from the first
/// period. NaN below two years of data (`T < 2P`) or for a constant series.
pub fn calendar_share(
  x : FixedArray[Double],
  periods_per_year : Double,
) -> Double {
  let t = x.length()
  let p = periods_in_year(periods_per_year)
  guard p >= 1 && t >= 2 * p else { return @double.not_a_number }
  let profile = FixedArray::makei(p, b => {
    let mut total = 0.0
    let mut count = 0
    for i = b; i < t; i = i + p {
      total += x[i]
      count += 1
    }
    total / count.to_double()
  })
  let m = @num.mean(x)
  let mut ssr = 0.0
  let mut sst = 0.0
  for i, value in x {
    let d = value - profile[i % p]
    ssr += d * d
    let e = value - m
    sst += e * e
  }
  guard sst > 0.0 && !@num.is_constant(x) else { return @double.not_a_number }
  1.0 - ssr / (t - p).to_double() / (sst / (t - 1).to_double())
}

///|
/// How far `x` follows the season of `kpi`, of the same length (MODEL.md
/// "Reliability labels"): the mean correlation of `x` in one whole year with
/// `kpi` in another, over the ordered pairs of different years. NaN below two
/// years of data or when either series is constant.
pub fn season_correlation(
  x : FixedArray[Double],
  kpi : FixedArray[Double],
  periods_per_year : Double,
) -> Double {
  let t = x.length()
  let p = periods_in_year(periods_per_year)
  guard p >= 1 && t >= 2 * p && !@num.is_constant(x) && !@num.is_constant(kpi) else {
    return @double.not_a_number
  }
  let years = t / p
  let year_of = (series : FixedArray[Double], year : Int32) => {
    FixedArray::makei(p, i => series[year * p + i])
  }
  let kpi_years = Array::makei(years, b => year_of(kpi, b))
  let mut total = 0.0
  for a in 0..<years {
    let x_year = year_of(x, a)
    for b in 0..<years {
      if a != b {
        let r = correlation(x_year, kpi_years[b])
        // A year without variation tells nothing.
        total += if r.is_nan() { 0.0 } else { r }
      }
    }
  }
  total / (years.to_double() * (years - 1).to_double())
}

///|
/// How a channel's variable shares the season of the KPI: its `calendar_share`, its
/// `season_correlation`, and whether they raise `seasonal_overlap`.
pub struct SeasonOverlap {
  calendar_share : Double
  correlation : Double
  overlaps : Bool
}

///|
/// The `SeasonOverlap` of each of `variables` with `kpi` (MODEL.md
/// "Reliability labels"). A comparison with NaN raises nothing.
pub fn season_overlaps(
  kpi : FixedArray[Double],
  variables : Array[FixedArray[Double]],
  periods_per_year : Double,
) -> Array[SeasonOverlap] {
  let kpi_share = calendar_share(kpi, periods_per_year)
  variables.map(x => {
    let share = calendar_share(x, periods_per_year)
    let r = season_correlation(x, kpi, periods_per_year)
    let same_calendar = share >= CHANNEL_SEASON_SHARE &&
      kpi_share >= KPI_SEASON_SHARE
    {
      calendar_share: share,
      correlation: r,
      overlaps: same_calendar || r >= SEASON_CORRELATION,
    }
  })
}

///|
/// The correlation of every pair of the series, as NumPy's `corrcoef` computes it: the covariance
/// (over `n - 1`) divided by one standard deviation and then the other, clipped to [-1, 1]. NaN
/// where a series is constant.
fn correlations(
  series : Array[FixedArray[Double]],
) -> Array[FixedArray[Double]] {
  let c = series.length()
  let centred = series.map(x => {
    let m = @num.mean(x)
    FixedArray::makei(x.length(), s => x[s] - m)
  })
  let n = if c > 0 { series[0].length() } else { 0 }
  let cov = Array::makei(c, i => {
    FixedArray::makei(c, j => {
      @num.dot(centred[i], centred[j]) / (n - 1).to_double()
    })
  })
  let sd = FixedArray::makei(c, i => {
    if @num.is_constant(series[i]) {
      @double.not_a_number
    } else {
      cov[i][i].sqrt()
    }
  })
  Array::makei(c, i => {
    FixedArray::makei(c, j => @num.clamp(cov[i][j] / sd[i] / sd[j], -1.0, 1.0))
  })
}

///|
/// The data level the data points per effect give.
fn level_of_points(points : Double) -> Level {
  if points < RATIO_LOW {
    Low
  } else if points < RATIO_HIGH {
    Medium
  } else {
    High
  }
}

///|
/// The flags that depend on the inputs alone (MODEL.md "Reliability labels"): `variable` is each
/// channel's variable as the data has it, `n_base` the baseline's columns, `kpi` and
/// `periods_per_year` the calendar. A comparison with NaN raises no flag.
pub fn data_flags(
  variable : Array[FixedArray[Double]],
  n_base : Int32,
  kpi : FixedArray[Double],
  periods_per_year : Double,
) -> DataFlags {
  let c = variable.length()
  let t = if c > 0 { variable[0].length() } else { 0 }
  let kpi_share = calendar_share(kpi, periods_per_year)
  let unchecked = t < 2 * periods_in_year(periods_per_year)
  let ratio = t.to_double() / (c + n_base).to_double()
  let corr = correlations(variable)
  let seasons = season_overlaps(kpi, variable, periods_per_year)
  let channels = Array::makei(c, i => {
    channel_data(variable[i], i, corr[i], ratio, seasons[i], unchecked)
  })
  {
    points_per_effect: ratio,
    data_level: level_of_points(ratio),
    kpi_calendar_share: kpi_share,
    channels,
  }
}

///|
/// The `ChannelData` of channel `i`, whose variable is `x` and correlations `corr`.
fn channel_data(
  x : FixedArray[Double],
  i : Int32,
  corr : FixedArray[Double],
  points_per_effect : Double,
  season : SeasonOverlap,
  unchecked : Bool,
) -> ChannelData {
  let mut active = 0
  for value in x {
    if value > 0.0 {
      active += 1
    }
  }
  let m = @num.mean(x)
  let mut squares = 0.0
  for value in x {
    let d = value - m
    squares += d * d
  }
  let variation = (squares / x.length().to_double()).sqrt() / m
  let mut partner = -1
  let mut strongest = 0.0
  for j in 0..<corr.length() {
    let r = corr[j].abs()
    if j != i && r > strongest {
      strongest = r
      partner = j
    }
  }
  let flags : Array[Flag] = []
  if active < MIN_ACTIVE_PERIODS {
    flags.push(FewActivePeriods)
  }
  if variation < MIN_VARIATION {
    flags.push(LowVariation)
  }
  if strongest > MAX_CORRELATION {
    flags.push(Collinear)
  }
  if season.overlaps {
    flags.push(SeasonalOverlap)
  }
  if unchecked {
    flags.push(SeasonUnchecked)
  }
  {
    flags,
    points_per_effect,
    data_level: level_of_points(points_per_effect),
    active_periods: active,
    variation,
    max_correlation: strongest,
    max_correlation_with: partner,
    calendar_share: season.calendar_share,
    season_correlation: season.correlation,
  }
}
