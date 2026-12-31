// The numbers that stand for the engine's enums on the wire (FORMATS.md "Engine exports"):
// levels, the bits of the flag words, roles, granularities and the flags of a prepared table.

///|
/// 0 high, 1 medium, 2 low.
fn level_code(level : @reliability.Level) -> Double {
  match level {
    High => 0.0
    Medium => 1.0
    Low => 2.0
  }
}

///|
/// The bit of each flag in the flag words `mmm_summarise` writes and
/// `mmm_push_channel` reads: the order of `@reliability.Flag`.
fn flag_bit(flag : @reliability.Flag) -> Int32 {
  match flag {
    FewActivePeriods => 0
    LowVariation => 1
    Collinear => 2
    ReportedOutcome => 3
    NoSearchVolume => 4
    PriorDominated => 5
    WideInterval => 6
    ModerateInterval => 7
    NotConverged => 8
    DivergentTransitions => 9
    ManyDivergentTransitions => 10
    SeasonalOverlap => 11
    SeasonUnchecked => 12
    SmallEffect => 13
    DemandHarvesting => 14
    ReportedKpi => 15
    NegativeBaseline => 16
    TradesOff => 17
    KpiLikeControl => 18
    NoGeoVariation => 19
    KpiLikeMediator => 20
    NegativeOwn => 21
    DailyCarryover => 22
  }
}

///|
/// The word of `flags`, each at the bit `bit_of` gives it.
fn[Flag] flag_word(flags : Array[Flag], bit_of : (Flag) -> Int32) -> Double {
  flags.fold(init=0, (word, flag) => word | (1 << bit_of(flag))).to_double()
}

///|
/// The flags from the inputs that `mmm_push_channel` takes.
let input_flags : FixedArray[@reliability.Flag] = [
  ReportedOutcome,
  NoSearchVolume,
  DemandHarvesting,
  ReportedKpi,
]

///|
/// The flags from the inputs set in `word`, or `None` when it sets any other
/// bit.
fn input_flags_of(word : Int32) -> Array[@reliability.Flag]? {
  let mut known = 0
  let flags = []
  for flag in input_flags {
    let bit = 1 << flag_bit(flag)
    known = known | bit
    if (word & bit) != 0 {
      flags.push(flag)
    }
  }
  if (word & known.lnot()) != 0 {
    None
  } else {
    Some(flags)
  }
}

///|
/// The bit of each flag of a next move in the word `mmm_next_move` writes: the
/// order of `NextMoveFlag`.
fn next_move_bit(flag : @reliability.NextMoveFlag) -> Int32 {
  match flag {
    FewEffectiveDraws => 0
    FormChanges => 1
    SeveralGeos => 2
  }
}

///|
/// The bit of each flag of an evaluated event in the word `mmm_event_label`
/// writes: the order of `EventFlag`.
fn event_bit(flag : @reliability.EventFlag) -> Int32 {
  match flag {
    ShortHistory => 0
    NoCheckWindows => 1
    CheckWindowsOff => 2
    CheckWindowsWide => 3
    KpiLikeControl => 4
  }
}

///|
fn role_code(role : @table.Role) -> Int32 {
  match role {
    Kpi => 0
    Spend => 1
    Media => 2
    Reach => 3
    Frequency => 4
    Control => 5
    Mediator => 6
  }
}

///|
fn role_of(code : Int32) -> @table.Role? {
  match code {
    0 => Some(Kpi)
    1 => Some(Spend)
    2 => Some(Media)
    3 => Some(Reach)
    4 => Some(Frequency)
    5 => Some(Control)
    6 => Some(Mediator)
    _ => None
  }
}

///|
fn granularity_code(g : @table.Granularity) -> Int32 {
  match g {
    Daily => 0
    Weekly => 1
    Monthly => 2
  }
}

///|
fn granularity_of(code : Int32) -> @table.Granularity? {
  match code {
    0 => Some(Daily)
    1 => Some(Weekly)
    2 => Some(Monthly)
    _ => None
  }
}

///|
/// The code of a flag from the inputs in the prepared table.
fn input_flag_code(flag : @table.InputFlag) -> Int32 {
  match flag {
    ReportedOutcome => 0
    NoSearchVolume => 1
    DemandHarvesting => 2
    ReportedKpi => 3
  }
}
