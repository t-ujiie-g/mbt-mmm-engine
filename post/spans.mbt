///|
/// What a run says about one span of its periods (MODEL.md "Results over a span"): its KPI and
/// spend, the baseline, what each mediator brings without the advertising (`own`) and per channel
/// its results there with, in a full funnel, those of its `parts`: direct, then per mediator.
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
/// of its activity there, the ROI of that (NaN without spend) and its share of the span's KPI.
pub struct SpanChannel {
  contribution : Summary
  activity : Summary
  roi : Summary
  share : Summary
}

///|
/// The `SpanResults` of each of `ranges` (first period, number of periods) of `kpi` and `spend`, as
/// the data has them, summed over the geos for a model of geos (MODEL.md "Results over a span"), of
/// the total effects with `mediators`. Raises `Segment` for a span that is empty or not in the data.
pub fn spans(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  kpi : FixedArray[Double],
  spend : Array[FixedArray[Double]],
  ranges : Array[(Int32, Int32)],
  mediators~ : Array[Mediator] = [],
) -> Array[SpanResults] raise {
  let funnel = Funnel::new(draws, model, mediators)
  let kpi_value = funnel.outcome.spec.kpi_value
  let t = funnel.outcome.n_times
  let c = funnel.n_channels()
  let j_all = mediators.length()
  for span in ranges {
    let (first, days) = span
    guard days >= 1 && first >= 0 && days <= t - first else {
      raise Segment(first~, days~)
    }
  }
  let n = draws.length()
  let make = () => FixedArray::make(n, 0.0)
  let per_span = ranges.map(_ => {
    baseline: make(),
    own: Array::makei(j_all, _ => make()),
    within: Array::makei(c, _ => Array::makei(1 + j_all, _ => make())),
    activity: Array::makei(c, _ => Array::makei(1 + j_all, _ => make())),
  })
  // Each path's variable with each span's periods at 0, the same in every draw.
  let paths = Array::makei(c, i => {
    funnel
    .paths(i)
    .map(path => {
      (path, ranges.map(span => path.source.without(path.channel, span)))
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
        }
      }
    }
    for i in 0..<c {
      for entry in paths[i] {
        let ({ part, channel, .. }, masked) = entry
        let one = draw.parts[part]
        let big = one.reach(channel)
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
    let { baseline, own, within, activity, } = per_span[j]
    let kpi_span = sum_over(kpi, span)
    let spent = FixedArray::makei(c, i => sum_over(spend[i], span))
    let channel = (
      i : Int32,
      within : FixedArray[Double],
      activity : FixedArray[Double],
    ) => {
      contribution: summarize(within),
      activity: summarize(activity),
      roi: summarize(returns(activity, kpi_value, spent[i])),
      share: summarize(within.map(x => x / kpi_span)),
    }
    {
      first,
      periods: days,
      kpi: kpi_span,
      spend: spent,
      baseline: summarize(baseline),
      own: own.map(summarize),
      channels: Array::makei(c, i => {
        channel(i, sum_of(within[i]), sum_of(activity[i]))
      }),
      parts: if j_all == 0 {
        []
      } else {
        Array::makei(c, i => {
          within[i].mapi((part, series) => channel(i, series, activity[i][part]))
        })
      },
    }
  })
}

///|
/// What a span keeps of every draw: `within` and `activity` channel by part.
priv struct SpanDraws {
  baseline : FixedArray[Double]
  own : Array[FixedArray[Double]]
  within : Array[Array[FixedArray[Double]]]
  activity : Array[Array[FixedArray[Double]]]
}

///|
/// The sum of `x` over the periods of `span` (first period, number of periods).
fn sum_over(x : FixedArray[Double], span : (Int32, Int32)) -> Double {
  let (first, days) = span
  let mut total = 0.0
  for s in first..<(first + days) {
    total += x[s]
  }
  total
}

///|
/// The sum of the `series`, value by value.
fn sum_of(series : Array[FixedArray[Double]]) -> FixedArray[Double] {
  let sum = FixedArray::make(series[0].length(), 0.0)
  for values in series {
    for s, x in values {
      sum[s] += x
    }
  }
  sum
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
