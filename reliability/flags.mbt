///|
/// Below this many data points per effect (`T / (C + K)`) the data level is
/// low.
pub const RATIO_LOW : Double = 5.0

///|
/// Below this many data points per effect the data level is medium; from it
/// on, high.
pub const RATIO_HIGH : Double = 15.0

///|
/// A channel whose variable is above 0 in fewer periods than this has
/// `few_active_periods`.
pub const MIN_ACTIVE_PERIODS : Int32 = 8

///|
/// A channel whose variable's coefficient of variation is below this has
/// `low_variation`.
pub const MIN_VARIATION : Double = 0.2

///|
/// A channel whose variable's absolute correlation with another channel's is
/// above this has `collinear`.
pub const MAX_CORRELATION : Double = 0.8

///|
/// A channel whose posterior contracted its prior's variance by less than
/// this share has `prior_dominated`.
pub const MIN_CONTRACTION : Double = 0.2

///|
/// The ratio of the 95% to the 5% quantile of a channel's effect above which
/// it has `moderate_interval`.
pub const INTERVAL_MEDIUM : Double = 3.0

///|
/// The ratio of the 95% to the 5% quantile above which it has
/// `wide_interval`.
pub const INTERVAL_LOW : Double = 6.0

///|
/// A channel whose `rhat` is above this has `not_converged`.
pub const MAX_RHAT : Double = 1.01

///|
/// A channel whose `ess_bulk` is below this has `not_converged`.
pub const MIN_ESS : Double = 400.0

///|
/// Divergent transitions after the warm-up, as a share of the draws kept,
/// from which every channel has `many_divergent_transitions` and is labelled
/// low.
pub const MAX_DIVERGENT_SHARE : Double = 0.01

///|
/// The calendar share (`calendar_share`) of the KPI from which a channel of
/// `CHANNEL_SEASON_SHARE` has `seasonal_overlap`. Provisional (MODEL.md
/// "Reliability labels").
pub const KPI_SEASON_SHARE : Double = 0.4

///|
/// The calendar share of a channel's variable from which it has
/// `seasonal_overlap` under a KPI of `KPI_SEASON_SHARE`. Provisional.
pub const CHANNEL_SEASON_SHARE : Double = 0.6

///|
/// The season correlation (`season_correlation`) from which a channel has
/// `seasonal_overlap` whatever the calendar shares. Provisional.
pub const SEASON_CORRELATION : Double = 0.4

///|
/// A channel whose median contribution share is below this has
/// `small_effect`. Provisional (MODEL.md "Reliability labels").
pub const MIN_EFFECT_SHARE : Double = 0.02

///|
/// A channel of a geo model whose variation over time the geos share but for less than this has
/// `no_geo_variation` (MODEL.md "Reliability labels of a geo model").
pub const MIN_LOCAL_SHARE : Double = 0.05

///|
/// A channel of a geo model whose geos vary apart by at least this share has no `low_variation`
/// (MODEL.md "Reliability labels of a geo model").
pub const LOCAL_VARIATION_SHARE : Double = 0.5

///|
/// A model with more periods in a year than this is finer than weeks, and has `daily_carryover`.
pub const MAX_WEEKS_IN_YEAR : Double = 53.0

///|
/// A reliability label, and the level of the data.
#derive(Eq, Debug)
pub(all) enum Level {
  High
  Medium
  Low
}

///|
/// The name of a level: `high`, `medium` or `low`.
pub fn Level::name(self : Level) -> String {
  match self {
    High => "high"
    Medium => "medium"
    Low => "low"
  }
}

///|
/// The lower of two labels (MODEL.md "Layers").
fn Level::lower(self : Level, other : Level) -> Level {
  match (self, other) {
    (Low, _) | (_, Low) => Low
    (Medium, _) | (_, Medium) => Medium
    _ => High
  }
}

///|
/// What lowers a channel's label (MODEL.md "Reliability labels" says where each comes from). The
/// order is that of the bits of the engine's flag word (FORMATS.md "Engine exports"), which the
/// worker glue reads by position: a new flag goes at the end.
#derive(Eq, Debug)
pub(all) enum Flag {
  FewActivePeriods
  LowVariation
  Collinear
  ReportedOutcome
  NoSearchVolume
  PriorDominated
  WideInterval
  ModerateInterval
  NotConverged
  DivergentTransitions
  ManyDivergentTransitions
  SeasonalOverlap
  SeasonUnchecked
  SmallEffect
  DemandHarvesting
  ReportedKpi
  NegativeBaseline
  TradesOff
  KpiLikeControl
  NoGeoVariation
  KpiLikeMediator
  NegativeOwn
  DailyCarryover
}

