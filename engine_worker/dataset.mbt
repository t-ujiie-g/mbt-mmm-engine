// The dataset the host pushes, series by series, of a national model or of a model of several
// geos (MODEL.md "Channels", "Geography"); `mmm_build` builds its model.

///|
/// The dataset pushed so far: the KPI one row per geo (one row for a national model) and which
/// periods have one (empty for all), `media` and `frequency` from `history` periods before it, and
/// which controls are per capita and which means.
priv struct Inputs {
  kpi : Array[FixedArray[Double]]
  mut recorded : FixedArray[Bool]
  mut population : FixedArray[Double]
  controls : Array[@model.GeoSeries]
  per_capita : Array[Bool]
  mean : Array[Bool]
  channels : Array[@model.Channel]
  input_flags : Array[Array[@reliability.Flag]]
  spend : Array[@model.GeoSeries]
  media : Array[@model.GeoSeries]
  frequency : Array[@model.GeoSeries]
  mut history : Int32
  mut group : FixedArray[Int32]
}

///|
let inputs : Inputs = {
  kpi: [],
  recorded: [],
  population: [],
  controls: [],
  per_capita: [],
  mean: [],
  channels: [],
  input_flags: [],
  spend: [],
  media: [],
  frequency: [],
  history: 0,
  group: [],
}

///|
/// Forgets the dataset, its model, every run on it and the mediators kept.
#export_name("mmm_reset")
pub fn reset() -> Unit {
  forget_dataset()
  kept.clear()
}

///|
/// Forgets the dataset, its model and every run on it, but not the mediators kept.
fn forget_dataset() -> Unit {
  inputs.kpi.clear()
  inputs.recorded = []
  inputs.population = []
  inputs.controls.clear()
  inputs.per_capita.clear()
  inputs.mean.clear()
  inputs.channels.clear()
  inputs.input_flags.clear()
  inputs.spend.clear()
  inputs.media.clear()
  inputs.frequency.clear()
  inputs.history = 0
  inputs.group = []
  forget_model()
}

///|
/// Takes the input, `n_geos` rows of `T` f64s, as the KPI of each geo and starts a new dataset,
/// beside the mediators kept; 1 geo is a national model. Returns `T`, or `ERROR_INPUT` for an input
/// that is not such rows or more than `MAX_GEOS` geos.
#export_name("mmm_set_kpi")
pub fn set_kpi(n_geos : Int32) -> Int32 {
  forget_dataset()
  let values = @wasmio.input_f64s()
  guard n_geos >= 1 &&
    n_geos <= @model.MAX_GEOS &&
    values.length() > 0 &&
    values.length() % n_geos == 0 else {
    return ERROR_INPUT
  }
  let t = values.length() / n_geos
  for g in 0..<n_geos {
    inputs.kpi.push(FixedArray::makei(t, s => values[g * t + s]))
  }
  t
}

///|
/// Takes the input, 1 for each period with a record of the KPI and 0 for each without, which
/// `mmm_build` checks. Returns their number, or `ERROR_INPUT` for nothing or another number.
#export_name("mmm_set_recorded")
pub fn set_recorded() -> Int32 {
  guard input_flags_of_periods() is Some(recorded) else { return ERROR_INPUT }
  forget_model()
  inputs.recorded = recorded
  recorded.length()
}

///|
/// The input as a flag per period, 0 or 1, or `None` for nothing or another number.
fn input_flags_of_periods() -> FixedArray[Bool]? {
  let values = @wasmio.input_f64s()
  guard values.length() > 0 && values.iter().all(v => v == 0.0 || v == 1.0) else {
    return None
  }
  Some(values.map(v => v == 1.0))
}

///|
/// Takes the input as the population of each geo of the KPI. Returns the number of geos, or
/// `ERROR_INPUT` without a KPI of several geos or for another number.
#export_name("mmm_set_population")
pub fn set_population() -> Int32 {
  let values = @wasmio.input_f64s()
  guard inputs.kpi.length() > 1 && values.length() == inputs.kpi.length() else {
    return ERROR_INPUT
  }
  forget_model()
  inputs.population = values
  values.length()
}

///|
/// The number of rows of a series pushed as `national` (1) or per geo (0), or `None` without a KPI
/// or for a series per geo of a national model.
fn pushed_rows(national : Int32) -> Int32? {
  let n_geos = inputs.kpi.length()
  match national {
    1 if n_geos > 0 => Some(1)
    0 if n_geos > 1 => Some(n_geos)
    _ => None
  }
}

