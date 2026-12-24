///|
/// The kinds of input a table cannot be made from (`KINDS` and
/// `GEO_KINDS` in `prepare_reference.py`).
#derive(Eq, Debug)
pub(all) enum PrepareKind {
  MixedDates
  DuplicateDate
  BadInterval
  BlankSplitValue
  TooManySplitValues
  NoKpi
  UnknownSource
  BadChannel
  MissingKpi
  MissingControl
  Negative
  ReachWithoutFrequency
  ReachFinerThanPeriod
  ReachOffPeriod
  TooFewPeriods
  SpendAllZero
  BadSource
  TooLarge
  NotDaily
  MissingMediator
  ConstantMediator
  BadMediator
  BlankGeo
  TooManyGeos
  KpiWithoutGeo
  UnknownGeo
  MixedGeoChannel
  BadPopulation
  MissingPopulation
  GeoPeriodsDiffer
}

///|
/// The name `prepare_reference.py` gives the kind, as FORMATS.md "Data
/// preparation" and "Geography" write it.
pub fn PrepareKind::name(self : PrepareKind) -> String {
  match self {
    MixedDates => "mixed_dates"
    DuplicateDate => "duplicate_date"
    BadInterval => "bad_interval"
    BlankSplitValue => "blank_split_value"
    TooManySplitValues => "too_many_split_values"
    NoKpi => "no_kpi"
    UnknownSource => "unknown_source"
    BadChannel => "bad_channel"
    MissingKpi => "missing_kpi"
    MissingControl => "missing_control"
    Negative => "negative"
    ReachWithoutFrequency => "reach_without_frequency"
    ReachFinerThanPeriod => "reach_finer_than_period"
    ReachOffPeriod => "reach_off_period"
    TooFewPeriods => "too_few_periods"
    SpendAllZero => "spend_all_zero"
    BadSource => "bad_source"
    TooLarge => "too_large"
    NotDaily => "not_daily"
    MissingMediator => "missing_mediator"
    ConstantMediator => "constant_mediator"
    BadMediator => "bad_mediator"
    BlankGeo => "blank_geo"
    TooManyGeos => "too_many_geos"
    KpiWithoutGeo => "kpi_without_geo"
    UnknownGeo => "unknown_geo"
    MixedGeoChannel => "mixed_geo_channel"
    BadPopulation => "bad_population"
    MissingPopulation => "missing_population"
    GeoPeriodsDiffer => "geo_periods_differ"
  }
}

///|
/// An input the table cannot be made from: its kind, the source, channel or interval it
/// concerns (or empty), the first `MAX_REPORTED_ROWS` of the days and of the geos to show with
/// it, and the number of all the days.
pub suberror PrepareError {
  PrepareError(
    PrepareKind,
    source~ : String,
    days~ : Array[Int32],
    count~ : Int32,
    geos~ : Array[String],
  )
}

///|
fn refuse(
  kind : PrepareKind,
  source~ : String = "",
  days~ : Array[Int32] = [],
  geos~ : Array[String] = [],
) -> PrepareError {
  PrepareError(
    kind,
    source~,
    days=first_reported(days),
    count=days.length(),
    geos=first_reported(geos),
  )
}

///|
/// The first `MAX_REPORTED_ROWS` of a list.
fn[T] first_reported(items : Array[T]) -> Array[T] {
  if items.length() > MAX_REPORTED_ROWS {
    items[:MAX_REPORTED_ROWS].to_owned()
  } else {
    items
  }
}

///|
/// The kind of the error.
pub fn PrepareError::kind(self : PrepareError) -> PrepareKind {
  match self {
    PrepareError(kind, ..) => kind
  }
}

///|
/// The source, channel or interval the error concerns, or the empty string.
pub fn PrepareError::source(self : PrepareError) -> String {
  match self {
    PrepareError(_, source~, ..) => source
  }
}

///|
/// The first `MAX_REPORTED_ROWS` of the days to show with the error.
pub fn PrepareError::days(self : PrepareError) -> Array[Int32] {
  match self {
    PrepareError(_, days~, ..) => days
  }
}

///|
/// The number of all the days to show with the error, those `days` leaves out included.
pub fn PrepareError::count(self : PrepareError) -> Int32 {
  match self {
    PrepareError(_, count~, ..) => count
  }
}

///|
/// The first `MAX_REPORTED_ROWS` of the geos to show with the error, as their file names them;
/// empty for an error of no geo.
pub fn PrepareError::geos(self : PrepareError) -> Array[String] {
  match self {
    PrepareError(_, geos~, ..) => geos
  }
}
