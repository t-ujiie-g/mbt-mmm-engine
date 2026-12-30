// What the pooled draws say about parts of the data: spans of periods, and the response curves
// and amounts tried over a set of periods (MODEL.md "Results over a span", "Response curves
// over periods").

///|
/// What the pooled draws say about each span of the input, a first period and a
/// number of periods each (MODEL.md "Results over a span"). Returns the number
/// of f64s written, or a negative `ERROR_*`.
#export_name("mmm_spans")
pub fn spans() -> Int32 {
  guard analysis() is Some({ b, draws, mediators, n_channels, .. }) else {
    return ERROR_INPUT
  }
  guard pairs_of(@wasmio.input_f64s(), 0) is Some(ranges) && ranges.length() > 0 else {
    return ERROR_INPUT
  }
  let found = @post.spans(draws, b.model, b.kpi, b.spend, ranges, mediators~) catch {
    error => return plan_error_code(error)
  }
  let out = []
  for span in found {
    out.push(span.first.to_double())
    out.push(span.periods.to_double())
    out.push(span.kpi)
    for i in 0..<n_channels {
      out.push(span.spend[i])
    }
    put(out, span.baseline)
    span.channels.each(channel => put_span(out, channel))
    span.own.each(s => put(out, s))
    for parts in span.parts {
      parts.each(part => put_span(out, part))
    }
  }
  written(FixedArray::from_array(out))
}

///|
/// What the pooled draws say about each geo over the span of `periods` periods from `first` (MODEL.md
/// "Results per geo"), with the label of each channel there under a high of the country, which reads
/// the whole data whatever the span. Returns the number of f64s written, or a negative `ERROR_*`.
#export_name("mmm_geo_results")
pub fn geo_results(first : Int32, periods : Int32) -> Int32 {
  guard analysis() is Some({ b, draws, mediators, .. }) else {
    return ERROR_INPUT
  }
  let over = span => {
    @post.geo_results(
      draws,
      b.model,
      b.kpi_rows,
      b.spend_series,
      span,
      mediators~,
    )
  }
  let whole = (0, b.kpi.length())
  let (all, found) = try {
    let all = over(whole)
    (all, if (first, periods) == whole { all } else { over((first, periods)) })
  } catch {
    error => return plan_error_code(error)
  }
  let out = []
  for g, geo in found {
    out.push(geo.kpi)
    put(out, geo.baseline)
    for i, channel in geo.channels {
      out.push(channel.spend)
      put(out, channel.contribution)
      put(out, channel.activity)
      put(out, channel.roi)
      out.push(channel.above)
      let cap = @reliability.geo_label(High, all[g].channels[i].activity)
      out.push(level_code(cap))
    }
    geo.own.each(s => put(out, s))
  }
  written(FixedArray::from_array(out))
}

///|
/// Appends what a channel, or a part of its effect, did in a span.
fn put_span(out : Array[Double], channel : @post.SpanChannel) -> Unit {
  put(out, channel.contribution)
  put(out, channel.activity)
  put(out, channel.roi)
  put(out, channel.share)
}

///|
/// The response curves of the pooled draws over the set of the first `periods`
/// values of the input, at the multipliers that follow (MODEL.md "Response
/// curves over periods"). Returns the number of f64s, or a negative `ERROR_*`.
#export_name("mmm_period_curves")
pub fn period_curves(periods : Int32) -> Int32 {
  guard analysis() is Some({ b, draws, mediators, .. }) else {
    return ERROR_INPUT
  }
  let values = @wasmio.input_f64s()
  guard periods >= 0 && periods <= values.length() else { return ERROR_INPUT }
  guard whole_ints(values, 0, periods) is Some(set) else { return ERROR_INPUT }
  let multipliers = FixedArray::makei(values.length() - periods, k => {
    values[periods + k]
  })
  let found = @post.period_curves(
    draws,
    b.model,
    b.spend,
    set,
    multipliers,
    mediators~,
  ) catch {
    error => return plan_error_code(error)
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
/// What the channels bring together over each of the `sets` sets of periods the input starts with,
/// each its number of periods and then the periods, at the multipliers that follow (MODEL.md
/// "Totals"). Returns the number of f64s, or a negative `ERROR_*`.
#export_name("mmm_period_totals")
pub fn period_totals(sets : Int32) -> Int32 {
  guard analysis() is Some({ b, draws, mediators, .. }) else {
    return ERROR_INPUT
  }
  let values = @wasmio.input_f64s()
  let mut at = 0
  let asked = []
  for _ in 0..<sets {
    guard whole_ints(values, at, 1) is Some([n]) &&
      whole_ints(values, at + 1, n) is Some(set) else {
      return ERROR_INPUT
    }
    asked.push(set)
    at += 1 + n
  }
  guard sets > 0 else { return ERROR_INPUT }
  let multipliers = FixedArray::makei(values.length() - at, k => values[at + k])
  let found = @post.period_totals(
    draws,
    b.model,
    b.spend,
    asked,
    multipliers,
    mediators~,
  ) catch {
    error => return plan_error_code(error)
  }
  let out = []
  for set in found {
    out.push(set.channels.length().to_double())
    set.channels.each(channel => out.push(channel.to_double()))
    out.push(set.spend)
    out.push(set.boundary)
    for k in 0..<multipliers.length() {
      put(out, set.total[k])
      put(out, set.roas[k])
      put(out, set.marginal[k])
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
  guard analysis() is Some({ b, draws, mediators, n_channels, .. }) else {
    return ERROR_INPUT
  }
  let values = @wasmio.input_f64s()
  guard periods >= 0 && values.length() - periods == n_channels else {
    return ERROR_INPUT
  }
  guard whole_ints(values, 0, periods) is Some(set) else { return ERROR_INPUT }
  let multipliers = FixedArray::makei(n_channels, k => values[periods + k])
  let found = @post.period_trial(
    draws,
    b.model,
    b.spend,
    set,
    multipliers,
    mediators~,
  ) catch {
    error => return plan_error_code(error)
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
