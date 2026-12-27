// The reliability labels of a run (MODEL.md "Reliability labels", "Reliability labels of a full
// funnel").

///|
/// The labels of the channels of one model, with what they were read from.
priv struct RunLabels {
  data : @reliability.DataFlags
  flags : Array[@reliability.Flag]
  kpi_like : Array[Int32]
  channels : Array[ChannelLabel]
}

///|
/// A label, with the flags it comes from.
priv struct Label {
  level : @reliability.Level
  flags : Array[@reliability.Flag]
}

///|
/// The label of a channel, its flags those of its run too, and what its draws say of it.
priv struct ChannelLabel {
  label : Label
  posterior : @reliability.PosteriorFlags
}

///|
/// The labels of the channels of a run from its `results` alone; `baseline_share` is the median it
/// is judged by, and `of_mediators` the flags every channel takes from the mediators.
fn Sampled::labels(
  self : Sampled,
  results : @post.Results,
  baseline_share~ : Double = results.baseline_share.q50,
  of_mediators~ : Array[@reliability.Flag] = [],
) -> RunLabels {
  let b = self.built
  let spec = b.model.spec()
  let country = @reliability.data_flags(
    b.media,
    spec.n_base(),
    b.kpi,
    b.config.period,
    recorded=b.recorded,
  )
  let data = match b.model {
    National(_) => country
    Geo(data) => @reliability.geo_data_flags(country, data)
  }
  let kpi = b.on_record(b.kpi)
  let controls = b.country_controls.map(series => b.on_record(series))
  let n_draws = self.chains.length() * self.chains[0].length()
  let run_flags = [
    ..@reliability.run_flags(self.divergent, n_draws),
    ..@reliability.baseline_flags(baseline_share),
    ..@reliability.control_flags(kpi, controls),
    ..@reliability.daily_flags(b.config.first_weekday),
    ..of_mediators,
  ]
  let channels = Array::makei(spec.n_channels(), i => {
    let effect = self.chains.map(chain => {
      FixedArray::makei(chain.length(), d => chain[d][i])
    })
    let posterior = @reliability.posterior_flags(effect, spec, i)
    let flags = [
      ..b.input_flags[i],
      ..data.channels[i].flags,
      ..posterior.flags,
      ..@reliability.effect_flags(results.channels[i].share.q50),
      ..run_flags,
    ]
    let level = @reliability.label(data.channels[i].data_level, flags)
    ChannelLabel::{ label: { level, flags, }, posterior, }
  })
  {
    data,
    flags: run_flags,
    kpi_like: @reliability.kpi_like_controls(kpi, controls),
    channels,
  }
}

///|
/// The labels of a full funnel: those of the outcome model (`outcome`, whose last channels are the
/// mediators) with the mediators' own flags, each channel's total, and per channel its part through
/// each mediator, `None` for one it does not move.
priv struct FunnelLabels {
  outcome : RunLabels
  totals : Array[Label]
  paths : Array[Array[Label?]]
}

///|
/// How many times its 5% point the 95% point of a contribution is.
fn interval_ratio(contribution : @post.Summary) -> Double {
  contribution.q95 / contribution.q05
}

///|
/// The labels of the analysis from its `results`; without mediators a channel's total is its direct
/// part, and its label the run's.
fn Analysis::labels(
  self : Analysis,
  results : @post.Results,
) -> FunnelLabels raise {
  let { run, b, draws, mediators, n_channels: c, } = self
  if mediators.is_empty() {
    let outcome = run.labels(results)
    let totals = outcome.channels.map(x => x.label)
    return { outcome, totals, paths: [], }
  }
  let alone = @post.results(draws, b.model, [])
  let values = b.media[c:].iter().map(series => b.on_record(series)).collect()
  let found = run.labels(
    alone,
    baseline_share=results.baseline_share.q50,
    of_mediators=@reliability.mediator_flags(b.on_record(b.kpi), values),
  )
  let channels = found.channels.mapi((i, x) => {
    if i < c {
      return x
    }
    let own = @reliability.own_flags(results.mediators[i - c].total.q50)
    let flags = [..x.label.flags, ..own]
    let level = @reliability.label(found.data.channels[i].data_level, flags)
    { ..x, label: { level, flags, }, }
  })
  let of_mediators = []
  for k, mediator in mediators {
    let its = kept[k].run
    let alone = @post.results(mediator.draws, mediator.model, [])
    of_mediators.push(its.labels(alone).channels)
  }
  let paths = Array::makei(c, i => {
    mediators.mapi((j, mediator) => {
      guard mediator.moved_by.search(i) is Some(k) else { return None }
      let moved = of_mediators[j][k].label
      let through = channels[c + j].label
      let level = @reliability.lowest([moved.level, through.level])
      Some(Label::{ level, flags: moved.flags + through.flags, })
    })
  })
  let totals = Array::makei(c, i => {
    let total = results.channels[i]
    let flags = @reliability.total_flags(
      channels[i].label.flags,
      paths[i].filter_map(path => path).map(path => path.flags),
      interval_ratio(total.contribution),
      total.share.q50,
    )
    let level = @reliability.label(found.data.channels[i].data_level, flags)
    Label::{ level, flags, }
  })
  { outcome: { ..found, channels, }, totals, paths, }
}
