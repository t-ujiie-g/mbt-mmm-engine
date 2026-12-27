///|
/// Fewer periods than this after preparation is an input error (MODEL.md "Input errors").
pub const MIN_PERIODS : Int32 = 8

///|
/// The kind of a channel that asks for the volume of search queries among the controls.
pub const SEARCH : String = "search"

///|
/// The kinds of a channel that harvest demand already there: searches for the
/// brand's own name and people who already visited (MODEL.md "Reliability
/// labels"). A channel of one of them has `DemandHarvesting`.
pub let demand_kinds : ReadOnlyArray[String] = ["brand_search", "retargeting"]

///|
/// The role of a source (FORMATS.md "Column roles").
#derive(Eq, Debug)
pub(all) enum Role {
  Kpi
  Spend
  Media
  Reach
  Frequency
  Control
  Mediator
}

///|
/// One numeric column with the dates of its file: `days` are the first days of the periods of
/// its rows (any order), `values` their cells, `None` for a blank.
pub(all) struct Source {
  name : String
  role : Role
  granularity : Granularity
  days : Array[Int32]
  values : Array[Double?]
}

///|
/// A channel as the project describes it: the names of its sources (FORMATS.md "Channels"),
/// several `spend` or `media` sources being summed, its kind and whether its variable is an
/// outcome it reports.
pub(all) struct ChannelSpec {
  name : String
  spend : Array[String]
  media : Array[String]
  reach : String?
  frequency : String?
  kind : String
  outcome : Bool
}

///|
/// A control: the name of its source, whether it is averaged into periods rather than summed,
/// and whether it is the volume of search queries.
pub(all) struct ControlSpec {
  source : String
  mean : Bool
  search_volume : Bool
}

///|
/// A mediator: the name of its source and those of the channels that move it, `None` until the user
/// chooses (FORMATS.md "Mediators").
pub(all) struct MediatorSpec {
  source : String
  moved_by : Array[String]?
}

///|
/// A period entered on a screen: a name and ranges of days, first and last included.
pub(all) struct Interval {
  name : String
  ranges : Array[(Int32, Int32)]
}

///|
/// Everything `prepare` makes a table from. `kpi_outcome`: the KPI is a count the channels
/// report (every channel has `ReportedKpi`); `daily`: a model of days for the evaluation of an
/// event, every source daily.
pub(all) struct Spec {
  sources : Array[Source]
  channels : Array[ChannelSpec]
  controls : Array[ControlSpec]
  mediators : Array[MediatorSpec]
  intervals : Array[Interval]
  kpi_outcome : Bool
  daily : Bool
}

///|
/// How a prepared channel is modelled (MODEL.md "Channels").
#derive(Eq, Debug)
pub(all) enum Variable {
  MediaVariable
  ReachFrequency
}

///|
/// The effect of a prepared channel: an ROI when it has spend, a share otherwise.
#derive(Eq, Debug)
pub(all) enum Effect {
  Roi
  Share
}

///|
/// A flag set from the inputs alone (MODEL.md "Reliability labels").
#derive(Eq, Debug)
pub(all) enum InputFlag {
  ReportedOutcome
  NoSearchVolume
  DemandHarvesting
  ReportedKpi
}

///|
/// A channel of the prepared table, one value a period; the two histories hold the periods before
/// the first kept one (FORMATS.md "Data preparation", 11). `frequency` is set for a
/// reach-and-frequency channel only; the last two list first days of periods (9).
pub struct PreparedChannel {
  name : String
  variable : Variable
  effect : Effect
  spend : Array[Double]
  media : Array[Double]
  media_history : Array[Double]
  frequency : Array[Double]?
  frequency_history : Array[Double]?
  flags : Array[InputFlag]
  delivery_without_spend : Array[Int32]
  spend_without_delivery : Array[Int32]
}

///|
/// A control of the prepared table: a source, or a period entered on a screen.
pub struct PreparedControl {
  name : String
  values : Array[Double]
}

///|
/// A mediator of the prepared table with its values before the first kept period, as many as the
/// channels have, and the names of the channels of the table that move it.
pub struct PreparedMediator {
  name : String
  values : Array[Double]
  history : Array[Double]
  moved_by : Array[String]
}

///|
/// The model's table (FORMATS.md "Data preparation"), the KPI NaN where `recorded` is false and `gaps`
/// the first and last day of each gap. Reported: the channels left out, each source's days outside the
/// kept periods, the sources spread, and the days two or more summed sources cover.
pub struct Prepared {
  period : Granularity
  periods_per_year : Double
  starts : Array[Int32]
  kpi : Array[Double]
  recorded : Array[Bool]
  gaps : Array[(Int32, Int32)]
  channels : Array[PreparedChannel]
  controls : Array[PreparedControl]
  mediators : Array[PreparedMediator]
  left_out : Array[String]
  dropped_days : Array[(String, Int32)]
  spread : Array[String]
  overlap_days : Array[(String, Role, Int32)]
}
