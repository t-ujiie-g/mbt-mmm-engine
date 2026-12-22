// The draws of every chain pooled, and what they say: the results, the reliability labels and
// the layers (MODEL.md "Results", "Reliability labels", "Layers").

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
/// Takes the input as the draws of one chain as `mmm_chain_draws` wrote them,
/// with `divergent` divergent transitions; every chain must have as many draws.
/// Returns the number of chains pooled, or `ERROR_INPUT`.
#export_name("mmm_pool_chain")
pub fn pool_chain(divergent : Int32) -> Int32 {
  guard built.val is Some(b) && divergent >= 0 else { return ERROR_INPUT }
  let values = @wasmio.input_f64s()
  let p = b.model.n_params()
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
  let all = []
  for chain in pooled {
    all.append(chain)
  }
  all
}

///|
/// Summarises the pooled draws with the response curves at the multipliers of
/// the input, and labels each channel, in the layout of FORMATS.md "Engine
/// exports". Returns the number of f64s, or a negative `ERROR_*`.
#export_name("mmm_summarise")
pub fn summarise() -> Int32 {
  guard built.val is Some(b) && pooled.length() > 0 else { return ERROR_INPUT }
  let multipliers = @wasmio.input_f64s()
  let all_draws = pooled_draws()
  let results = @post.results(all_draws, b.model, multipliers) catch {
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
  let spec = b.model.spec()
  let c = spec.n_channels()
  let controls = b.controls.map(series => series.national())
  let country = @reliability.data_flags(
    b.media,
    spec.n_base(),
    b.kpi,
    b.config.period,
  )
  let inputs_flags = match b.model {
    National(_) => country
    Geo(data) => @reliability.geo_data_flags(country, data)
  }
  let kpi_like = @reliability.kpi_like_controls(b.kpi, controls)
  let run_flags = [
    ..@reliability.run_flags(pooled_divergent.val, all_draws.length()),
    ..@reliability.baseline_flags(results.baseline_share.q50),
    ..@reliability.control_flags(b.kpi, controls),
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
  out.push(spec.history.to_double())
  for i in 0..<c {
    let chains = pooled.map(chain => {
      FixedArray::makei(chain.length(), d => chain[d][i])
    })
    let posterior = @reliability.posterior_flags(chains, spec, i)
    let channel = inputs_flags.channels[i]
    let effect = @reliability.effect_flags(results.channels[i].share.q50)
    let flags = [
      ..inputs.input_flags[i],
      ..channel.flags,
      ..posterior.flags,
      ..effect,
      ..run_flags,
    ]
    let label = @reliability.label(channel.data_level, flags)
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
    out.push(channel.points_per_effect)
  }
  written(FixedArray::from_array(out))
}

///|
/// The layers of the pooled chains after `mmm_summarise` (MODEL.md "Layers"):
/// the input is each channel's group, from -1 (none). Writes them in the layout
/// of FORMATS.md "Engine exports"; returns their number, or `ERROR_INPUT`.
#export_name("mmm_layers")
pub fn layers() -> Int32 {
  guard built.val is Some(b) &&
    pooled.length() > 0 &&
    pooled_labels.length() == b.media.length() else {
    return ERROR_INPUT
  }
  let values = @wasmio.input_f64s()
  let c = b.media.length()
  guard values.length() == c else { return ERROR_INPUT }
  let group_of = FixedArray::make(c, -1)
  let mut groups = 0
  for i in 0..<c {
    let g = values[i]
    guard is_whole(g) && g >= -1.0 && g < c.to_double() else {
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
    let pooled_roi = @post.pooled_roi(all_draws, b.model, members) catch {
      _ => return ERROR_INPUT
    }
    put(out, pooled_roi)
  }
  let everyone = Array::makei(c, i => i)
  let all_roi = @post.pooled_roi(all_draws, b.model, everyone) catch {
    _ => return ERROR_INPUT
  }
  put(out, all_roi)
  let paid = everyone.filter(i => b.model.spec().spend_total[i] > 0.0)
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
