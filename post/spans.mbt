///|
/// What a run says about one span of its periods (MODEL.md "Results over a
/// span"): its first period and its number of periods, its KPI and each channel's
/// spend in it, and summarised over the draws the baseline in it and per
/// channel the contribution in it, the contribution of its activity, its ROI
/// and its share of the span's KPI.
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
/// What the unconstrained `draws` of a model of `data` say about each of
/// `ranges` (first period, number of periods) of its `kpi` and `spend` (one
/// series per channel, as the data has them) (MODEL.md "Results over a
/// span"). Raises `Segment` for a span that is empty or reaches outside the
/// data.
pub fn spans(
  draws : Array[FixedArray[Double]],
  data : @model.ModelData,
  kpi : FixedArray[Double],
  spend : Array[FixedArray[Double]],
  ranges : Array[(Int32, Int32)],
) -> Array[SpanResults] raise {
  let t = data.n_times()
  let c = data.n_channels()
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
      FixedArray::makei(t, s => {
        if s >= first && s < first + days {
          0.0
        } else {
          data.media[i][s]
        }
      })
    })
  })
  for d, theta in draws {
    let params = @model.constrain(theta, data)
    let parts = decompose(params, data)
    for j, span in ranges {
      let (first, days) = span
      baselines[j][d] = sum_over(parts.baseline, first, first + days)
    }
    for i in 0..<c {
      channel_shape(params, data, i, h)
      let big = sum_over(h, 0, t)
      let total = channel_total(params, data, i)
      let (f, log_f) = if data.is_rf[i] {
        (data.frequency[i], data.log_frequency[i])
      } else {
        ([], [])
      }
      for j, span in ranges {
        let (first, days) = span
        within[j][i][d] = sum_over(parts.contributions[i], first, first + days)
        shape_of(params, data, i, masked[i][j], f, log_f, held)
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
              activity[j][i][d] * data.kpi_value / spent[i]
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
