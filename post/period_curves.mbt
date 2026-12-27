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
/// What the channels with spend in a set of periods bring together (MODEL.md "Response curves over
/// periods", "Totals"): `S_P`, `b_P` and, per multiplier of that spend, the total over the same at
/// 0, the total per unit of spend (NaN at 0) and the next unit's return.
pub struct PeriodTotals {
  channels : Array[Int32]
  spend : Double
  boundary : Double
  total : Array[Summary]
  roas : Array[Summary]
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
/// The channels with spend in the set `inside`, each with that spend and the end of the spend seen.
fn Funnel::paid(
  self : Funnel,
  spend : Array[FixedArray[Double]],
  inside : FixedArray[Bool],
) -> Array[(Int32, Double, Double)] raise {
  let outcome = self.sources[0]
  check_series(spend, self.n_channels(), outcome.n_times)
  let found = []
  for i in 0..<self.n_channels() {
    if period_channel(outcome, spend, inside, i) is Some((spent, boundary)) {
      found.push((i, spent, boundary))
    }
  }
  found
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
  Some((spent, seen_up_to(source, inside, i)))
}

///|
/// The end of the spend seen of channel `i` in the set: the multiplier that brings its largest
/// variable there to the largest of the data, infinite when its variable is 0 throughout the set.
fn seen_up_to(source : Source, inside : FixedArray[Bool], i : Int32) -> Double {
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
  if seen > 0.0 {
    largest / seen
  } else {
    @double.infinity
  }
}

///|
/// The set of periods as a mask over a channel's series, which starts before the KPI, and the work
/// arrays of `period_draw`: `scaled`, `g`, `held` and `part` as long as the series, the rest one
/// value a period of the KPI. `curve` and `slope` are what it gives, a value per multiplier.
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
  curve : FixedArray[Double]
  slope : FixedArray[Double]
}

///|
fn PeriodScratch::new(
  inside : FixedArray[Bool],
  history : Int32,
  n_multipliers : Int32,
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
    curve: FixedArray::make(n_multipliers, 0.0),
    slope: FixedArray::make(n_multipliers, 0.0),
  }
}

///|
/// At one draw, channel `i`'s curve and its slope at each of `multipliers`, into `w.curve` and
/// `w.slope`. The shape is written out here because `shape_of` allocates, and this runs for every
/// draw, channel, geo and multiplier.
fn period_draw(
  draw : Draw,
  i : Int32,
  multipliers : FixedArray[Double],
  w : PeriodScratch,
) -> Unit {
  let source = draw.source
  let { max_lag, is_rf, .. } = source.spec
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
      big += weight * draw.over_periods(w.a)
      for s in 0..<n {
        w.scaled[s] = if inside[s] { x[s] * w.g[s] } else { 0.0 }
      }
      @transform.adstock(w.scaled, alpha, max_lag, w.a_in)
      reached += weight * draw.over_periods(w.a_in)
    }
    for j, m in multipliers {
      w.curve[j] = total * m * reached / big
      w.slope[j] = total * reached / big
    }
    return
  }
  let mut zero = 0.0
  // Until the last loop `w.curve` and `w.slope` hold the sums over the series.
  w.curve.fill(0.0)
  w.slope.fill(0.0)
  for p, weight in draw.weights[i] {
    let x = source.media[i][p]
    for s in 0..<n {
      w.held[s] = if inside[s] { 0.0 } else { x[s] }
      w.part[s] = if inside[s] { x[s] } else { 0.0 }
    }
    @transform.adstock(x, alpha, max_lag, w.full)
    @transform.adstock(w.held, alpha, max_lag, w.a_out)
    @transform.adstock(w.part, alpha, max_lag, w.a_in)
    let present = saturated_sum(w.full, 1.0, ec, draw.tail)
    big += weight * present
    zero += weight * saturated_sum(w.a_out, 1.0, ec, draw.tail)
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
      w.curve[j] += weight *
        (if m == 1.0 { present } else { saturated_sum(a, 1.0, ec, draw.tail) })
      w.slope[j] += weight * draw.slope_sum(a, w.a_in, ec)
    }
  }
  for j in 0..<multipliers.length() {
    w.curve[j] = total * (w.curve[j] - zero) / big
    w.slope[j] = total * w.slope[j] / big
  }
}

