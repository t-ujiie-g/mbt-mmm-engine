///|
#derive(FromJson)
priv struct NextMoveLabelCase {
  effective_draws : Json
  draws : Int32
  n_times : Int32
  horizon : Int32
  periods_per_year : Double
  channel_label : String
  flags : Array[String]
  label : String
}

///|
#derive(FromJson)
priv struct NextMoveLabels {
  ess_share : Double
  labels : Array[NextMoveLabelCase]
}

///|
fn level_named(name : String) -> @reliability.Level {
  match name {
    "high" => High
    "medium" => Medium
    _ => Low
  }
}

///|
test "next_move_flags and next_move_label match next_move.json" {
  let golden : NextMoveLabels = @json.from_json(
    @json.parse(@testdata.next_move_golden),
  )
  assert_eq(golden.ess_share, @reliability.NEXT_MOVE_ESS_SHARE)
  for case_ in golden.labels {
    let flags = @reliability.next_move_flags(
      match case_.effective_draws {
        Number(x, ..) => x
        _ => 0.0 / 0.0
      },
      case_.draws,
      case_.n_times,
      case_.horizon,
      case_.periods_per_year,
    )
    assert_eq(flags.map(flag => flag.name()), case_.flags)
    let got = @reliability.next_move_label(
      level_named(case_.channel_label),
      flags,
    )
    assert_eq(got.name(), case_.label)
  }
}

///|
test "the flags of a next move at their bounds" {
  assert_eq(@reliability.next_move_flags(800.0, 2000, 156, 13, 52.18), [])
  assert_eq(@reliability.next_move_flags(799.9, 2000, 156, 13, 52.18), [
    FewEffectiveDraws,
  ])
  assert_eq(@reliability.next_move_flags(2000.0, 2000, 39, 13, 52.18), [
    FormChanges,
  ])
  assert_eq(@reliability.next_move_flags(2000.0, 2000, 38, 13, 52.18), [])
  assert_eq(@reliability.FUNNEL_NEXT_MOVE_ESS_SHARE, 0.01)
  let of_funnel = ess => {
    @reliability.next_move_flags(ess, 2000, 156, 13, 52.18, full_funnel=true)
  }
  assert_eq(of_funnel(20.0), [])
  assert_eq(of_funnel(19.9), [FewEffectiveDraws])
  let of_geos = n_times => {
    @reliability.next_move_flags(
      @double.not_a_number,
      2000,
      n_times,
      13,
      52.18,
      several_geos=true,
    )
  }
  assert_eq(of_geos(156), [SeveralGeos])
  assert_eq(of_geos(39), [FormChanges, SeveralGeos])
  assert_eq(@reliability.NextMoveFlag::SeveralGeos.name(), "several_geos")
  assert_eq(@reliability.next_move_label(High, [SeveralGeos]), Medium)
  assert_eq(@reliability.next_move_label(Low, [SeveralGeos]), Low)
  assert_eq(@reliability.next_move_label(High, of_geos(39)), Low)
  assert_eq(@reliability.next_move_label(High, [FewEffectiveDraws]), Medium)
  assert_eq(
    @reliability.next_move_label(Medium, [FewEffectiveDraws, FormChanges]),
    Low,
  )
  assert_eq(@reliability.next_move_label(Low, []), Low)
}
