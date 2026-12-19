///|
/// The response curve of one channel over a set of periods (MODEL.md
/// "Response curves over periods"): the channel, its spend in the set `S_P`,
/// the end of the spend seen `b_P` (infinite when its variable is 0 in every
/// period of the set), and summarised over the draws, at each multiplier, the
/// curve and the next unit's return.
pub struct PeriodCurve {
  channel : Int32
  spend : Double
  boundary : Double
  curve : Array[Summary]
  marginal : Array[Summary]
}

///|
/// New amounts tried over a set of periods (MODEL.md "Response curves over
/// periods", "Trying amounts"): per channel with spend in the set its curve,
/// its change against the present spend and its next unit's return at its
/// multiplier, the total change, the changes summed draw by draw, and the
/// present and tried spend of those channels together, summed from the first.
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
  data : @model.ModelData,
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
  guard spent > 0.0 && data.spend_total[i] > 0.0 else { return None }
  let mut largest = 0.0
  let mut seen = 0.0
  for s, v in data.media[i] {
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
/// The work arrays of `period_draw`, made once for a model of `t` periods.
priv struct PeriodScratch {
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
fn PeriodScratch::new(t : Int32) -> PeriodScratch {
  {
    a: FixedArray::make(t, 0.0),
    a_out: FixedArray::make(t, 0.0),
    a_in: FixedArray::make(t, 0.0),
    scaled: FixedArray::make(t, 0.0),
    g: FixedArray::make(t, 0.0),
    held: FixedArray::make(t, 0.0),
    part: FixedArray::make(t, 0.0),
    full: FixedArray::make(t, 0.0),
  }
}

///|
/// At one draw, channel `i`'s curve over the set and its next unit's return
/// at each of `multipliers`, written into `curves[j]` and `marginals[j]` at
/// `d`. At a multiplier of 1 the variable is the data's, so the full run is
/// used again. The shape is written out here rather than through `shape_of`,
/// which allocates, as it runs for every draw, channel and multiplier.
fn period_draw(
  params : @model.Params,
  data : @model.ModelData,
  i : Int32,
  inside : FixedArray[Bool],
  spent : Double,
  multipliers : FixedArray[Double],
  w : PeriodScratch,
  curves : Array[FixedArray[Double]],
  marginals : Array[FixedArray[Double]],
  d : Int32,
) -> Unit {
  let t = inside.length()
  let x = data.media[i]
  let total = channel_total(params, data, i)
  let alpha = params.alpha[i]
  let ec = params.ec[i]
  if data.is_rf[i] {
    @transform.frequency_hill(
      data.frequency[i],
      data.log_frequency[i],
      ec,
      params.slope[i],
      w.g,
    )
    for s in 0..<t {
      w.scaled[s] = x[s] * w.g[s]
    }
    @transform.adstock(w.scaled, alpha, data.max_lag, w.a)
    let big = @num.sum(w.a)
    for s in 0..<t {
      w.scaled[s] = if inside[s] { x[s] * w.g[s] } else { 0.0 }
    }
    @transform.adstock(w.scaled, alpha, data.max_lag, w.a_in)
    let reached = @num.sum(w.a_in)
    for j, m in multipliers {
      curves[j][d] = total * m * reached / big
      marginals[j][d] = total * reached / big * data.kpi_value / spent
    }
    return
  }
  for s in 0..<t {
    w.held[s] = if inside[s] { 0.0 } else { x[s] }
    w.part[s] = if inside[s] { x[s] } else { 0.0 }
  }
  @transform.adstock(x, alpha, data.max_lag, w.full)
  let big = saturated_sum(w.full, 1.0, ec)
  @transform.adstock(w.held, alpha, data.max_lag, w.a_out)
  @transform.adstock(w.part, alpha, data.max_lag, w.a_in)
  let zero = saturated_sum(w.a_out, 1.0, ec)
  for j, m in multipliers {
    let a = if m == 1.0 {
      w.full
    } else {
      for s in 0..<t {
        w.scaled[s] = if inside[s] { m * x[s] } else { x[s] }
      }
      @transform.adstock(w.scaled, alpha, data.max_lag, w.a)
      w.a
    }
    let at = if m == 1.0 { big } else { saturated_sum(a, 1.0, ec) }
    curves[j][d] = total * (at - zero) / big
    let mut slope = 0.0
    for s in 0..<t {
      let den = a[s] + ec
      slope += ec * w.a_in[s] / (den * den)
    }
    marginals[j][d] = total * slope / big * data.kpi_value / spent
  }
}

///|
/// The response curve of each channel with spend in the set `periods` of a
/// model of `data`, over its unconstrained `draws`, at each of `multipliers`
/// (MODEL.md "Response curves over periods"): its variable multiplied by `m`
/// in the periods of the set and kept elsewhere, against the same with it at
/// 0 in them. `spend` is each channel's spend as the data has it, `T` values
/// per channel of the model. A channel
/// without spend in the set, or without spend at all, is left out. Raises
/// `PeriodSet` for a set that is empty (with -1) or holds a period outside the
/// data, and `Multiplier` for a multiplier below 0 or not finite.
pub fn period_curves(
  draws : Array[FixedArray[Double]],
  data : @model.ModelData,
  spend : Array[FixedArray[Double]],
  periods : Array[Int32],
  multipliers : FixedArray[Double],
) -> Array[PeriodCurve] raise {
  let t = data.n_times()
  let inside = period_set(t, periods, multipliers)
  let n = draws.length()
  let k = multipliers.length()
  let w = PeriodScratch::new(t)
  let params = constrained(draws, data)
  let out = []
  for i in 0..<data.n_channels() {
    guard period_channel(data, spend, inside, i) is Some((spent, boundary)) else {
      continue
    }
    let curves = Array::makei(k, _ => FixedArray::make(n, 0.0))
    let marginals = Array::makei(k, _ => FixedArray::make(n, 0.0))
    for d, p in params {
      period_draw(
        p, data, i, inside, spent, multipliers, w, curves, marginals, d,
      )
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
/// New amounts tried over the set `periods` of a model of `data`, over its
/// unconstrained `draws` (MODEL.md "Response curves over periods", "Trying
/// amounts"): `multipliers` holds one multiplier per channel of the model.
/// Per channel with spend in the set its curve, its change against the
/// present spend and its next unit's return at its multiplier; the total
/// change sums the changes of the channels, in their order, draw by draw.
/// Raises as `period_curves`, and `MultiplierCount` when `multipliers` is not
/// one per channel.
pub fn period_trial(
  draws : Array[FixedArray[Double]],
  data : @model.ModelData,
  spend : Array[FixedArray[Double]],
  periods : Array[Int32],
  multipliers : FixedArray[Double],
) -> PeriodTrial raise {
  let t = data.n_times()
  let c = data.n_channels()
  guard multipliers.length() == c else {
    raise MultiplierCount(expected=c, got=multipliers.length())
  }
  let inside = period_set(t, periods, multipliers)
  let n = draws.length()
  let w = PeriodScratch::new(t)
  let params = constrained(draws, data)
  let totals = FixedArray::make(n, 0.0)
  let mut present = 0.0
  let mut tried = 0.0
  let channels = []
  for i in 0..<c {
    guard period_channel(data, spend, inside, i) is Some((spent, boundary)) else {
      continue
    }
    let m = multipliers[i]
    present += spent
    tried += m * spent
    let at : FixedArray[Double] = [1.0, m]
    let curves = Array::makei(2, _ => FixedArray::make(n, 0.0))
    let marginals = Array::makei(2, _ => FixedArray::make(n, 0.0))
    for d, p in params {
      period_draw(p, data, i, inside, spent, at, w, curves, marginals, d)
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

///|
/// The parameters of each of `draws`, constrained once for every channel.
fn constrained(
  draws : Array[FixedArray[Double]],
  data : @model.ModelData,
) -> Array[@model.Params] raise {
  let out = []
  for theta in draws {
    out.push(@model.constrain(theta, data))
  }
  out
}
