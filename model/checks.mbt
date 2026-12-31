///|
/// A series handed to the model: the KPI, or the spend, variable, frequency
/// or base column with this index.
pub(all) enum Series {
  Kpi
  Spend(Int32)
  Media(Int32)
  Frequency(Int32)
  Base(Int32)
}

///|
/// Inputs no model can be built from (MODEL.md "Input errors"). `CoefSd` is for
/// prior widths that are not one positive number per baseline column, `Recorded`
/// for flags not one per period, that leave no period, or given for several geos.
pub suberror DataError {
  SeriesLength(Series)
  NotFinite(Series)
  Negative(Series)
  MaxLag(Int32)
  History(Int32)
  KpiValue
  FrequencyWithoutReach(channel~ : Int32)
  ShareOfNoKpi(channel~ : Int32)
  SeasonPrior
  CoefSd
  GroupRho
  Group
  Recorded
}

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
/// One entry of `channels` and one series of spend per variable in `media`.
fn check_channel_counts(
  channels : Array[Channel],
  media~ : Int32,
  spend~ : Int32,
) -> Unit raise ChannelError {
  if channels.length() != media {
    raise ChannelCount(expected=media, got=channels.length())
  }
  if spend != media {
    raise ChannelCount(expected=media, got=spend)
  }
}

///|
/// The baseline columns, each finite and as long as the periods.
fn check_base(
  base : Array[FixedArray[Double]],
  n_times : Int32,
) -> Unit raise DataError {
  for k, column in base {
    check_series(column, Base(k), n_times, negative=true)
  }
}

///|
/// One positive, finite population per geo.
fn check_population(
  population : FixedArray[Double],
  n_geos : Int32,
) -> Unit raise GeoError {
  if population.length() != n_geos {
    raise Population
  }
  for pop in population {
    if !(pop.is_finite() && pop > 0.0) {
      raise Population
    }
  }
}

///|
/// What a national model refuses before anything is computed.
fn check_inputs(inputs : ModelInputs, settings : Settings) -> Unit raise {
  let { kpi, recorded, spend, media, frequency, history, base, } = inputs
  let n = kpi.length()
  if n == 0 {
    raise SeriesLength(Kpi)
  }
  guard recorded.length() == n else { raise Recorded }
  let known = @num.select(kpi, recorded)
  guard !known.is_empty() else { raise Recorded }
  check_series(known, Kpi, known.length(), negative=true)
  for i, series in spend {
    check_series(series, Spend(i), n, negative=false)
  }
  for i, series in media {
    check_series(series, Media(i), history + n, negative=false)
  }
  check_base(base, n)
  check_settings(settings, n_times=n, n_base=base.length())
  check_channels(settings.channels, media, frequency)
}

///|
/// The settings and the priors of the baseline and of the groups, for
/// `n_times` periods and `n_base` baseline columns.
fn check_settings(
  settings : Settings,
  n_times~ : Int32,
  n_base~ : Int32,
) -> Unit raise DataError {
  let { channels, max_lag, kpi_value, coef_sd, group, group_rho, } = settings
  if max_lag < 0 || max_lag > n_times {
    raise MaxLag(max_lag)
  }
  if !(kpi_value.is_finite() && kpi_value > 0.0) {
    raise KpiValue
  }
  if coef_sd.length() > 0 {
    if coef_sd.length() != n_base {
      raise CoefSd
    }
    for sd in coef_sd {
      if !(sd.is_finite() && sd > 0.0 && (1.0 / (sd * sd)).is_finite()) {
        raise CoefSd
      }
    }
  }
  if !(group_rho >= 0.0 && group_rho < 1.0) {
    raise GroupRho
  }
  if group.length() > 0 {
    if group.length() != channels.length() {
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
/// What the effects of the channels need of the totals: a finite spend, above 0
/// for an ROI, and a KPI total above 0 for a share.
fn check_effects(spec : ModelSpec) -> Unit raise {
  for i in 0..<spec.n_channels() {
    if !spec.spend_total[i].is_finite() {
      raise NotFinite(Spend(i))
    }
    if !spec.is_share[i] && spec.spend_total[i] <= 0.0 {
      raise RoiWithoutSpend(channel=i)
    }
    if spec.is_share[i] && spec.kpi_total <= 0.0 {
      raise ShareOfNoKpi(channel=i)
    }
  }
}
