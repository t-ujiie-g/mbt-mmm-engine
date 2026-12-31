///|
/// A span of a run (MODEL.md "Results over a span"): its KPI over the recorded periods (NaN without
/// one), its spend, the baseline, what each mediator brings without the advertising (`own`) and, per
/// channel, its results there and those of its `parts` in a full funnel: direct, then per mediator.
pub struct SpanResults {
  first : Int32
  periods : Int32
  kpi : Double
  spend : FixedArray[Double]
  baseline : Summary
  own : Array[Summary]
  channels : Array[SpanChannel]
  parts : Array[Array[SpanChannel]]
}

///|
/// What a channel, or a part of its effect, did in a span: its contribution in it, the contribution
/// of its activity there, the ROI of that (NaN without spend) and its share of the span's KPI, both
/// over the recorded periods (NaN without one, or when that KPI is 0).
pub struct SpanChannel {
  contribution : Summary
  activity : Summary
  roi : Summary
  share : Summary
}

///|
/// The `SpanResults` of each of `ranges` (first period, number of periods) of `kpi` and `spend`, as
/// the data has them, summed over the geos for a model of geos (MODEL.md "Results over a span"), of
/// the total effects with `mediators`. Raises `Segment` for a span outside the data and `SeriesLength`.
pub fn spans(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  kpi : FixedArray[Double],
  spend : Array[FixedArray[Double]],
  ranges : Array[(Int32, Int32)],
  mediators~ : Array[Mediator] = [],
) -> Array[SpanResults] raise {
  let funnel = Funnel::new(draws, model, mediators)
  let outcome = funnel.sources[0]
  let kpi_value = outcome.spec.kpi_value
  let t = outcome.n_times
  let recorded = outcome.recorded
  let c = funnel.n_channels()
  let j_all = mediators.length()
  check_segments(ranges, t)
  check_series([kpi], 1, t)
  check_series(spend, c, t)
  let n = draws.length()
  let make = () => FixedArray::make(n, 0.0)
  let per_span = ranges.map(_ => {
    baseline: make(),
    own: Array::makei(j_all, _ => make()),
    within: Array::makei(c, _ => Array::makei(1 + j_all, _ => make())),
    shown: Array::makei(c, _ => Array::makei(1 + j_all, _ => make())),
    activity: Array::makei(c, _ => Array::makei(1 + j_all, _ => make())),
  })
  // Each path's variable with each span's periods at 0, the same in every draw.
  let paths = Array::makei(c, i => {
    funnel
    .paths(i)
    .map(path => {
      let source = funnel.sources[path.part]
      (path, ranges.map(span => source.without(path.channel, span)))
    })
  })
  let h = FixedArray::make(t, 0.0)
  for d in 0..<n {
    let draw = funnel.draw(d)
    let split = draw.decompose()
    for j, span in ranges {
      let kept = per_span[j]
      kept.baseline[d] = sum_over(split.baseline, span)
      for k, series in split.own {
        kept.own[k][d] = sum_over(series, span)
      }
      for i in 0..<c {
        for part, series in split.parts[i] {
          kept.within[i][part][d] = sum_over(series, span)
          kept.shown[i][part][d] = sum_over(series, span, among=recorded)
        }
      }
    }
    for i in 0..<c {
      for entry in paths[i] {
        let ({ part, channel, }, masked) = entry
        let one = draw.parts[part]
        let big = one.shape_sum(channel)
        let total = one.channel_total(channel)
        for j, held in masked {
          one.shape_with(channel, held, h)
          per_span[j].activity[i][part][d] = total *
            (big - one.over_periods(h)) /
            big
        }
      }
    }
  }
  ranges.mapi((j, span) => {
    let (first, days) = span
    let { baseline, own, within, shown, activity, } = per_span[j]
    let kpi_span = recorded_kpi(kpi, span, recorded)
    let shared = if kpi_span == 0.0 { @double.not_a_number } else { kpi_span }
    let spent = FixedArray::makei(c, i => sum_over(spend[i], span))
    let channel = (
      i : Int32,
      within : FixedArray[Double],
      shown : FixedArray[Double],
      activity : FixedArray[Double],
    ) => {
      contribution: summarize(within),
      activity: summarize(activity),
      roi: summarize(returns(activity, kpi_value, spent[i])),
      share: summarize(shown.map(x => x / shared)),
    }
    {
      first,
      periods: days,
      kpi: kpi_span,
      spend: spent,
      baseline: summarize(baseline),
      own: own.map(summarize),
      channels: Array::makei(c, i => {
        channel(i, sum_of(within[i]), sum_of(shown[i]), sum_of(activity[i]))
      }),
      parts: if j_all == 0 {
        []
      } else {
        Array::makei(c, i => {
          within[i].mapi((part, series) => {
            channel(i, series, shown[i][part], activity[i][part])
          })
        })
      },
    }
  })
}

///|
/// What a span keeps of every draw: `within`, `shown` (of it, what the recorded periods have) and
/// `activity` channel by part.
priv struct SpanDraws {
  baseline : FixedArray[Double]
  own : Array[FixedArray[Double]]
  within : Array[Array[FixedArray[Double]]]
  shown : Array[Array[FixedArray[Double]]]
  activity : Array[Array[FixedArray[Double]]]
}

///|
/// Raises `Segment` for a segment (first period, number of periods) that is empty
/// or not within `n` periods.
fn check_segments(
  segments : Array[(Int32, Int32)],
  n : Int32,
) -> Unit raise PlanError {
  for segment in segments {
    let (first, days) = segment
    guard days >= 1 && first >= 0 && days <= n - first else {
      raise Segment(first~, days~)
    }
  }
}

///|
/// The first `n` series are there and have `t` periods.
fn check_series(
  series : Array[FixedArray[Double]],
  n : Int32,
  t : Int32,
) -> Unit raise PlanError {
  guard series.length() >= n else {
    raise SeriesLength(expected=n, got=series.length())
  }
  for x in series[:n] {
    guard x.length() == t else {
      raise SeriesLength(expected=t, got=x.length())
    }
  }
}

///|
/// The sum of `x` over the periods of `span` (first period, number of periods), or over those of them
/// `among` says when it is given.
fn sum_over(
  x : FixedArray[Double],
  span : (Int32, Int32),
  among~ : FixedArray[Bool] = [],
) -> Double {
  let (first, days) = span
  let mut total = 0.0
  for s in first..<(first + days) {
    if among.is_empty() || among[s] {
      total += x[s]
    }
  }
  total
}

///|
/// The KPI over the `recorded` periods of `span`, NaN when it has none.
fn recorded_kpi(
  kpi : FixedArray[Double],
  span : (Int32, Int32),
  recorded : FixedArray[Bool],
) -> Double {
  let (first, days) = span
  guard recorded[first:first + days].iter().any(known => known) else {
    return @double.not_a_number
  }
  sum_over(kpi, span, among=recorded)
}

///|
/// The variable of channel `i` with the periods of `span` at 0.
fn Source::without(
  self : Source,
  i : Int32,
  span : (Int32, Int32),
) -> Array[FixedArray[Double]] {
  let (first, days) = span
  let from = self.spec.history + first
  self.media[i].map(x => {
    x.mapi((s, value) => if s >= from && s < from + days { 0.0 } else { value })
  })
}
