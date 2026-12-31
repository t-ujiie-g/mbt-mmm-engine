///|
/// The weeks in a year: the period the datasets were configured with.
pub let weeks_per_year : Double = @table.WEEKS_PER_YEAR

///|
/// A dataset as its fixture holds it, each series by column.
#derive(FromJson)
priv struct Fixture {
  name : String
  kpi : FixedArray[Double]
  spend : Array[FixedArray[Double]]
  controls : Array[FixedArray[Double]]
  specs : Array[Json]?
  media : Array[FixedArray[Double]]?
  frequency : Array[FixedArray[Double]]?
  kpi_value : Double?
}

///|
/// A synthetic dataset, each series by column. One of spend alone has it as its
/// `media`; `media` and `frequency` start `history` periods before the KPI, and
/// `recorded` is empty or says which periods have a KPI.
pub(all) struct Dataset {
  name : String
  kpi : FixedArray[Double]
  spend : Array[FixedArray[Double]]
  controls : Array[FixedArray[Double]]
  specs : Array[Json]
  media : Array[FixedArray[Double]]
  frequency : Array[FixedArray[Double]]
  history : Int32
  recorded : FixedArray[Bool]
  kpi_value : Double?
}

///|
/// The dataset of a fixture's text, such as `weekly_3ch_fixture`.
pub fn Dataset::parse(text : String) -> Dataset raise {
  let fixture : Fixture = @json.from_json(@json.parse(text))
  {
    name: fixture.name,
    kpi: fixture.kpi,
    spend: fixture.spend,
    controls: fixture.controls,
    specs: fixture.specs.unwrap_or([]),
    media: fixture.media.unwrap_or(fixture.spend),
    frequency: fixture.frequency.unwrap_or([]),
    history: 0,
    recorded: [],
    kpi_value: fixture.kpi_value,
  }
}

///|
/// The channel a spec of a dataset describes, as the reference reads it:
/// spend with an ROI under the default priors, unless it says otherwise.
pub fn channel_of(spec : Json) -> @model.Channel {
  let variable : @model.Variable = match spec {
    { "variable": "reach_frequency", .. } => ReachFrequency
    { "variable": "linear", .. } => Linear
    _ => Media
  }
  let effect : @model.Effect = match spec {
    { "effect": "share", .. } => Share
    _ => Roi
  }
  let defaults = @model.Priors::default(variable~)
  let priors = match spec {
    { "roi_mu": Number(roi_mu, ..), "roi_sd": Number(roi_sd, ..), .. } =>
      { ..defaults, roi_mu, roi_sd, }
    _ => defaults
  }
  @model.Channel::new(variable~, effect~, priors~)
}

///|
/// The channels the dataset describes; none for a dataset of spend alone.
pub fn Dataset::channels(self : Dataset) -> Array[@model.Channel] {
  self.specs.map(channel_of)
}

///|
/// The model of the dataset under `config`, with its own channels unless
/// `channels` replaces them, and `group` (one per channel) gives the groups
/// of media; a dataset of spend alone is modelled from its spend.
pub fn Dataset::model(
  self : Dataset,
  config : @model.Config,
  channels? : Array[@model.Channel],
  group? : FixedArray[Int32],
) -> @model.ModelData raise {
  let group = group.unwrap_or([])
  let base = @model.base_design(self.kpi.length(), config, self.controls)
  let coef_sd = @model.coef_sd(config, base.length())
  match self.kpi_value {
    Some(kpi_value) =>
      @model.build_channel_model_data(
        self.kpi,
        self.spend,
        base,
        config.max_lag,
        channels.unwrap_or(self.channels()),
        media=self.media,
        frequency=self.frequency,
        history=self.history,
        kpi_value~,
        coef_sd~,
        group~,
        group_rho=config.group_rho,
        recorded=self.recorded,
      )
    None => {
      guard channels is None else {
        fail("a dataset of spend alone has no channels")
      }
      @model.build_model_data(
        self.kpi,
        self.spend,
        base,
        config.max_lag,
        coef_sd~,
        group~,
        group_rho=config.group_rho,
        recorded=self.recorded,
      )
    }
  }
}

///|
/// The baseline the datasets of the goldens were made with, fixed with them
/// (MODEL.md "Defaults"; `fixture_config` of the reference).
pub fn fixture_config(
  n_times : Int32,
  periods_per_year : Double,
) -> @model.Config {
  let whole = periods_per_year.to_int()
  {
    n_knots: n_times / whole + 1,
    fourier_order: if n_times >= 2 * whole {
      2
    } else if n_times >= whole {
      1
    } else {
      0
    },
    period: periods_per_year,
    max_lag: @model.MAX_LAG,
    season_sd: @model.COEF_SD,
    season_power: 0.0,
    group_rho: 0.0,
    first_weekday: @transform.NO_WEEKDAY,
  }
}

///|
/// The model of the dataset under the baseline of the goldens for its length
/// in weeks (`fixture_config`).
pub fn Dataset::fixture_model(self : Dataset) -> @model.ModelData raise {
  self.model(fixture_config(self.kpi.length(), weeks_per_year))
}

///|
/// The dataset cut to its first `n` periods.
pub fn Dataset::head(self : Dataset, n : Int32) -> Dataset {
  let first = (series : FixedArray[Double]) => {
    FixedArray::makei(n, t => series[t])
  }
  {
    ..self,
    kpi: first(self.kpi),
    spend: self.spend.map(first),
    controls: self.controls.map(first),
    media: self.media.map(first),
    frequency: self.frequency.map(first),
    recorded: recorded_until(self.recorded, n),
  }
}

///|
/// Which of the first `n` periods have a record; empty when all have one.
fn recorded_until(recorded : FixedArray[Bool], n : Int32) -> FixedArray[Bool] {
  let kept = if recorded.is_empty() { 0 } else { n }
  FixedArray::makei(kept, t => recorded[t])
}

///|
/// Which of the periods from `n` on have a record; empty when all have one.
fn recorded_after(recorded : FixedArray[Bool], n : Int32) -> FixedArray[Bool] {
  let kept = if recorded.is_empty() { 0 } else { recorded.length() - n }
  FixedArray::makei(kept, t => recorded[n + t])
}

///|
/// The dataset without the KPI of the periods that are not `recorded`: not a
/// number there (`with_gaps` of the reference).
pub fn Dataset::with_gaps(
  self : Dataset,
  recorded : FixedArray[Bool],
) -> Dataset {
  { ..self, recorded, kpi: only_recorded(self.kpi, recorded), }
}

///|
fn only_recorded(
  kpi : FixedArray[Double],
  recorded : FixedArray[Bool],
) -> FixedArray[Double] {
  kpi.mapi((t, y) => if recorded[t] { y } else { @double.not_a_number })
}

///|
/// The dataset whose KPI, spend and controls start `n` periods later: its media
/// of those periods come before the KPI (`with_history` of the reference).
pub fn Dataset::with_history(self : Dataset, n : Int32) -> Dataset {
  let later = (series : FixedArray[Double]) => {
    FixedArray::makei(series.length() - n, t => series[n + t])
  }
  {
    ..self,
    kpi: later(self.kpi),
    spend: self.spend.map(later),
    controls: self.controls.map(later),
    recorded: recorded_after(self.recorded, n),
    specs: if self.specs.is_empty() {
      self.spend.map(_ => Json::null())
    } else {
      self.specs
    },
    history: n,
    kpi_value: Some(self.kpi_value.unwrap_or(1.0)),
  }
}
