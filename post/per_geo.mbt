///|
/// What a run of geos says about one of them over a span (MODEL.md "Results per geo"): its KPI over
/// the recorded periods (NaN without one), its baseline, what each mediator brings there without the
/// advertising (`own`) and its `channels`.
pub struct GeoResults {
  kpi : Double
  baseline : Summary
  own : Array[Summary]
  channels : Array[GeoChannel]
}

///|
/// What a channel did in a geo over a span: its spend (NaN for a national channel), its contribution,
/// that of its activity there, the ROI of that and the share of the draws in which the ROI is `above`
/// the country's, both NaN without spend. `whole` is what its activity over all the data brought
/// there, whatever the span: its label reads it.
pub struct GeoChannel {
  spend : Double
  contribution : Summary
  activity : Summary
  whole : Summary
  roi : Summary
  above : Double
}

///|
/// The `GeoResults` of each geo of `model` over `span` (first period, number of periods), of the total
/// effects with `mediators`: `kpi` and `spend` are the data's, a row per geo or one for the country of a
/// national channel. Raises `Segment` for a span outside the data and `SeriesLength`.
pub fn geo_results(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  kpi : Array[FixedArray[Double]],
  spend : Array[@model.GeoSeries],
  span : (Int32, Int32),
  mediators~ : Array[Mediator] = [],
) -> Array[GeoResults] raise {
  let funnel = Funnel::new(draws, model, mediators)
  let outcome = funnel.sources[0]
  let c = funnel.n_channels()
  let t = outcome.n_times
  check_segments([span], t)
  check_series(kpi, outcome.population.length(), t)
  let spent = outcome.spent_in(spend, c, span)
  let kept = GeoDraws::new(funnel, span)
  for d in 0..<draws.length() {
    let { parts, .. } = funnel.draw(d)
    parts[0].add_baselines(span, kept.baseline, d)
    for i in 0..<c {
      kept.add_direct(parts[0], i, d)
    }
    for j in 0..<mediators.length() {
      kept.add_mediator(parts, j, d)
    }
  }
  let { baseline, own, within, activity, whole, .. } = kept
  let country = activity.mapi((i, geos) => (sum_of(geos), @num.sum(spent[i])))
  kpi[:outcome.population.length()].mapi((g, sales) => {
    kpi: recorded_kpi(sales, span, outcome.recorded),
    baseline: summarize(baseline[g]),
    own: own.map(geos => summarize(geos[g])),
    channels: Array::makei(c, i => {
      spend: spent[i][g],
      contribution: summarize(within[i][g]),
      activity: summarize(activity[i][g]),
      whole: summarize(whole[i][g]),
      roi: summarize(
        returns(activity[i][g], outcome.spec.kpi_value, spent[i][g]),
      ),
      above: share_above((activity[i][g], spent[i][g]), country[i]),
    }),
  })
}

///|
/// The spend of each of the first `c` channels in each geo over `span`, NaN for a national channel.
fn Source::spent_in(
  self : Source,
  spend : Array[@model.GeoSeries],
  c : Int32,
  span : (Int32, Int32),
) -> Array[FixedArray[Double]] raise PlanError {
  let g_all = self.population.length()
  guard spend.length() >= c else {
    raise SeriesLength(expected=c, got=spend.length())
  }
  Array::makei(c, i => {
    let expected = self.media[i].length()
    match spend[i] {
      PerGeo(rows) => {
        guard rows.length() == expected else {
          raise SeriesLength(expected~, got=rows.length())
        }
        check_series(rows, g_all, self.n_times)
        FixedArray::makei(g_all, g => sum_over(rows[g], span))
      }
      Nationwide(row) => {
        guard expected == 1 else { raise SeriesLength(expected~, got=1) }
        check_series([row], 1, self.n_times)
        FixedArray::make(g_all, @double.not_a_number)
      }
    }
  })
}

///|
/// What `geo_results` keeps of every draw, a value per draw by geo: the `baseline`, by mediator what
/// it brings by itself (`own`), and by channel its contribution `within` the span and what its
/// `activity` in the span and over the `whole` data brought.
priv struct GeoDraws {
  funnel : Funnel
  span : (Int32, Int32)
  held : Array[Array[Held]]
  held_whole : Array[Array[Held]]
  baseline : Array[FixedArray[Double]]
  own : Array[Array[FixedArray[Double]]]
  within : Array[Array[FixedArray[Double]]]
  activity : Array[Array[FixedArray[Double]]]
  whole : Array[Array[FixedArray[Double]]]
}

