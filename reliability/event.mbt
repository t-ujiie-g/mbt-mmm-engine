///|
/// How far from 1 the 90% interval of a check window's multiplier may lie
/// before it marks the baseline of an event as off (MODEL.md "Reliability
/// labels").
pub const EVENT_CHECK_BAND : Double = 0.1

///|
/// The check windows off from which an evaluated event is low (MODEL.md
/// "Reliability labels").
pub const EVENT_CHECKS_LOW : Int32 = 2

///|
/// The widest 90% interval of a check window's multiplier, its 95% point over
/// its 5% point, that can still tell whether a baseline is off (MODEL.md
/// "Reliability labels").
pub const EVENT_CHECK_WIDTH : Double = 1.25

///|
/// How much the multiplier of an event changes, as a share of it, when a
/// control is put at its usual level, for the control to have moved with the
/// event (MODEL.md "Evaluation of an event").
pub const EVENT_USUAL_CHANGE : Double = 0.05

///|
/// What lowers the label of an evaluated event (MODEL.md "Reliability
/// labels"): `ShortHistory`, under a year of days fitted; `NoCheckWindows`,
/// no check window could be taken; `CheckWindowsOff`, a check window's 90%
/// interval lies outside `1 ± EVENT_CHECK_BAND` or its multiplier is not a
/// number; `CheckWindowsWide`, no check window's interval is as narrow as
/// `EVENT_CHECK_WIDTH`; `KpiLikeControl`, a control of the event's model is
/// mostly the KPI again.
#derive(Eq, Debug)
pub(all) enum EventFlag {
  ShortHistory
  NoCheckWindows
  CheckWindowsOff
  CheckWindowsWide
  KpiLikeControl
}

///|
/// The name of a flag of an evaluated event: `short_history`,
/// `no_check_windows`, `check_windows_off`, `check_windows_wide` or
/// `kpi_like_control`.
pub fn EventFlag::name(self : EventFlag) -> String {
  match self {
    ShortHistory => "short_history"
    NoCheckWindows => "no_check_windows"
    CheckWindowsOff => "check_windows_off"
    CheckWindowsWide => "check_windows_wide"
    KpiLikeControl => "kpi_like_control"
  }
}

///|
/// The label of an evaluated event, its flags and the number of its check
/// windows that are off.
pub struct EventLabel {
  level : Level
  flags : Array[EventFlag]
  off : Int32
}

///|
/// The label of an event evaluated on `n_times` days, from the 5% and 95%
/// points of the multipliers of its check windows (MODEL.md "Reliability
/// labels"): low under a year of days; at most medium without a check
/// window; one check window outside `1 ± EVENT_CHECK_BAND`, or whose multiplier
/// is not a number, makes it at most medium, `EVENT_CHECKS_LOW` or more low;
/// check windows of which none is as narrow as `EVENT_CHECK_WIDTH` make it at
/// most medium. `kpi_like`, a control of the event's model that is mostly the
/// KPI again (`kpi_like_controls` over the days fitted), makes it low.
pub fn event_label(
  n_times : Int32,
  periods_per_year : Double,
  checks : Array[(Double, Double)],
  kpi_like~ : Bool = false,
) -> EventLabel {
  let flags = []
  let mut level = High
  if n_times < periods_per_year.floor().to_int() {
    flags.push(ShortHistory)
    level = Low
  }
  if checks.is_empty() {
    flags.push(NoCheckWindows)
    level = level.lower(Medium)
  }
  let mut off = 0
  let mut narrow = 0
  for check in checks {
    let (q05, q95) = check
    if q05 > 0.0 && q95 <= EVENT_CHECK_WIDTH * q05 {
      narrow += 1
    }
    if q05.is_nan() ||
      q95.is_nan() ||
      q05 > 1.0 + EVENT_CHECK_BAND ||
      q95 < 1.0 - EVENT_CHECK_BAND {
      off += 1
    }
  }
  if off > 0 {
    flags.push(CheckWindowsOff)
    level = level.lower(if off >= EVENT_CHECKS_LOW { Low } else { Medium })
  }
  if !checks.is_empty() && narrow == 0 {
    flags.push(CheckWindowsWide)
    level = level.lower(Medium)
  }
  if kpi_like {
    flags.push(KpiLikeControl)
    level = Low
  }
  { level, flags, off, }
}
