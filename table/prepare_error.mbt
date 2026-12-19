///|
/// The kinds of input a table cannot be made from (`KINDS` in `prepare_reference.py`).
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
}

///|
/// The name `prepare_reference.py` gives the kind, as FORMATS.md "Data
/// preparation" writes it.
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
  }
}

///|
/// An input the table cannot be made from: its kind, the source, channel or interval it
/// concerns (or empty), the first `MAX_REPORTED_ROWS` of the days to show with it and the
/// number of all of them.
pub suberror PrepareError {
  PrepareError(
    PrepareKind,
    source~ : String,
    days~ : Array[Int32],
    count~ : Int32,
  )
}

///|
fn refuse(
  kind : PrepareKind,
  source~ : String = "",
  days~ : Array[Int32] = [],
) -> PrepareError {
  let count = days.length()
  let shown = if count > MAX_REPORTED_ROWS {
    days[:MAX_REPORTED_ROWS].to_owned()
  } else {
    days
  }
  PrepareError(kind, source~, days=shown, count~)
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
