///|
#derive(FromJson)
priv struct TotalCase {
  direct : Array[String]
  paths : Array[Array[String]]
  interval_ratio : Double
  share : Double
  flags : Array[String]
  label : String
}

///|
fn flags_named(names : Array[String]) -> Array[@reliability.Flag] raise {
  names.map(name => {
    guard every_flag().iter().find_first(flag => flag.name() == name)
      is Some(flag) else {
      fail("no flag \{name}")
    }
    flag
  })
}

///|
test "total_flags and the label of a total are those of funnel_labels.json" {
  let golden : Array[TotalCase] = @json.from_json(
    @json.parse(@testdata.funnel_labels_golden),
  )
  assert_eq(golden.length(), 144)
  for case_ in golden {
    let flags = @reliability.total_flags(
      flags_named(case_.direct),
      case_.paths.map(flags_named),
      case_.interval_ratio,
      case_.share,
    )
    assert_eq(flags.map(flag => flag.name()), case_.flags)
    assert_eq(@reliability.label(High, flags).name(), case_.label)
  }
}

///|
test "mediator_flags: a mediator that is the KPI again, and none otherwise" {
  let kpi : FixedArray[Double] = [10.0, 12.0, 9.0, 15.0, 11.0, 14.0]
  let trend : FixedArray[Double] = FixedArray::makei(6, t => t.to_double())
  let same = FixedArray::makei(6, t => 0.2 * kpi[t])
  let found = @reliability.mediator_flags(kpi, [trend, same])
  assert_eq(found, [KpiLikeMediator])
  assert_eq(@reliability.label(High, found), Low)
  assert_eq(@reliability.mediator_flags(kpi, [trend]), [])
  assert_eq(@reliability.mediator_flags(kpi, []), [])
}

///|
test "own_flags: a mediator the channels are given more of than there is" {
  let found = @reliability.own_flags(-0.1)
  assert_eq(found, [NegativeOwn])
  assert_eq(@reliability.label(High, found), Low)
  assert_eq(@reliability.own_flags(0.0), [])
  assert_eq(@reliability.own_flags(@double.not_a_number), [])
}