///|
/// The series of `values` from `at`: one row of `n` values for the country, or one per geo.
fn series_at(
  values : FixedArray[Double],
  at : Int32,
  n : Int32,
  rows : Int32,
) -> @model.GeoSeries {
  let row = (g : Int32) => FixedArray::makei(n, s => values[at + g * n + s])
  if rows == 1 {
    Nationwide(row(0))
  } else {
    PerGeo(Array::makei(rows, row))
  }
}

///|
/// Takes the input as a control: `T` f64s when `national` is 1, else a row per geo; `kind` 0 for an
/// amount, 1 for one read over the population of its geo, 2 for a mean. Returns the number of
/// controls, or `ERROR_INPUT`.
#export_name("mmm_push_control")
pub fn push_control(national : Int32, kind : Int32) -> Int32 {
  let values = @wasmio.input_f64s()
  guard pushed_rows(national) is Some(rows) &&
    kind is (0 | 1 | 2) &&
    values.length() == rows * inputs.kpi[0].length() else {
    return ERROR_INPUT
  }
  forget_model()
  inputs.controls.push(series_at(values, 0, inputs.kpi[0].length(), rows))
  inputs.per_capita.push(kind == 1)
  inputs.mean.push(kind == 2)
  inputs.controls.length()
}

///|
/// Takes the input as one channel: its priors, its spend, then its variable and frequency from
/// `history` periods before the KPI, each series one row when `national` is 1, else a row per geo
/// (FORMATS.md "Engine exports"). Returns the number of channels, or `ERROR_INPUT`.
#export_name("mmm_push_channel")
pub fn push_channel(
  variable : Int32,
  share : Int32,
  flags : Int32,
  national : Int32,
  history : Int32,
) -> Int32 {
  let values = @wasmio.input_f64s()
  guard pushed_rows(national) is Some(rows) &&
    channel_fits(values.length(), rows, history) &&
    channel_of(variable, share, values) is Some(channel) &&
    input_flags_of(flags) is Some(channel_flags) else {
    return ERROR_INPUT
  }
  forget_model()
  inputs.group = []
  inputs.channels.push(channel)
  inputs.input_flags.push(channel_flags)
  inputs.history = history
  let t = inputs.kpi[0].length()
  let spend_at = @model.PRIORS_PER_CHANNEL
  let media_at = spend_at + rows * t
  let frequency_at = media_at + rows * (history + t)
  inputs.spend.push(series_at(values, spend_at, t, rows))
  inputs.media.push(series_at(values, media_at, history + t, rows))
  inputs.frequency.push(series_at(values, frequency_at, history + t, rows))
  inputs.channels.length()
}

///|
/// Whether `length` values are a channel whose series have `rows` rows: its priors, its spend, and
/// its variable and frequency from `history` periods before, as many as the channels pushed have.
fn channel_fits(length : Int32, rows : Int32, history : Int32) -> Bool {
  history >= 0 &&
  history <= length &&
  (inputs.channels.is_empty() || history == inputs.history) &&
  length ==
  @model.PRIORS_PER_CHANNEL + rows * (3 * inputs.kpi[0].length() + 2 * history)
}

///|
/// The variable an export takes as a number, or `None`: 0 `Media`, 1 `ReachFrequency`, 2 `Linear`.
fn variable_of(code : Int32) -> @model.Variable? {
  match code {
    0 => Some(Media)
    1 => Some(ReachFrequency)
    2 => Some(Linear)
    _ => None
  }
}

///|
/// The channel of the variable numbered `variable` whose priors start `values`, with a share for an
/// effect when `share` is 1; `None` when either is not one of its values.
fn channel_of(
  variable : Int32,
  share : Int32,
  values : FixedArray[Double],
) -> @model.Channel? {
  guard variable_of(variable) is Some(variable) && share is (0 | 1) else {
    return None
  }
  Some({
    variable,
    effect: if share == 1 {
      Share
    } else {
      Roi
    },
    priors: @model.Priors::from_array(values),
  })
}

///|
/// Takes the input as the group of each channel pushed, a whole number from 0
/// or -1 for none, or nothing for no groups (MODEL.md "Groups of media").
/// Returns the number given, or `ERROR_INPUT`.
#export_name("mmm_set_groups")
pub fn set_groups() -> Int32 {
  let values = @wasmio.input_f64s()
  guard values.length() == 0 || values.length() == inputs.channels.length() else {
    return ERROR_INPUT
  }
  for g in values {
    guard is_whole(g) && g >= -1.0 && g < INT32_MAX else { return ERROR_INPUT }
  }
  forget_model()
  inputs.group = FixedArray::makei(values.length(), i => values[i].to_int())
  values.length()
}