///|
fn GeoDraws::new(funnel : Funnel, span : (Int32, Int32)) -> GeoDraws {
  let { sources, draws, mediators, } = funnel
  let per_geo = () => {
    sources[0].population.map(_ => FixedArray::make(draws.length(), 0.0))
    |> Array::from_fixed_array
  }
  let per_channel = () => Array::makei(funnel.n_channels(), _ => per_geo())
  let held = span => {
    sources.map(source => {
      Array::makei(source.n_channels(), i => source.held(i, span))
    })
  }
  {
    funnel,
    span,
    held: held(span),
    held_whole: held((0, sources[0].n_times)),
    baseline: per_geo(),
    own: mediators.map(_ => per_geo()),
    within: per_channel(),
    activity: per_channel(),
    whole: per_channel(),
  }
}

///|
/// Keeps what channel `i` does directly in draw `d`, `draw` of the outcome's model.
fn GeoDraws::add_direct(
  self : GeoDraws,
  draw : Draw,
  i : Int32,
  d : Int32,
) -> Unit {
  let shapes = draw.geo_shapes(i)
  let gain = draw.channel_total(i) / draw.sum_of_geos(shapes)
  let brought = draw.lost(i, shapes, self.held[0][i])
  let whole = draw.lost(i, shapes, self.held_whole[0][i])
  for g, h in shapes {
    self.within[i][g][d] = gain * sum_over(h, self.span)
    self.activity[i][g][d] = gain * brought[g]
    self.whole[i][g][d] = gain * whole[g]
  }
}

///|
/// Keeps what mediator `j` brings in draw `d`, `parts` of every model: what a channel moves is the
/// channel's, the rest the mediator's own. A mediator with one series is spread as its effect is.
fn GeoDraws::add_mediator(
  self : GeoDraws,
  parts : Array[Draw],
  j : Int32,
  d : Int32,
) -> Unit {
  let outcome = parts[0]
  let its = parts[1 + j]
  let i = self.funnel.n_channels() + j
  let own = self.own[j]
  let shapes = outcome.geo_shapes(i)
  let gain = outcome.channel_total(i) / outcome.sum_of_geos(shapes)
  for g, h in shapes {
    own[g][d] = gain * sum_over(h, self.span)
  }
  let carried = FixedArray::make(its.source.n_times, 0.0)
  for k, moved in self.funnel.mediators[j].moved_by {
    let shapes = its.geo_shapes(k)
    let gain = its.channel_total(k) / its.sum_of_geos(shapes)
    let brought = its.lost(k, shapes, self.held[1 + j][k])
    let whole = its.lost(k, shapes, self.held_whole[1 + j][k])
    let one = shapes.length() < own.length()
    for g in 0..<own.length() {
      let s = if one { 0 } else { g }
      let part = if one { gain * outcome.part_of(i, g) } else { gain }
      outcome.carry(i, shapes[s], carried)
      let through = part * sum_over(carried, self.span)
      self.within[moved][g][d] += through
      own[g][d] -= through
      self.activity[moved][g][d] += part * brought[s]
      self.whole[moved][g][d] += part * whole[s]
    }
  }
}

///|
/// The share of the draws in which `geo`, what it brought in each draw and its spend, returns more
/// per unit of spend than `country`, the geos together: NaN without spend, and with all of it.
fn share_above(
  geo : (FixedArray[Double], Double),
  country : (FixedArray[Double], Double),
) -> Double {
  let (activity, spent) = geo
  let (together, total) = country
  guard spent > 0.0 && spent < total else { return @double.not_a_number }
  let mut above = 0
  for d, brought in activity {
    if brought * total > together[d] * spent {
      above += 1
    }
  }
  above.to_double() / together.length().to_double()
}

///|
/// A channel's series around a span (first period, number of periods) with its variable at 0 there:
/// only the first periods of the span and as many after it differ from a shape of 0 in the span and as
/// it was outside, up to `max_lag` of each (`inside`, `after`).
priv struct Held {
  span : (Int32, Int32)
  inside : Int32
  after : Int32
  media : Array[FixedArray[Double]]
  frequency : Array[FixedArray[Double]]
  log_frequency : Array[FixedArray[Double]]
}

