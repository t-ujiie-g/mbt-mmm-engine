///|
/// A national model: `spec` and its scaled series, one per channel or baseline
/// column. `media` and `frequency` start `spec.history` periods before the KPI;
/// `frequency` is empty but for reach and frequency, and `y` 0 in a period without a record.
pub struct ModelData {
  spec : ModelSpec
  y : FixedArray[Double]
  recorded : FixedArray[Bool]
  priv n_recorded : Int32
  media : Array[FixedArray[Double]]
  base : Array[FixedArray[Double]]
  frequency : Array[FixedArray[Double]]
  log_frequency : Array[FixedArray[Double]]
}

///|
/// The series of `build_channel_model_data`; `media` and `frequency` start
/// `history` periods before the KPI, and `recorded` says which periods have one.
priv struct ModelInputs {
  kpi : FixedArray[Double]
  recorded : FixedArray[Bool]
  spend : Array[FixedArray[Double]]
  media : Array[FixedArray[Double]]
  frequency : Array[FixedArray[Double]]
  history : Int32
  base : Array[FixedArray[Double]]
}

///|
/// What the builders take besides the series: the description of the channels,
/// the settings, and the priors of the baseline and of the groups.
priv struct Settings {
  channels : Array[Channel]
  max_lag : Int32
  kpi_value : Double
  coef_sd : FixedArray[Double]
  group : FixedArray[Int32]
  group_rho : Double
}

///|
/// The number of periods, `T`.
pub fn ModelData::n_times(self : ModelData) -> Int32 {
  self.y.length()
}

///|
/// The number of channels, `C`.
pub fn ModelData::n_channels(self : ModelData) -> Int32 {
  self.spec.n_channels()
}

///|
/// The number of baseline columns, `K`.
pub fn ModelData::n_base(self : ModelData) -> Int32 {
  self.spec.n_base()
}

///|
/// The length of the parameter vector: `3 C + R + K + 1` less the linear channels
/// (MODEL.md "Priors").
pub fn ModelData::n_params(self : ModelData) -> Int32 {
  self.spec.first_sigma() + 1
}

///|
/// The baseline columns in the order of MODEL.md "Baseline", the controls
/// standardized. Raises, before anything is allocated, for more knots or
/// seasonal columns than periods or a day of the week out of range.
pub fn base_design(
  n_times : Int32,
  config : Config,
  controls : Array[FixedArray[Double]],
) -> Array[FixedArray[Double]] raise @transform.BaselineError {
  @transform.check_fourier_order(n_times, config.fourier_order)
  @transform.check_first_weekday(config.first_weekday)
  let base = []
  let knots = @transform.knot_design(n_times, config.n_knots)
  append_columns(base, knots, n_times, config.n_knots)
  let fourier = @transform.fourier_design(
    n_times,
    config.period,
    config.fourier_order,
  )
  append_columns(base, fourier, n_times, 2 * config.fourier_order)
  let weekdays = @transform.weekday_design(n_times, config.first_weekday)
  append_columns(
    base,
    weekdays,
    n_times,
    @transform.weekday_columns(config.first_weekday),
  )
  for control in controls {
    base.push(@transform.standardize(control))
  }
  base
}

///|
/// Appends the columns of a design stored row by row.
fn append_columns(
  columns : Array[FixedArray[Double]],
  design : FixedArray[Double],
  n_rows : Int32,
  n_columns : Int32,
) -> Unit {
  for k in 0..<n_columns {
    columns.push(FixedArray::makei(n_rows, t => design[t * n_columns + k]))
  }
}

///|
/// Scales a model of spend alone: every channel is its spend with an ROI under
/// the default priors. `coef_sd` empty is `COEF_SD` for every column of `base`,
/// `group` empty no groups. Raises as `build_channel_model_data` does.
pub fn build_model_data(
  kpi : FixedArray[Double],
  spend : Array[FixedArray[Double]],
  base : Array[FixedArray[Double]],
  max_lag : Int32,
  coef_sd~ : FixedArray[Double] = [],
  group~ : FixedArray[Int32] = [],
  group_rho~ : Double = 0.0,
  recorded~ : FixedArray[Bool] = [],
) -> ModelData raise {
  build_channel_model_data(
    kpi,
    spend,
    base,
    max_lag,
    Array::makei(spend.length(), _ => Channel::new()),
    media=spend,
    coef_sd~,
    group~,
    group_rho~,
    recorded~,
  )
}

