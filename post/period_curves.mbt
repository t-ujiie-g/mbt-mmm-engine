///|
/// The response curve of one channel over a set of periods (MODEL.md "Response curves over
/// periods"): its spend in the set `S_P`, the end of the spend seen `b_P` (infinite when its
/// variable is 0 throughout the set), and per multiplier the curve and the next unit's return.
pub struct PeriodCurve {
  channel : Int32
  spend : Double
  boundary : Double
  curve : Array[Summary]
  marginal : Array[Summary]
}

///|
/// New amounts tried over a set of periods (MODEL.md "Response curves over periods", "Trying
/// amounts"): per channel with spend in the set its curve, change and next unit's return, the
/// total change summed draw by draw, and the present and tried spend of those channels.
pub struct PeriodTrial {
  channels : Array[PeriodTrialChannel]
  total : Summary
  spend : Double
  tried : Double
}

///|
/// One channel of a `PeriodTrial`: its index, its spend in the set, the end
/// of the spend seen, its multiplier and the summaries of its curve, its
/// change and its next unit's return at the multiplier.
pub struct PeriodTrialChannel {
  channel : Int32
  spend : Double
  boundary : Double
  multiplier : Double
  curve : Summary
  change : Summary
  marginal : Summary
}

///|
/// The set of `periods` of a model of `t` periods as a mask, once the set and
/// `multipliers` are checked.
fn period_set(
  t : Int32,
  periods : Array[Int32],
  multipliers : FixedArray[Double],
) -> FixedArray[Bool] raise PlanError {
  guard periods.length() > 0 else { raise PeriodSet(period=-1) }
  let inside = FixedArray::make(t, false)
  for p in periods {
    guard p >= 0 && p < t else { raise PeriodSet(period=p) }
    inside[p] = true
  }
  for m in multipliers {
    guard m.is_finite() && m >= 0.0 else { raise Multiplier(value=m) }
  }
  inside
}

///|
/// Channel `i`'s spend in the set and the end of the spend seen (infinite
/// when its variable is 0 in every period of the set); None when it has no
/// spend in the set or at all.
fn period_channel(
  source : Source,
  spend : Array[FixedArray[Double]],
  inside : FixedArray[Bool],
  i : Int32,
) -> (Double, Double)? {
  let mut spent = 0.0
  for s in 0..<inside.length() {
    if inside[s] {
      spent += spend[i][s]
    }
  }
  guard spent > 0.0 && source.spec.spend_total[i] > 0.0 else { return None }
  let mut largest = 0.0
  let mut seen = 0.0
  for s, v in source.variable(i) {
    if v > largest {
      largest = v
    }
    if inside[s] && v > seen {
      seen = v
    }
  }
  Some((spent, if seen > 0.0 { largest / seen } else { @double.infinity }))
}

///|
/// The set of periods as a mask over a channel's series, which starts before the KPI, and the work
/// arrays of `period_draw`: `scaled`, `g`, `held` and `part` as long as the series, the rest one
/// value a period of the KPI.
priv struct PeriodScratch {
  inside : FixedArray[Bool]
  a : FixedArray[Double]
  a_out : FixedArray[Double]
  a_in : FixedArray[Double]
  scaled : FixedArray[Double]
  g : FixedArray[Double]
  held : FixedArray[Double]
  part : FixedArray[Double]
  full : FixedArray[Double]
}

///|
fn PeriodScratch::new(
  inside : FixedArray[Bool],
  history : Int32,
) -> PeriodScratch {
  let t = inside.length()
  let n = history + t
  {
    inside: FixedArray::makei(n, s => s >= history && inside[s - history]),
    a: FixedArray::make(t, 0.0),
    a_out: FixedArray::make(t, 0.0),
    a_in: FixedArray::make(t, 0.0),
    scaled: FixedArray::make(n, 0.0),
    g: FixedArray::make(n, 0.0),
    held: FixedArray::make(n, 0.0),
    part: FixedArray::make(n, 0.0),
    full: FixedArray::make(t, 0.0),
  }
}

