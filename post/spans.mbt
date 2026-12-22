///|
/// What a run says about one span of its periods (MODEL.md "Results over a span"): its KPI and
/// spend, and summarised over the draws the baseline and per channel the contribution, the
/// contribution of its activity, its ROI and its share of the span's KPI.
pub struct SpanResults {
  first : Int32
  periods : Int32
  kpi : Double
  spend : FixedArray[Double]
  baseline : Summary
  contribution : Array[Summary]
  activity : Array[Summary]
  roi : Array[Summary]
  share : Array[Summary]
}

///|
/// The `SpanResults` of each of `ranges` (first period, number of periods) of `kpi` and `spend`, as
/// the data has them, summed over the geos for a model of geos (MODEL.md "Results over a span").
/// Raises `Segment` for a span that is empty or reaches outside the data.
pub fn spans(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  kpi : FixedArray[Double],
  spend : Array[FixedArray[Double]],
  ranges : Array[(Int32, Int32)],
) -> Array[SpanResults] raise {
  let source = Source::new(model)
  let t = source.n_times
  let c = source.n_channels()
  for span in ranges {
    let (first, days) = span
    guard days >= 1 && first >= 0 && days <= t - first else {
      raise Segment(first~, days~)
    }
  }
  let sum_over = (x : FixedArray[Double], first : Int32, last : Int32) => {
    let mut total = 0.0
    for s in first..<last {
      total += x[s]
    }
    total
  }
  let n = draws.length()
  let make = () => FixedArray::make(n, 0.0)
  let baselines = Array::makei(ranges.length(), _ => make())
  let within = Array::makei(ranges.length(), _ => Array::makei(c, _ => make()))
  let activity = Array::makei(ranges.length(), _ => Array::makei(c, _ => make()))
  let h = FixedArray::make(t, 0.0)
  let held = FixedArray::make(t, 0.0)
  // Each channel's variable with each span's periods at 0, the same in every draw.
  let masked = Array::makei(c, i => {
    ranges.map(span => {
      let (first, days) = span
      source.media[i].map(x => {
        let from = source.scales.history + first
        FixedArray::makei(x.length(), s => {
          if s >= from && s < from + days {
            0.0
          } else {
            x[s]
          }
        })
      })
    })
  })
  for d, theta in draws {
    let draw = source.draw(theta)
    let parts = draw.decompose()
    for j, span in ranges {
      let (first, days) = span
      baselines[j][d] = sum_over(parts.baseline, first, first + days)
    }
    for i in 0..<c {
      draw.channel_shape(i, h)
      let big = sum_over(h, 0, t)
      let total = draw.channel_total(i)
      for j, span in ranges {
        let (first, days) = span
        within[j][i][d] = sum_over(parts.contributions[i], first, first + days)
        draw.shape_with(i, masked[i][j], held)
        activity[j][i][d] = total * (big - sum_over(held, 0, t)) / big
      }
    }
  }
  ranges.mapi((j, span) => {
    let (first, days) = span
    let kpi_span = sum_over(kpi, first, first + days)
    let spent = FixedArray::makei(c, i => {
      sum_over(spend[i], first, first + days)
    })
    {
      first,
      periods: days,
      kpi: kpi_span,
      spend: spent,
      baseline: summarize(baselines[j]),
      contribution: within[j].map(summarize),
      activity: activity[j].map(summarize),
      roi: Array::makei(c, i => {
        summarize(
          FixedArray::makei(n, d => {
            if spent[i] > 0.0 {
              activity[j][i][d] * source.scales.kpi_value / spent[i]
            } else {
              @double.not_a_number
            }
          }),
        )
      }),
      share: within[j].map(series => {
        summarize(FixedArray::makei(n, d => series[d] / kpi_span))
      }),
    }
  })
}