///|
/// Scales a model whose channels are described one by one (MODEL.md "Channels"): `media` is each
/// one's variable, it and `frequency` from `history` periods before the KPI, `recorded` which periods
/// have a KPI (empty for all). Raises `DataError`, `ChannelError` and `ScaleError`.
pub fn build_channel_model_data(
  kpi : FixedArray[Double],
  spend : Array[FixedArray[Double]],
  base : Array[FixedArray[Double]],
  max_lag : Int32,
  channels : Array[Channel],
  media~ : Array[FixedArray[Double]],
  frequency~ : Array[FixedArray[Double]] = [],
  history~ : Int32 = 0,
  kpi_value~ : Double = 1.0,
  coef_sd~ : FixedArray[Double] = [],
  group~ : FixedArray[Int32] = [],
  group_rho~ : Double = 0.0,
  recorded~ : FixedArray[Bool] = [],
) -> ModelData raise {
  check_channel_counts(channels, media=media.length(), spend=spend.length())
  let used = used_history(history, max_lag)
  let inputs : ModelInputs = {
    kpi,
    recorded: if recorded.is_empty() {
      FixedArray::make(kpi.length(), true)
    } else {
      recorded.copy()
    },
    spend,
    media: media.map(x => without_first(x, history - used)),
    frequency: frequency.map(x => without_first(x, history - used)),
    history: used,
    base,
  }
  let settings = { channels, max_lag, kpi_value, coef_sd, group, group_rho, }
  check_inputs(inputs, settings)
  let data = assemble(inputs, settings)
  check_effects(data.spec)
  data
}

///|
/// How many of the `history` periods before the KPI the model reads: the last
/// `max_lag`, as earlier ones cannot reach it (MODEL.md "Media before the KPI").
fn used_history(history : Int32, max_lag : Int32) -> Int32 raise DataError {
  if history < 0 {
    raise History(history)
  }
  if history < max_lag {
    history
  } else if max_lag > 0 {
    max_lag
  } else {
    0
  }
}

///|
/// `series` without its first `n` values; empty when it has no more than those.
fn without_first(series : FixedArray[Double], n : Int32) -> FixedArray[Double] {
  if n == 0 {
    return series
  }
  let kept = series.length() - n
  FixedArray::makei(if kept > 0 { kept } else { 0 }, t => series[n + t])
}

///|
/// `@transform.scale_kpi`, refusing a KPI so large that its spread is not
/// finite.
fn scaled_kpi(
  kpi : FixedArray[Double],
) -> (FixedArray[Double], Double, Double) raise {
  let (y, y_mean, y_std) = @transform.scale_kpi(kpi)
  if !y_std.is_finite() {
    raise NotFinite(Kpi)
  }
  (y, y_mean, y_std)
}

///|
/// `@transform.scale_media` of channel `i`, refusing one whose values are so far
/// apart that the scaled ones are not finite.
fn scale_channel(
  i : Int32,
  series : FixedArray[Double],
  history~ : Int32,
  rows~ : Int32 = 1,
) -> (FixedArray[Double], Double) raise {
  let (scaled, median) = @transform.scale_media(series, history~, rows~)
  if !scaled.iter().all(x => x.is_finite()) {
    raise NotFinite(Media(i))
  }
  (scaled, median)
}

///|
/// The values of the recorded periods in their places among all of them, 0 in the others.
fn in_place(
  values : FixedArray[Double],
  recorded : FixedArray[Bool],
) -> FixedArray[Double] {
  let out = FixedArray::make(recorded.length(), 0.0)
  let mut next = 0
  for t, known in recorded {
    if known {
      out[t] = values[next]
      next += 1
    }
  }
  out
}

///|
/// The national model of inputs that have been checked.
fn assemble(inputs : ModelInputs, settings : Settings) -> ModelData raise {
  let { recorded, spend, history, base, .. } = inputs
  let kpi = @num.select(inputs.kpi, recorded)
  let (scaled, y_mean, y_std) = scaled_kpi(kpi)
  let y = in_place(scaled, recorded)
  let media = []
  let media_median = FixedArray::make(inputs.media.length(), 0.0)
  for i, series in inputs.media {
    let (scaled, median) = scale_channel(i, series, history~)
    media.push(scaled)
    media_median[i] = median
  }
  let scales : Scales = {
    y_mean,
    y_std,
    media_median,
    history,
    spend_total: FixedArray::makei(spend.length(), i => @num.sum(spend[i])),
    kpi_total: y.length().to_double() / kpi.length().to_double() * @num.sum(kpi),
  }
  let spec = describe(scales, settings, n_base=base.length())
  let frequency : Array[FixedArray[Double]] = Array::makei(media.length(), i => {
    if spec.is_rf[i] {
      inputs.frequency[i]
    } else {
      []
    }
  })
  {
    spec,
    y,
    recorded,
    n_recorded: kpi.length(),
    media,
    base,
    frequency,
    log_frequency: frequency.map(f => @transform.log_frequency(f)),
  }
}
