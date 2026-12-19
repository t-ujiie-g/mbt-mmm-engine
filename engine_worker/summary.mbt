///|
/// The draws of every chain handed back for `mmm_summarise`: chain x draw x
/// parameter, unconstrained.
let pooled : Array[Array[FixedArray[Double]]] = []

///|
/// The divergent transitions of the pooled chains after their warm-up.
let pooled_divergent : Ref[Int32] = Ref(0)

///|
/// The label of each channel that the last `mmm_summarise` of the pooled
/// chains gave, for `mmm_layers`.
let pooled_labels : Array[@reliability.Level] = []

///|
/// Takes the input as the draws of one chain, draw by draw, each its
/// parameters unconstrained, with `divergent` divergent transitions after
/// its warm-up. Every chain must have as many draws. Returns the number of
/// chains pooled, or `ERROR_INPUT`.
#export_name("mmm_pool_chain")
pub fn pool_chain(divergent : Int32) -> Int32 {
  guard inputs.data is Some(data) && divergent >= 0 else { return ERROR_INPUT }
  let values = @wasmio.input_f64s()
  let p = data.n_params()
  guard values.length() > 0 && values.length() % p == 0 else {
    return ERROR_INPUT
  }
  let n = values.length() / p
  guard pooled.length() == 0 || pooled[0].length() == n else {
    return ERROR_INPUT
  }
  pooled.push(
    Array::makei(n, d => FixedArray::makei(p, i => values[d * p + i])),
  )
  pooled_divergent.val += divergent
  pooled_labels.clear()
  pooled.length()
}

///|
/// The draws of every pooled chain, one after another.
fn pooled_draws() -> Array[FixedArray[Double]] {
  pooled.fold(init=[], (all : Array[FixedArray[Double]], chain) => {
    all.append(chain)
    all
  })
}

///|
/// Appends `s` to `out` as 4 f64s: mean, 5%, 50% and 95% points.
fn put(out : Array[Double], s : @post.Summary) -> Unit {
  out.push(s.mean)
  out.push(s.q05)
  out.push(s.q50)
  out.push(s.q95)
}

///|
/// The bit of each flag in the flag words `mmm_summarise` writes: the order
/// of `@reliability.Flag`.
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
  }
}

///|
/// The flags from the inputs that `mmm_push_channel` takes, in their order in
/// a flag word.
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
fn flag_word(flags : Array[@reliability.Flag]) -> Double {
  flags.fold(init=0, (word, flag) => word | (1 << flag_bit(flag))).to_double()
}

///|
fn level_code(level : @reliability.Level) -> Double {
  match level {
    High => 0.0
    Medium => 1.0
    Low => 2.0
  }
}

