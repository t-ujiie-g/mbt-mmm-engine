///|
/// What a run reports about one channel, summarised over the draws: its total
/// contribution, ROI (NaN without spend), contribution share, marginal ROI
/// (NaN without spend) and its response curve at each multiplier.
pub struct ChannelResults {
  contribution : Summary
  roi : Summary
  share : Summary
  marginal_roi : Summary
  response_curve : Array[Summary]
}

///|
/// What a run reports, summarised over the draws (MODEL.md "Results"): the
/// baseline and each channel's contribution in each period, the baseline
/// share, and the results of each channel.
pub struct Results {
  baseline : Array[Summary]
  contributions : Array[Array[Summary]]
  baseline_share : Summary
  channels : Array[ChannelResults]
}

///|
/// The baseline share of one draw: `B / (B + sum_c totals[c])` with `B` the
/// sum of `baseline` over the periods, both summed from the first (MODEL.md
/// "Results"). Below 0 when the contributions exceed the fitted KPI.
pub fn baseline_share(
  baseline : FixedArray[Double],
  totals : FixedArray[Double],
) -> Double {
  let mut b = 0.0
  for x in baseline {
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
/// those of the country for a model of geos (MODEL.md "Results of a geo model"). Raises when a draw
/// does not have `model.n_params()` values.
pub fn results(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  multipliers : FixedArray[Double],
) -> Results raise @model.ParamsError {
  let n = draws.length()
  let source = Source::new(model)
  let t = source.n_times
  let c = source.n_channels()
  let m = multipliers.length()
  let per_draw = () => FixedArray::make(n, 0.0)
  let baseline = Array::makei(t, _ => per_draw())
  let contributions = Array::makei(c, _ => Array::makei(t, _ => per_draw()))
  let totals = Array::makei(c, _ => per_draw())
  let rois = Array::makei(c, _ => per_draw())
  let shares = Array::makei(c, _ => per_draw())
  let marginals = Array::makei(c, _ => per_draw())
  let curves = Array::makei(c, _ => Array::makei(m, _ => per_draw()))
  let baseline_shares = per_draw()
  let draw_totals = FixedArray::make(c, 0.0)
  for d, theta in draws {
    let draw = source.draw(theta)
    let parts = draw.decompose()
    for s in 0..<t {
      baseline[s][d] = parts.baseline[s]
    }
    for i in 0..<c {
      for s in 0..<t {
        contributions[i][s][d] = parts.contributions[i][s]
      }
      totals[i][d] = draw.channel_total(i)
      draw_totals[i] = totals[i][d]
      rois[i][d] = draw.roi[i]
      shares[i][d] = draw.share[i]
      marginals[i][d] = draw.marginal_roi(i)
      let curve = draw.response_curve(i, multipliers)
      for k in 0..<m {
        curves[i][k][d] = curve[k]
      }
    }
    baseline_shares[d] = baseline_share(parts.baseline, draw_totals)
  }
  {
    baseline: baseline.map(summarize),
    contributions: contributions.map(series => series.map(summarize)),
    baseline_share: summarize(baseline_shares),
    channels: Array::makei(c, i => {
      contribution: summarize(totals[i]),
      roi: summarize(rois[i]),
      share: summarize(shares[i]),
      marginal_roi: summarize(marginals[i]),
      response_curve: curves[i].map(summarize),
    }),
  }
}
