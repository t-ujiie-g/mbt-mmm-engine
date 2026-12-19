///|
#derive(FromJson)
priv struct EventLabelCase {
  n_times : Int32
  checks : Array[Array[Json]]
  kpi_like : Bool
  label : String
  flags : Array[String]
  off : Int32
}

///|
#derive(FromJson)
priv struct EventLabels {
  labels : Array[EventLabelCase]
}

///|
test "event_label matches the cases of event.json" {
  let golden : EventLabels = @json.from_json(
    @json.parse(@testdata.event_golden),
  )
  assert_true(golden.labels.length() >= 12)
  for case in golden.labels {
    // A multiplier that is not a number is null in JSON.
    let number = (v : Json) => {
      match v {
        Number(x, ..) => x
        _ => @double.not_a_number
      }
    }
    let checks = case.checks.map(c => (number(c[0]), number(c[1])))
    let got = @reliability.event_label(
      case.n_times,
      365.25,
      checks,
      kpi_like=case.kpi_like,
    )
    assert_eq(got.level.name(), case.label)
    assert_eq(got.flags.map(f => f.name()), case.flags)
    assert_eq(got.off, case.off)
  }
}

///|
test "the band and the count of the rule" {
  assert_eq(@reliability.EVENT_CHECK_BAND, 0.1)
  assert_eq(@reliability.EVENT_CHECKS_LOW, 2)
  let good = [(0.95, 1.05), (0.95, 1.05)]
  assert_true(@reliability.event_label(400, 365.25, good).level is High)
  assert_true(
    @reliability.event_label(400, 365.25, [(0.5, 0.89), ..good]).level is Medium,
  )
}

///|
test "check windows of which none is narrow make the label medium at most" {
  assert_eq(@reliability.EVENT_CHECK_WIDTH, 1.25)
  assert_eq(@reliability.EVENT_USUAL_CHANGE, 0.05)
  let narrow = @reliability.event_label(400, 365.25, [(0.8, 1.0), (0.8, 1.2)])
  assert_true(narrow.level is High)
  assert_eq(narrow.flags, [])
  let wide = @reliability.event_label(400, 365.25, [(0.8, 1.01), (0.8, 1.2)])
  assert_true(wide.level is Medium)
  assert_eq(wide.flags, [CheckWindowsWide])
  assert_eq(wide.off, 0)
  let unbounded = @reliability.event_label(400, 365.25, [
    (0.9, @double.infinity),
  ])
  assert_eq(unbounded.flags, [CheckWindowsWide])
  let off = @reliability.event_label(400, 365.25, [(0.5, 0.8), (1.2, 1.9)])
  assert_true(off.level is Low)
  assert_eq(off.flags, [CheckWindowsOff, CheckWindowsWide])
  assert_eq(
    @reliability.event_label(400, 365.25, []).flags.map(f => f.name()),
    ["no_check_windows"],
  )
  assert_eq(
    @reliability.EventFlag::CheckWindowsWide.name(),
    "check_windows_wide",
  )
}

///|
test "a year of days exactly is not a short history, and a window with one end not a number is off" {
  let good = [(0.95, 1.05)]
  assert_true(@reliability.event_label(365, 365.25, good).level is High)
  assert_true(@reliability.event_label(364, 365.25, good).level is Low)
  let half = @reliability.event_label(400, 365.25, [
    (@double.not_a_number, 1.0),
    (0.95, 1.05),
  ])
  assert_eq(half.off, 1)
  let other = @reliability.event_label(400, 365.25, [
    (1.0, @double.not_a_number),
    (0.95, 1.05),
  ])
  assert_eq(other.off, 1)
  // A window at 0 is off and is not narrow.
  assert_eq(@reliability.event_label(400, 365.25, [(0.0, 0.0)]).flags, [
    CheckWindowsOff,
    CheckWindowsWide,
  ])
}

///|
test "a control that is the KPI again makes an event low" {
  let good = [(0.95, 1.05), (0.95, 1.05)]
  let found = @reliability.event_label(400, 365.25, good, kpi_like=true)
  assert_true(found.level is Low)
  assert_eq(found.flags.map(f => f.name()), ["kpi_like_control"])
  assert_true(@reliability.event_label(400, 365.25, good).level is High)
}