///|
/// Summarises the pooled draws: the results with the response curves at the
/// multipliers of the input (MODEL.md "Results") and the reliability of each
/// channel (MODEL.md "Reliability labels"), written as f64s in the layout of
/// FORMATS.md "Engine exports". The calendar shares of the labels are taken
/// over the period of the model's seasonality. Returns their number, or a
/// negative `ERROR_*`.
#export_name("mmm_summarise")
pub fn summarise() -> Int32 {
  guard inputs.data is Some(data) &&
    inputs.config is Some(config) &&
    pooled.length() > 0 else {
    return ERROR_INPUT
  }
  let multipliers = @wasmio.input_f64s()
  let all_draws = pooled_draws()
  let results = @post.results(all_draws, data, multipliers) catch {
    _ => return ERROR_INPUT
  }
  let out : Array[Double] = []
  results.baseline.each(s => put(out, s))
  for series in results.contributions {
    series.each(s => put(out, s))
  }
  for channel in results.channels {
    put(out, channel.contribution)
    put(out, channel.roi)
    put(out, channel.share)
    put(out, channel.marginal_roi)
    channel.response_curve.each(s => put(out, s))
  }
  let c = data.n_channels()
  let inputs_flags = @reliability.data_flags(
    inputs.media,
    data.n_base(),
    inputs.kpi,
    config.period,
  )
  let kpi_like = @reliability.kpi_like_controls(inputs.kpi, inputs.controls)
  let run_flags = [
    ..@reliability.run_flags(pooled_divergent.val, all_draws.length()),
    ..@reliability.baseline_flags(results.baseline_share.q50),
    ..@reliability.control_flags(inputs.kpi, inputs.controls),
  ]
  pooled_labels.clear()
  out.push(level_code(inputs_flags.data_level))
  out.push(inputs_flags.points_per_effect)
  out.push(pooled_divergent.val.to_double())
  out.push(all_draws.length().to_double())
  out.push(flag_word(run_flags))
  out.push(kpi_like.length().to_double())
  kpi_like.each(k => out.push(k.to_double()))
  put(out, results.baseline_share)
  for i in 0..<c {
    let chains = pooled.map(chain => {
      FixedArray::makei(chain.length(), d => chain[d][i])
    })
    let posterior = @reliability.posterior_flags(chains, data, i)
    let channel = inputs_flags.channels[i]
    let effect = @reliability.effect_flags(results.channels[i].share.q50)
    let flags = [
      ..inputs.input_flags[i],
      ..channel.flags,
      ..posterior.flags,
      ..effect,
      ..run_flags,
    ]
    let label = @reliability.label(inputs_flags.data_level, flags)
    pooled_labels.push(label)
    out.push(level_code(label))
    out.push(flag_word(flags))
    out.push(posterior.contraction)
    out.push(posterior.interval_ratio)
    out.push(posterior.rhat)
    out.push(posterior.ess_bulk)
    out.push(channel.active_periods.to_double())
    out.push(channel.variation)
    out.push(channel.max_correlation)
    out.push(channel.max_correlation_with.to_double())
  }
  written(FixedArray::from_array(out))
}

///|
/// The layers of the pooled chains (MODEL.md "Layers"), after `mmm_summarise`:
/// the input is each channel's group, a whole number from -1 (none) up. Writes
/// the pooled ROI of each group from 0 to the largest (a summary each), the
/// pooled ROI of every channel and the lowest label of the channels with
/// spend, then per channel the lowest correlation of its effect with another
/// channel of its group, that channel (-1 when none) and 1 when they trade off,
/// in the layout of FORMATS.md "Engine exports". Returns their number, or a
/// negative `ERROR_*`.
#export_name("mmm_layers")
pub fn layers() -> Int32 {
  guard inputs.data is Some(data) &&
    pooled.length() > 0 &&
    pooled_labels.length() == data.n_channels() else {
    return ERROR_INPUT
  }
  let values = @wasmio.input_f64s()
  let c = data.n_channels()
  guard values.length() == c else { return ERROR_INPUT }
  let group_of = FixedArray::make(c, -1)
  let mut groups = 0
  for i in 0..<c {
    let g = values[i]
    guard g >= -1.0 && g < c.to_double() && g == g.floor() else {
      return ERROR_INPUT
    }
    group_of[i] = g.to_int()
    if group_of[i] >= groups {
      groups = group_of[i] + 1
    }
  }
  let all_draws = pooled_draws()
  let out : Array[Double] = []
  for g in 0..<groups {
    let members = Array::makei(c, i => i).filter(i => group_of[i] == g)
    let pooled_roi = @post.pooled_roi(all_draws, data, members) catch {
      _ => return ERROR_INPUT
    }
    put(out, pooled_roi)
  }
  let everyone = Array::makei(c, i => i)
  let all_roi = @post.pooled_roi(all_draws, data, everyone) catch {
    _ => return ERROR_INPUT
  }
  put(out, all_roi)
  let paid = everyone.filter(i => data.spend_total[i] > 0.0)
  out.push(level_code(@reliability.lowest(paid.map(i => pooled_labels[i]))))
  let effect = Array::makei(c, i => {
    FixedArray::makei(all_draws.length(), d => all_draws[d][i])
  })
  for t in @reliability.trade_offs(effect, group_of) {
    out.push(t.correlation)
    out.push(t.partner.to_double())
    out.push(if t.trades_off { 1.0 } else { 0.0 })
  }
  written(FixedArray::from_array(out))
}