///|
/// The `Held` of channel `i` over `span`: `max_lag` periods before it, `inside` at 0, `after` past it.
fn Source::held(self : Source, i : Int32, span : (Int32, Int32)) -> Held {
  let { max_lag, history, is_rf, .. } = self.spec
  let (first, days) = span
  let least = (a : Int32, b : Int32) => if a < b { a } else { b }
  let inside = least(days, max_lag)
  let after = least(max_lag, self.n_times - first - days)
  let from = history + first
  let before = least(max_lag, from)
  let cut = (rows : Array[FixedArray[Double]]) => {
    rows.map(x => {
      FixedArray::makei(before + inside + after, s => {
        if s < before {
          x[from - before + s]
        } else if s < before + inside {
          0.0
        } else {
          x[from + days + s - before - inside]
        }
      })
    })
  }
  {
    span,
    inside,
    after,
    media: cut(self.media[i]),
    frequency: if is_rf[i] {
      cut(self.frequency[i])
    } else {
      []
    },
    log_frequency: if is_rf[i] {
      cut(self.log_frequency[i])
    } else {
      []
    },
  }
}

///|
/// What the sum over the periods of each of `shapes`, the channel's in each geo, loses when its variable
/// is `held` at 0 in a span.
fn Draw::lost(
  self : Draw,
  channel : Int32,
  shapes : Array[FixedArray[Double]],
  held : Held,
) -> Array[Double] {
  let { span: (first, days), inside, after, media, .. } = held
  let around = self.geo_shapes_of(
    channel,
    media,
    held.frequency,
    held.log_frequency,
    inside + after,
  )
  let without = FixedArray::make(self.source.n_times, 0.0)
  shapes.mapi((g, h) => {
    h.blit_to(without, len=h.length())
    without.fill(0.0, start=first, end=first + days)
    around[g].blit_to(without, len=inside, dst_offset=first)
    around[g].blit_to(
      without,
      len=after,
      src_offset=inside,
      dst_offset=first + days,
    )
    self.over_periods(h) - self.over_periods(without)
  })
}

///|
/// The shape of channel `channel` in each geo over the data, whose sum over the geos is
/// `channel_shape`'s.
fn Draw::geo_shapes(self : Draw, channel : Int32) -> Array[FixedArray[Double]] {
  let { media, frequency, log_frequency, n_times, .. } = self.source
  self.geo_shapes_of(
    channel,
    media[channel],
    frequency[channel],
    log_frequency[channel],
    n_times,
  )
}

///|
/// The shape of channel `channel` in each geo in the last `n` periods of its series, as `shape_of`
/// has that of the country.
fn Draw::geo_shapes_of(
  self : Draw,
  channel : Int32,
  x : Array[FixedArray[Double]],
  f : Array[FixedArray[Double]],
  log_f : Array[FixedArray[Double]],
  n : Int32,
) -> Array[FixedArray[Double]] {
  let { people, spread, .. } = self
  let work = FixedArray::make(x[0].length(), 0.0)
  let shapes = x.mapi((p, _) => {
    let h = FixedArray::make(n, 0.0)
    self.series_shape(channel, p, x, f, log_f, work, h)
    h
  })
  Array::makei(people.length(), g => {
    let weight = people[g] * spread[channel][g]
    shapes[if shapes.length() == 1 { 0 } else { g }].map(h => weight * h)
  })
}

///|
/// The sum over the geos and the periods of `shapes`.
fn Draw::sum_of_geos(self : Draw, shapes : Array[FixedArray[Double]]) -> Double {
  shapes.fold(init=0.0, (sum, h) => sum + self.over_periods(h))
}

///|
/// The part of the effect of the national channel `i` that falls in geo `g`.
fn Draw::part_of(self : Draw, i : Int32, g : Int32) -> Double {
  self.people[g] * self.spread[i][g] / self.weights[i][0]
}

///|
/// Adds to draw `d` of `out`, geo by geo, the baseline of the geo over `span`.
fn Draw::add_baselines(
  self : Draw,
  span : (Int32, Int32),
  out : Array[FixedArray[Double]],
  d : Int32,
) -> Unit {
  let { shared, controls, .. } = self.source
  let (first, days) = span
  for s in first..<(first + days) {
    let common = self.common(shared, s)
    for g, sums in out {
      sums[d] += self.geo_baseline(g, common, controls, s)
    }
  }
}
