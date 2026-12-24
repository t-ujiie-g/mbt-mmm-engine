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
/// Summarises the pooled draws with the response curves at the multipliers of
/// the input, and labels each channel, in the layout of FORMATS.md "Engine
/// exports". Returns the number of f64s, or a negative `ERROR_*`.
#export_name("mmm_summarise")
pub fn summarise() -> Int32 {
  guard analysis() is Some(a) else { return ERROR_INPUT }
  let { b, draws, mediators, n_channels: c, .. } = a
  let multipliers = @wasmio.input_f64s()
  let found = try {
    let results = @post.results(draws, b.model, multipliers, mediators~)
    (results, a.labels(results))
  } catch {
    _ => return ERROR_INPUT
  }
  let (results, labels) = found
  let { outcome, totals, .. } = labels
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
  pooled_labels.clear()
  out.push(level_code(outcome.data.data_level))
  out.push(outcome.data.points_per_effect)
  out.push(a.run.divergent.to_double())
  out.push(draws.length().to_double())
  out.push(flag_word(outcome.flags, flag_bit))
  out.push(outcome.kpi_like.length().to_double())
  outcome.kpi_like.each(k => out.push(k.to_double()))
  put(out, results.baseline_share)
  out.push(b.model.spec().history.to_double())
  for i, total in totals {
    pooled_labels.push(total.0)
    let ratio = if mediators.is_empty() {
      outcome.channels[i].posterior.interval_ratio
    } else {
      interval_ratio(results.channels[i].contribution)
    }
    put_label(out, total, outcome, i, ratio)
  }
  if !mediators.is_empty() {
    put_funnel(out, results, labels, c)
  }
  written(FixedArray::from_array(out))
}

///|
/// Appends the `label` and flags of channel `i` of the outcome model, with what they were read from
/// and the ratio of its interval.
fn put_label(
  out : Array[Double],
  label : (@reliability.Level, Array[@reliability.Flag]),
  outcome : RunLabels,
  i : Int32,
  interval_ratio : Double,
) -> Unit {
  let channel = outcome.data.channels[i]
  let posterior = outcome.channels[i].posterior
  out.push(level_code(label.0))
  out.push(flag_word(label.1, flag_bit))
  out.push(posterior.contraction)
  out.push(interval_ratio)
  out.push(posterior.rhat)
  out.push(posterior.ess_bulk)
  out.push(channel.active_periods.to_double())
  out.push(channel.variation)
  out.push(channel.max_correlation)
  out.push(channel.max_correlation_with.to_double())
  out.push(channel.points_per_effect)
}

///|
/// Appends what a full funnel adds to a summary (FORMATS.md "Engine exports"): the parts of each of
/// the `c` channels, then the line of each mediator.
fn put_funnel(
  out : Array[Double],
  results : @post.Results,
  labels : FunnelLabels,
  c : Int32,
) -> Unit {
  let outcome = labels.outcome
  for i, channel in results.channels {
    let direct = outcome.channels[i]
    let of_parts = [Some((direct.level, direct.flags)), ..labels.paths[i]]
    for part, label in of_parts {
      let its = channel.parts[part]
      put(out, its.contribution)
      put(out, its.roi)
      put(out, its.share)
      match label {
        Some((level, flags)) => {
          out.push(level_code(level))
          out.push(flag_word(flags, flag_bit))
        }
        None => out.append([NO_PATH, 0.0])
      }
    }
  }
  for j, mediator in results.mediators {
    mediator.own.each(s => put(out, s))
    put(out, mediator.total)
    let its = outcome.channels[c + j]
    let label = (its.level, its.flags)
    put_label(out, label, outcome, c + j, its.posterior.interval_ratio)
  }
}

///|
/// The level written for a part through a mediator the channel does not move.
const NO_PATH : Double = -1.0

///|
/// The layers of the pooled chains after `mmm_summarise` (MODEL.md "Layers"):
/// the input is each channel's group, from -1 (none). Writes them in the layout
/// of FORMATS.md "Engine exports"; returns their number, or `ERROR_INPUT`.
#export_name("mmm_layers")
pub fn layers() -> Int32 {
  guard analysis() is Some({ b, draws, mediators, n_channels: c, .. }) &&
    pooled_labels.length() == c else {
    return ERROR_INPUT
  }
  let values = @wasmio.input_f64s()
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
  let out : Array[Double] = []
  for g in 0..<groups {
    let members = Array::makei(c, i => i).filter(i => group_of[i] == g)
    let pooled_roi = @post.pooled_roi(draws, b.model, members, mediators~) catch {
      _ => return ERROR_INPUT
    }
    put(out, pooled_roi)
  }
  let everyone = Array::makei(c, i => i)
  let all_roi = @post.pooled_roi(draws, b.model, everyone, mediators~) catch {
    _ => return ERROR_INPUT
  }
  put(out, all_roi)
  let paid = everyone.filter(i => b.model.spec().spend_total[i] > 0.0)
  out.push(level_code(@reliability.lowest(paid.map(i => pooled_labels[i]))))
  let effect = Array::makei(c, i => {
    FixedArray::makei(draws.length(), d => draws[d][i])
  })
  for t in @reliability.trade_offs(effect, group_of) {
    out.push(t.correlation)
    out.push(t.partner.to_double())
    out.push(if t.trades_off { 1.0 } else { 0.0 })
  }
  written(FixedArray::from_array(out))
}
