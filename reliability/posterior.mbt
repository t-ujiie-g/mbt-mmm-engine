///|
/// What the posterior says about one channel: its flags, how much the data
/// contracted the prior (`1 - var(draws) / prior variance`), the ratio of the
/// 95% to the 5% quantile of its effect, and its `rhat` and `ess_bulk`.
pub struct PosteriorFlags {
  flags : Array[Flag]
  contraction : Double
  interval_ratio : Double
  rhat : Double
  ess_bulk : Double
}

///|
/// The prior variance of each channel's effect coordinate: `roi_sd^2` for
/// `log_roi`, and `trigamma(share_a) + trigamma(share_b)` for the logit of a
/// share.
pub fn effect_prior_variance(data : @model.ModelData) -> FixedArray[Double] {
  FixedArray::makei(data.n_channels(), i => {
    if data.is_share[i] {
      @num.trigamma(data.share_a[i]) + @num.trigamma(data.share_b[i])
    } else {
      data.roi_sd[i] * data.roi_sd[i]
    }
  })
}

///|
/// The flags read off the draws of channel `channel`'s effect coordinate in
/// each chain (`log_roi`, or the logit of its share): `PriorDominated` when
/// the contraction is below `MIN_CONTRACTION`, `WideInterval` or
/// `ModerateInterval` from the ratio of the 95% to the 5% quantile of the
/// ROI, or of the share, and `NotConverged` when `rhat` is above `MAX_RHAT`,
/// `ess_bulk` below `MIN_ESS`, or either is NaN.
pub fn posterior_flags(
  chains : Array[FixedArray[Double]],
  data : @model.ModelData,
  channel : Int32,
) -> PosteriorFlags {
  let size = chains.fold(init=0, (n, chain) => n + chain.length())
  let flat = FixedArray::make(size, 0.0)
  let mut k = 0
  for chain in chains {
    for value in chain {
      flat[k] = value
      k += 1
    }
  }
  let m = @num.mean(flat)
  let mut squares = 0.0
  for value in flat {
    let d = value - m
    squares += d * d
  }
  let variance = squares / size.to_double()
  let contraction = 1.0 - variance / effect_prior_variance(data)[channel]
  let summary = @post.summarize(flat)
  let interval_ratio = if data.is_share[channel] {
    @num.sigmoid(summary.q95) / @num.sigmoid(summary.q05)
  } else {
    @num.exp(summary.q95 - summary.q05)
  }
  let rhat = @diagnostics.rhat(chains)
  let ess_bulk = @diagnostics.ess_bulk(chains)
  let flags : Array[Flag] = []
  if contraction < MIN_CONTRACTION {
    flags.push(PriorDominated)
  }
  if interval_ratio > INTERVAL_LOW {
    flags.push(WideInterval)
  } else if interval_ratio > INTERVAL_MEDIUM {
    flags.push(ModerateInterval)
  }
  if !(rhat <= MAX_RHAT) || !(ess_bulk >= MIN_ESS) {
    flags.push(NotConverged)
  }
  { flags, contraction, interval_ratio, rhat, ess_bulk, }
}