///|
/// Channel `i`'s curve over the set `inside` and its slope at each of `multipliers` as a return on
/// `spent`, each multiplier by draw, over all its ways to the KPI.
fn Funnel::over_set(
  self : Funnel,
  read : Array[FunnelDraw],
  i : Int32,
  inside : FixedArray[Bool],
  spent : Double,
  multipliers : FixedArray[Double],
) -> (Array[FixedArray[Double]], Array[FixedArray[Double]]) {
  let k = multipliers.length()
  let curves = Array::makei(k, _ => FixedArray::make(read.length(), 0.0))
  let slopes = Array::makei(k, _ => FixedArray::make(read.length(), 0.0))
  for path in self.paths(i) {
    let w = PeriodScratch::new(inside, self.sources[path.part].spec.history, k)
    for d, draw in read {
      period_draw(draw.parts[path.part], path.channel, multipliers, w)
      for j in 0..<k {
        curves[j][d] += w.curve[j]
        slopes[j][d] += w.slope[j]
      }
    }
  }
  let kpi_value = self.sources[0].spec.kpi_value
  (curves, slopes.map(slope => returns(slope, kpi_value, spent)))
}

///|
/// The `PeriodCurve` of each channel with spend in the set `periods` (MODEL.md "Response curves
/// over periods"), of its total effect with `mediators`. `spend` is each channel's spend in the
/// country, as the data has it. Raises `PeriodSet` (-1 for an empty set), `Multiplier` and `SeriesLength`.
pub fn period_curves(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  spend : Array[FixedArray[Double]],
  periods : Array[Int32],
  multipliers : FixedArray[Double],
  mediators~ : Array[Mediator] = [],
) -> Array[PeriodCurve] raise {
  let funnel = Funnel::new(draws, model, mediators)
  let inside = period_set(funnel.sources[0].n_times, periods, multipliers)
  let paid = funnel.paid(spend, inside)
  let read = funnel.read()
  let out = []
  for channel in paid {
    let (i, spent, boundary) = channel
    let (curves, marginals) = funnel.over_set(
      read, i, inside, spent, multipliers,
    )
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
/// The `PeriodTotals` of each of `sets` of periods, each by itself, summed draw by draw (MODEL.md
/// "Response curves over periods", "Totals"). Raises as `period_curves`.
pub fn period_totals(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  spend : Array[FixedArray[Double]],
  sets : Array[Array[Int32]],
  multipliers : FixedArray[Double],
  mediators~ : Array[Mediator] = [],
) -> Array[PeriodTotals] raise {
  let funnel = Funnel::new(draws, model, mediators)
  let { n_times, spec, .. } = funnel.sources[0]
  let paid_in = sets.map(periods => {
    let inside = period_set(n_times, periods, multipliers)
    (inside, funnel.paid(spend, inside))
  })
  let read = funnel.read()
  let out = []
  for set in paid_in {
    let (inside, paid) = set
    let mut spent = 0.0
    let mut boundary = if paid.is_empty() {
      @double.not_a_number
    } else {
      @double.infinity
    }
    for channel in paid {
      spent += channel.1
      if channel.2 < boundary {
        boundary = channel.2
      }
    }
    let start = if paid.is_empty() { @double.not_a_number } else { 0.0 }
    let none = _ => FixedArray::make(read.length(), start)
    let totals = Array::makei(multipliers.length(), none)
    let marginals = Array::makei(multipliers.length(), none)
    for channel in paid {
      let (curves, slopes) = funnel.over_set(
        read,
        channel.0,
        inside,
        spent,
        multipliers,
      )
      for j in 0..<multipliers.length() {
        for d in 0..<read.length() {
          totals[j][d] += curves[j][d]
          marginals[j][d] += slopes[j][d]
        }
      }
    }
    out.push({
      channels: paid.map(channel => channel.0),
      spend: spent,
      boundary,
      total: totals.map(summarize),
      roas: totals.mapi((j, total) => {
        summarize(returns(total, spec.kpi_value, multipliers[j] * spent))
      }),
      marginal: marginals.map(summarize),
    })
  }
  out
}

///|
/// The `PeriodTrial` of `multipliers`, one per channel of advertising, over the set `periods`
/// (MODEL.md "Response curves over periods", "Trying amounts"). Raises as `period_curves`, and
/// `MultiplierCount`.
pub fn period_trial(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  spend : Array[FixedArray[Double]],
  periods : Array[Int32],
  multipliers : FixedArray[Double],
  mediators~ : Array[Mediator] = [],
) -> PeriodTrial raise {
  let funnel = Funnel::new(draws, model, mediators)
  let c = funnel.n_channels()
  guard multipliers.length() == c else {
    raise MultiplierCount(expected=c, got=multipliers.length())
  }
  let inside = period_set(funnel.sources[0].n_times, periods, multipliers)
  let paid = funnel.paid(spend, inside)
  let n = draws.length()
  let read = funnel.read()
  let totals = FixedArray::make(n, 0.0)
  let mut present = 0.0
  let mut tried = 0.0
  let channels = []
  for channel in paid {
    let (i, spent, boundary) = channel
    let m = multipliers[i]
    present += spent
    tried += m * spent
    let (curves, marginals) = funnel.over_set(read, i, inside, spent, [1.0, m])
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
