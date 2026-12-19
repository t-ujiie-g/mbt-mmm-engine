// What the pooled draws say about parts of the data: spans of periods, and the response curves
// and amounts tried over a set of periods (MODEL.md "Results over a span", "Response curves
// over periods").

///|
/// What the pooled draws say about each span of the input, a first period and a
/// number of periods each (MODEL.md "Results over a span"). Returns the number
/// of f64s written, or a negative `ERROR_*`.
#export_name("mmm_spans")
pub fn spans() -> Int32 {
  guard inputs.data is Some(data) && pooled.length() > 0 else {
    return ERROR_INPUT
  }
  guard pairs_of(@wasmio.input_f64s(), 0) is Some(parts) && parts.length() > 0 else {
    return ERROR_INPUT
  }
  let found = @post.spans(pooled_draws(), data, inputs.kpi, inputs.spend, parts) catch {
    @post.Segment(..) => return ERROR_PLAN
    _ => return ERROR_INPUT
  }
  let out = []
  for span in found {
    out.push(span.first.to_double())
    out.push(span.periods.to_double())
    out.push(span.kpi)
    push_all(out, span.spend)
    put(out, span.baseline)
    for i in 0..<data.n_channels() {
      put(out, span.contribution[i])
      put(out, span.activity[i])
      put(out, span.roi[i])
      put(out, span.share[i])
    }
  }
  written(FixedArray::from_array(out))
}

///|
/// The response curves of the pooled draws over the set of the first `periods`
/// values of the input, at the multipliers that follow (MODEL.md "Response
/// curves over periods"). Returns the number of f64s, or a negative `ERROR_*`.
#export_name("mmm_period_curves")
pub fn period_curves(periods : Int32) -> Int32 {
  guard inputs.data is Some(data) && pooled.length() > 0 else {
    return ERROR_INPUT
  }
  let values = @wasmio.input_f64s()
  guard periods >= 0 && periods <= values.length() else { return ERROR_INPUT }
  guard whole_ints(values, periods) is Some(set) else { return ERROR_INPUT }
  let multipliers = FixedArray::makei(values.length() - periods, k => {
    values[periods + k]
  })
  let found = @post.period_curves(
    pooled_draws(),
    data,
    inputs.spend,
    set,
    multipliers,
  ) catch {
    @post.PeriodSet(..) | @post.Multiplier(..) => return ERROR_PLAN
    _ => return ERROR_INPUT
  }
  let out = []
  for c in found {
    out.push(c.channel.to_double())
    out.push(c.spend)
    out.push(c.boundary)
    for k in 0..<multipliers.length() {
      put(out, c.curve[k])
      put(out, c.marginal[k])
    }
  }
  written(FixedArray::from_array(out))
}

///|
/// New amounts tried over the set of the first `periods` values of the input,
/// one multiplier per channel following (MODEL.md "Trying amounts"). Returns the
/// number of f64s, or a negative `ERROR_*`.
#export_name("mmm_period_trial")
pub fn period_trial(periods : Int32) -> Int32 {
  guard inputs.data is Some(data) && pooled.length() > 0 else {
    return ERROR_INPUT
  }
  let values = @wasmio.input_f64s()
  guard periods >= 0 && values.length() - periods == data.n_channels() else {
    return ERROR_INPUT
  }
  guard whole_ints(values, periods) is Some(set) else { return ERROR_INPUT }
  let multipliers = FixedArray::makei(data.n_channels(), k => {
    values[periods + k]
  })
  let found = @post.period_trial(
    pooled_draws(),
    data,
    inputs.spend,
    set,
    multipliers,
  ) catch {
    @post.PeriodSet(..) | @post.Multiplier(..) => return ERROR_PLAN
    _ => return ERROR_INPUT
  }
  let out = []
  for c in found.channels {
    out.push(c.channel.to_double())
    out.push(c.spend)
    out.push(c.boundary)
    out.push(c.multiplier)
    put(out, c.curve)
    put(out, c.change)
    put(out, c.marginal)
  }
  put(out, found.total)
  out.push(found.spend)
  out.push(found.tried)
  written(FixedArray::from_array(out))
}