///|
/// At one draw, channel `i`'s curve and next unit's return at each of `multipliers`, written at
/// `d`. The shape is written out here because `shape_of` allocates, and this runs for every draw,
/// channel, geo and multiplier.
fn period_draw(
  draw : Draw,
  i : Int32,
  spent : Double,
  multipliers : FixedArray[Double],
  w : PeriodScratch,
  curves : Array[FixedArray[Double]],
  marginals : Array[FixedArray[Double]],
  d : Int32,
) -> Unit {
  let source = draw.source
  let { max_lag, kpi_value, is_rf, .. } = source.spec
  let inside = w.inside
  let n = inside.length()
  let total = draw.channel_total(i)
  let alpha = draw.alpha[i]
  let ec = draw.ec[i]
  let mut big = 0.0
  if source.spec.is_straight(i) {
    let mut reached = 0.0
    for p, weight in draw.weights[i] {
      let x = source.media[i][p]
      if is_rf[i] {
        @transform.frequency_hill(
          source.frequency[i][p],
          source.log_frequency[i][p],
          ec,
          draw.slope[i],
          w.g,
        )
      } else {
        w.g.fill(1.0)
      }
      for s in 0..<n {
        w.scaled[s] = x[s] * w.g[s]
      }
      @transform.adstock(w.scaled, alpha, max_lag, w.a)
      big += weight * @num.sum(w.a)
      for s in 0..<n {
        w.scaled[s] = if inside[s] { x[s] * w.g[s] } else { 0.0 }
      }
      @transform.adstock(w.scaled, alpha, max_lag, w.a_in)
      reached += weight * @num.sum(w.a_in)
    }
    for j, m in multipliers {
      curves[j][d] = total * m * reached / big
      marginals[j][d] = total * reached / big * kpi_value / spent
    }
    return
  }
  let mut zero = 0.0
  // Until the last loop `curves` and `marginals` hold the sums over the series.
  for j in 0..<multipliers.length() {
    curves[j][d] = 0.0
    marginals[j][d] = 0.0
  }
  for p, weight in draw.weights[i] {
    let x = source.media[i][p]
    for s in 0..<n {
      w.held[s] = if inside[s] { 0.0 } else { x[s] }
      w.part[s] = if inside[s] { x[s] } else { 0.0 }
    }
    @transform.adstock(x, alpha, max_lag, w.full)
    @transform.adstock(w.held, alpha, max_lag, w.a_out)
    @transform.adstock(w.part, alpha, max_lag, w.a_in)
    let present = saturated_sum(w.full, 1.0, ec)
    big += weight * present
    zero += weight * saturated_sum(w.a_out, 1.0, ec)
    for j, m in multipliers {
      let a = if m == 1.0 {
        w.full
      } else {
        for s in 0..<n {
          w.scaled[s] = if inside[s] { m * x[s] } else { x[s] }
        }
        @transform.adstock(w.scaled, alpha, max_lag, w.a)
        w.a
      }
      curves[j][d] += weight *
        (if m == 1.0 { present } else { saturated_sum(a, 1.0, ec) })
      let mut slope = 0.0
      for s in 0..<a.length() {
        let den = a[s] + ec
        slope += ec * w.a_in[s] / (den * den)
      }
      marginals[j][d] += weight * slope
    }
  }
  for j in 0..<multipliers.length() {
    curves[j][d] = total * (curves[j][d] - zero) / big
    marginals[j][d] = total * marginals[j][d] / big * kpi_value / spent
  }
}

///|
/// The `PeriodCurve` of each channel with spend in the set `periods` (MODEL.md "Response curves
/// over periods"): its variable times `m` in the set against 0 there. `spend` is each channel's spend
/// in the country, as the data has it. Raises `PeriodSet` (-1 for an empty set) and `Multiplier`.
pub fn period_curves(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  spend : Array[FixedArray[Double]],
  periods : Array[Int32],
  multipliers : FixedArray[Double],
) -> Array[PeriodCurve] raise {
  let source = Source::new(model)
  let t = source.n_times
  let inside = period_set(t, periods, multipliers)
  let n = draws.length()
  let k = multipliers.length()
  let w = PeriodScratch::new(inside, source.spec.history)
  let read = draws.map(theta => source.draw(theta))
  let out = []
  for i in 0..<source.n_channels() {
    guard period_channel(source, spend, inside, i) is Some((spent, boundary)) else {
      continue
    }
    let curves = Array::makei(k, _ => FixedArray::make(n, 0.0))
    let marginals = Array::makei(k, _ => FixedArray::make(n, 0.0))
    for d, draw in read {
      period_draw(draw, i, spent, multipliers, w, curves, marginals, d)
    }
    out.push({
      channel: i,
      spend: spent,
      boundary,
      curve: curves.map(summarize),
      marginal: marginals.map(summarize),
    })
  }
  out
}

///|
/// The `PeriodTrial` of `multipliers`, one per channel of the model, over the set `periods`
/// (MODEL.md "Response curves over periods", "Trying amounts"). Raises as `period_curves`, and
/// `MultiplierCount`.
pub fn period_trial(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  spend : Array[FixedArray[Double]],
  periods : Array[Int32],
  multipliers : FixedArray[Double],
) -> PeriodTrial raise {
  let source = Source::new(model)
  let t = source.n_times
  let c = source.n_channels()
  guard multipliers.length() == c else {
    raise MultiplierCount(expected=c, got=multipliers.length())
  }
  let inside = period_set(t, periods, multipliers)
  let n = draws.length()
  let w = PeriodScratch::new(inside, source.spec.history)
  let read = draws.map(theta => source.draw(theta))
  let totals = FixedArray::make(n, 0.0)
  let mut present = 0.0
  let mut tried = 0.0
  let channels = []
  for i in 0..<c {
    guard period_channel(source, spend, inside, i) is Some((spent, boundary)) else {
      continue
    }
    let m = multipliers[i]
    present += spent
    tried += m * spent
    let at : FixedArray[Double] = [1.0, m]
    let curves = Array::makei(2, _ => FixedArray::make(n, 0.0))
    let marginals = Array::makei(2, _ => FixedArray::make(n, 0.0))
    for d, draw in read {
      period_draw(draw, i, spent, at, w, curves, marginals, d)
    }
    let change = FixedArray::makei(n, d => curves[1][d] - curves[0][d])
    for d in 0..<n {
      totals[d] += change[d]
    }
    channels.push({
      channel: i,
      spend: spent,
      boundary,
      multiplier: m,
      curve: summarize(curves[1]),
      change: summarize(change),
      marginal: summarize(marginals[1]),
    })
  }
  { channels, total: summarize(totals), spend: present, tried, }
}
