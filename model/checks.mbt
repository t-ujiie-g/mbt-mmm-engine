///|
/// A series as long as `n_times`, of finite numbers that, unless `negative`,
/// are not negative.
fn check_series(
  series : FixedArray[Double],
  which : Series,
  n_times : Int32,
  negative~ : Bool,
) -> Unit raise DataError {
  if series.length() != n_times {
    raise SeriesLength(which)
  }
  for x in series {
    if !x.is_finite() {
      raise NotFinite(which)
    }
    if !negative && x < 0.0 {
      raise Negative(which)
    }
  }
}

///|
/// What is refused before anything is computed.
fn check_inputs(
  kpi : FixedArray[Double],
  spend : Array[FixedArray[Double]],
  base : Array[FixedArray[Double]],
  max_lag : Int32,
  media : Array[FixedArray[Double]],
  history : Int32,
  kpi_value : Double,
  prior : ModelPriors,
) -> Unit raise DataError {
  let n = kpi.length()
  if n == 0 {
    raise SeriesLength(Kpi)
  }
  check_series(kpi, Kpi, n, negative=true)
  for i, series in spend {
    check_series(series, Spend(i), n, negative=false)
  }
  for i, series in media {
    check_series(series, Media(i), history + n, negative=false)
  }
  for k, column in base {
    check_series(column, Base(k), n, negative=true)
  }
  if max_lag < 0 || max_lag > n {
    raise MaxLag(max_lag)
  }
  if !(kpi_value.is_finite() && kpi_value > 0.0) {
    raise KpiValue
  }
  check_prior(prior, base.length(), spend.length())
}

///|
/// The priors of the baseline and of the groups, for `n_base` baseline columns
/// and `n_channels` channels.
fn check_prior(
  prior : ModelPriors,
  n_base : Int32,
  n_channels : Int32,
) -> Unit raise DataError {
  let { coef_sd, group, group_rho, } = prior
  if coef_sd.length() > 0 {
    if coef_sd.length() != n_base {
      raise CoefSd
    }
    for sd in coef_sd {
      if !(sd.is_finite() && sd > 0.0) {
        raise CoefSd
      }
    }
  }
  if !(group_rho >= 0.0 && group_rho < 1.0) {
    raise GroupRho
  }
  if group.length() > 0 {
    if group.length() != n_channels {
      raise Group
    }
    for g in group {
      if g < -1 {
        raise Group
      }
    }
  }
}

///|
/// The frequency of each reach-and-frequency channel, as long as its reach
/// and 0 exactly where it is, and every channel's priors.
fn check_channels(
  channels : Array[Channel],
  media : Array[FixedArray[Double]],
  frequency : Array[FixedArray[Double]],
) -> Unit raise {
  for i, channel in channels {
    if channel.variable is ReachFrequency {
      if i >= frequency.length() {
        raise MissingFrequency(channel=i)
      }
      check_series(
        frequency[i],
        Frequency(i),
        media[i].length(),
        negative=false,
      )
      for t, f in frequency[i] {
        if (f > 0.0) != (media[i][t] > 0.0) {
          raise FrequencyWithoutReach(channel=i)
        }
      }
    }
    if !channel.priors.usable(variable=channel.variable) {
      raise PriorOutOfRange(channel=i)
    }
  }
}

///|
/// What the effects of the channels need of the totals: spend for an ROI, a
/// KPI total above 0 for a share.
fn check_effects(data : ModelData) -> Unit raise {
  for i in 0..<data.n_channels() {
    if !data.is_share[i] && data.spend_total[i] <= 0.0 {
      raise RoiWithoutSpend(channel=i)
    }
    if data.is_share[i] && data.kpi_total <= 0.0 {
      raise ShareOfNoKpi(channel=i)
    }
  }
}
