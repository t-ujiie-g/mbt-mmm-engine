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
/// the country's, both NaN without spend.
pub struct GeoChannel {
  spend : Double
  contribution : Summary
  activity : Summary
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
  let g_all = outcome.population.length()
  let c = funnel.n_channels()
  let t = outcome.n_times
  check_segments([span], t)
  check_series(kpi, g_all, t)
  guard spend.length() >= c else {
    raise SeriesLength(expected=c, got=spend.length())
  }
  let spent = Array::makei(c, i => {
    let expected = outcome.media[i].length()
    match spend[i] {
      PerGeo(rows) => {
        guard rows.length() == expected else {
          raise SeriesLength(expected~, got=rows.length())
        }
        check_series(rows, g_all, t)
        FixedArray::makei(g_all, g => sum_over(rows[g], span))
      }
      Nationwide(row) => {
        guard expected == 1 else { raise SeriesLength(expected~, got=1) }
        check_series([row], 1, t)
        FixedArray::make(g_all, @double.not_a_number)
      }
    }
  })
  let n = draws.length()
  let per_geo = () => Array::makei(g_all, _ => FixedArray::make(n, 0.0))
  let baseline = per_geo()
  let own = mediators.map(_ => per_geo())
  let within = Array::makei(c, _ => per_geo())
  let activity = Array::makei(c, _ => per_geo())
  let without = funnel.sources.map(source => {
    Array::makei(source.n_channels(), i => source.without(i, span))
  })
  for d in 0..<n {
    let { parts, .. } = funnel.draw(d)
    let draw = parts[0]
    draw.add_baselines(span, baseline, d)
    for i in 0..<c {
      let shapes = draw.geo_shapes(i, outcome.media[i])
      let held = draw.geo_shapes(i, without[0][i])
      let gain = draw.channel_total(i) / draw.sum_of_geos(shapes)
      for g, h in shapes {
        within[i][g][d] = gain * sum_over(h, span)
        activity[i][g][d] = gain *
          (draw.over_periods(h) - draw.over_periods(held[g]))
      }
    }
    for j, mediator in mediators {
      let i = c + j
      let shapes = draw.geo_shapes(i, outcome.media[i])
      let gain = draw.channel_total(i) / draw.sum_of_geos(shapes)
      for g, h in shapes {
        own[j][g][d] = gain * sum_over(h, span)
      }
      let its = parts[1 + j]
      let carried = FixedArray::make(t, 0.0)
      for k, moved in mediator.moved_by {
        let shapes = its.geo_shapes(k, its.source.media[k])
        let held = its.geo_shapes(k, without[1 + j][k])
        let gain = its.channel_total(k) / its.sum_of_geos(shapes)
        // A mediator with one series for the country is spread over the geos as its effect is.
        let one = shapes.length() < g_all
        for g in 0..<g_all {
          let s = if one { 0 } else { g }
          let part = if one { gain * draw.part_of(i, g) } else { gain }
          draw.carry(i, shapes[s], carried)
          let through = part * sum_over(carried, span)
          within[moved][g][d] += through
          own[j][g][d] -= through
          activity[moved][g][d] += part *
            (its.over_periods(shapes[s]) - its.over_periods(held[s]))
        }
      }
    }
  }
  let country = activity.mapi((i, geos) => (sum_of(geos), @num.sum(spent[i])))
  Array::makei(g_all, g => {
    kpi: recorded_kpi(kpi[g], span, outcome.recorded),
    baseline: summarize(baseline[g]),
    own: own.map(series => summarize(series[g])),
    channels: Array::makei(c, i => {
      spend: spent[i][g],
      contribution: summarize(within[i][g]),
      activity: summarize(activity[i][g]),
      roi: summarize(
        returns(activity[i][g], outcome.spec.kpi_value, spent[i][g]),
      ),
      above: share_above((activity[i][g], spent[i][g]), country[i]),
    }),
  })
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
/// The shape of channel `channel` in each geo, whose sum over the geos is `shape_with`'s, when the
/// variable of its series is `x`.
fn Draw::geo_shapes(
  self : Draw,
  channel : Int32,
  x : Array[FixedArray[Double]],
) -> Array[FixedArray[Double]] {
  let { frequency, log_frequency, n_times, .. } = self.source
  let (f, log_f) = (frequency[channel], log_frequency[channel])
  self.geo_shapes_of(channel, x, f, log_f, n_times)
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