///|
/// The name of a flag as MODEL.md writes it, such as
/// `few_active_periods`.
pub fn Flag::name(self : Flag) -> String {
  match self {
    FewActivePeriods => "few_active_periods"
    LowVariation => "low_variation"
    Collinear => "collinear"
    ReportedOutcome => "reported_outcome"
    NoSearchVolume => "no_search_volume"
    PriorDominated => "prior_dominated"
    WideInterval => "wide_interval"
    ModerateInterval => "moderate_interval"
    NotConverged => "not_converged"
    DivergentTransitions => "divergent_transitions"
    ManyDivergentTransitions => "many_divergent_transitions"
    SeasonalOverlap => "seasonal_overlap"
    SeasonUnchecked => "season_unchecked"
    SmallEffect => "small_effect"
    DemandHarvesting => "demand_harvesting"
    ReportedKpi => "reported_kpi"
    NegativeBaseline => "negative_baseline"
    TradesOff => "trades_off"
    KpiLikeControl => "kpi_like_control"
    NoGeoVariation => "no_geo_variation"
    KpiLikeMediator => "kpi_like_mediator"
    NegativeOwn => "negative_own"
    DailyCarryover => "daily_carryover"
  }
}

///|
/// Whether the flag makes a channel's label low on its own: `LOW_FLAGS` of the
/// reference.
fn Flag::lowers_to_low(self : Flag) -> Bool {
  self
  is (PriorDominated
  | WideInterval
  | NotConverged
  | ReportedOutcome
  | ManyDivergentTransitions
  | SeasonalOverlap
  | SeasonUnchecked
  | SmallEffect
  | ReportedKpi
  | NegativeBaseline
  | KpiLikeControl
  | KpiLikeMediator
  | NegativeOwn
  | DailyCarryover)
}

///|
/// The flag of an effect whose 95% point is `ratio` times its 5% point: `WideInterval` above
/// `INTERVAL_LOW`, otherwise `ModerateInterval` above `INTERVAL_MEDIUM`.
fn interval_flags(ratio : Double) -> Array[Flag] {
  if ratio > INTERVAL_LOW {
    [WideInterval]
  } else if ratio > INTERVAL_MEDIUM {
    [ModerateInterval]
  } else {
    []
  }
}

///|
/// The flags of a channel's effect, from the median over the draws of its
/// contribution share: `SmallEffect` below `MIN_EFFECT_SHARE`. A median that
/// is not a number raises no flag.
pub fn effect_flags(share_median : Double) -> Array[Flag] {
  if share_median < MIN_EFFECT_SHARE {
    [SmallEffect]
  } else {
    []
  }
}

///|
/// The flag every channel takes from the baseline share, from its median over
/// the draws: `NegativeBaseline` below 0. A median that is not a number raises
/// no flag.
pub fn baseline_flags(share_median : Double) -> Array[Flag] {
  if share_median < 0.0 {
    [NegativeBaseline]
  } else {
    []
  }
}

///|
/// The flag every channel takes from a model finer than weeks, whose effects are followed for
/// `max_lag` days only: `DailyCarryover` above `MAX_WEEKS_IN_YEAR` periods in a year.
pub fn daily_flags(periods_per_year : Double) -> Array[Flag] {
  if periods_per_year > MAX_WEEKS_IN_YEAR {
    [DailyCarryover]
  } else {
    []
  }
}

///|
/// The flags every channel takes from the run, from the `divergent` transitions after the warm-up
/// of all chains out of the `draws` kept: `DivergentTransitions` from one on, and
/// `ManyDivergentTransitions` too from `MAX_DIVERGENT_SHARE` of the draws on.
pub fn run_flags(divergent : Int32, draws : Int32) -> Array[Flag] {
  if divergent <= 0 {
    []
  } else if divergent.to_double() >= MAX_DIVERGENT_SHARE * draws.to_double() {
    [DivergentTransitions, ManyDivergentTransitions]
  } else {
    [DivergentTransitions]
  }
}

///|
/// A channel's label from the data level and all its flags: low when the data
/// level is low or a flag lowers it to low, otherwise medium when it has any
/// flag, otherwise high. The data level medium does not cap the label.
pub fn label(data_level : Level, flags : Array[Flag]) -> Level {
  if data_level == Low || flags.iter().any(flag => flag.lowers_to_low()) {
    Low
  } else if flags.length() > 0 {
    Medium
  } else {
    High
  }
}
