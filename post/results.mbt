///|
/// What a run reports about one channel, summarised over the draws: its total contribution, ROI and
/// marginal ROI (NaN without spend), contribution share, its response curve at each multiplier and,
/// in a full funnel, its `parts`: direct, then through each mediator.
pub struct ChannelResults {
  contribution : Summary
  roi : Summary
  share : Summary
  marginal_roi : Summary
  response_curve : Array[Summary]
  parts : Array[PartResults]
}

///|
/// A part of a channel's effect: its total contribution, its ROI (NaN without
/// spend) and its share of the KPI.
pub struct PartResults {
  contribution : Summary
  roi : Summary
  share : Summary
}

///|
/// What a mediator brings without the advertising, in each period and in all
/// (MODEL.md "Results of a full funnel").
pub struct MediatorResults {
  own : Array[Summary]
  total : Summary
}

///|
/// What a run reports, summarised over the draws (MODEL.md "Results"): the
/// baseline and each channel's contribution in each period, the baseline
/// share, and the results of each channel and mediator.
pub struct Results {
  baseline : Array[Summary]
  contributions : Array[Array[Summary]]
  baseline_share : Summary
  channels : Array[ChannelResults]
  mediators : Array[MediatorResults]
}

///|
/// The baseline share of one draw: `B / (B + sum_c totals[c])` with `B` the sum of `baseline` over
/// the periods and of `own`, that of each mediator (MODEL.md "Results", "Results of a full funnel").
/// Below 0 when the contributions exceed the fitted KPI.
fn baseline_share(
  baseline : FixedArray[Double],
  own : Array[Double],
  totals : FixedArray[Double],
) -> Double {
  let mut b = 0.0
  for x in baseline {
    b += x
  }
  for x in own {
    b += x
  }
  let mut c = 0.0
  for x in totals {
    c += x
  }
  b / (b + c)
}

///|
/// The results of the unconstrained `draws` of `model`, with the response curves at `multipliers`;
/// those of the country for a model of geos (MODEL.md "Results of a geo model"), and of the total
/// effects with the `mediators` of a full funnel, the last channels of `model`.
pub fn results(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  multipliers : FixedArray[Double],
  mediators~ : Array[Mediator] = [],
) -> Results raise {
  let funnel = Funnel::new(draws, model, mediators)
  let { spend_total, kpi_value, kpi_total, .. } = funnel.outcome.spec
  let n = draws.length()
  let t = funnel.outcome.n_times
  let c = funnel.n_channels()
  let j_all = mediators.length()
  let m = multipliers.length()
  let per_draw = () => FixedArray::make(n, 0.0)
  let baseline = Array::makei(t, _ => per_draw())
  let own = Array::makei(j_all, _ => Array::makei(t, _ => per_draw()))
  let own_totals = Array::makei(j_all, _ => per_draw())
  let contributions = Array::makei(c, _ => Array::makei(t, _ => per_draw()))
  let parts = Array::makei(c, _ => Array::makei(1 + j_all, _ => per_draw()))
  let totals = Array::makei(c, _ => per_draw())
  let marginals = Array::makei(c, _ => per_draw())
  let curves = Array::makei(c, _ => Array::makei(m, _ => per_draw()))
  let baseline_shares = per_draw()
  let paths = Array::makei(c, i => funnel.paths(i))
  for d in 0..<n {
    let draw = funnel.draw(d)
    let split = draw.decompose()
    for s in 0..<t {
      baseline[s][d] = split.baseline[s]
    }
    for j, series in split.own {
      for s in 0..<t {
        own[j][s][d] = series[s]
        own_totals[j][d] += series[s]
      }
    }
    for i in 0..<c {
      for s, value in split.total(i) {
        contributions[i][s][d] = value
      }
      for path in paths[i] {
        let one = draw.parts[path.part]
        let total = one.channel_total(path.channel)
        parts[i][path.part][d] = total
        totals[i][d] += total
        marginals[i][d] += one.curve_slope(path.channel)
        for k, value in one.response_curve(path.channel, multipliers) {
          curves[i][k][d] += value
        }
      }
    }
    baseline_shares[d] = baseline_share(
      split.baseline,
      own_totals.map(series => series[d]),
      FixedArray::makei(c, i => totals[i][d]),
    )
  }
  let per_spend = (i : Int32, series : FixedArray[Double]) => {
    summarize(returns(series, kpi_value, spend_total[i]))
  }
  let share = (series : FixedArray[Double]) => {
    summarize(series.map(x => x / kpi_total))
  }
  {
    baseline: baseline.map(summarize),
    contributions: contributions.map(series => series.map(summarize)),
    baseline_share: summarize(baseline_shares),
    channels: Array::makei(c, i => {
      contribution: summarize(totals[i]),
      roi: per_spend(i, totals[i]),
      share: share(totals[i]),
      marginal_roi: per_spend(i, marginals[i]),
      response_curve: curves[i].map(summarize),
      parts: if j_all == 0 {
        []
      } else {
        parts[i].map(part => {
          contribution: summarize(part),
          roi: per_spend(i, part),
          share: share(part),
        })
      },
    }),
    mediators: own.mapi((j, series) => {
      own: series.map(summarize),
      total: summarize(own_totals[j]),
    }),
  }
}

///|
/// What each value of `series` is worth per unit of `spend`: NaN without spend.
fn returns(
  series : FixedArray[Double],
  kpi_value : Double,
  spend : Double,
) -> FixedArray[Double] {
  series.map(x => {
    if spend > 0.0 {
      x * kpi_value / spend
    } else {
      @double.not_a_number
    }
  })
}
