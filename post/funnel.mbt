///|
/// A mediator of a run (MODEL.md "Full funnel"): its model, the unconstrained `draws` of that
/// model, paired in order with those of the outcome model, and the outcome model's channel that
/// each of its own channels is.
pub(all) struct Mediator {
  model : @model.Model
  draws : Array[FixedArray[Double]]
  moved_by : Array[Int32]
}

///|
/// Models that do not make a full funnel: a mediator that is not a `Linear` channel with a share
/// after the others in the outcome model, channels that are not one each of the outcome model's of
/// the same kind, a KPI that is not the series the outcome model reads, another number of draws.
pub suberror FunnelError {
  MediatorChannel(mediator~ : Int32)
  MovedBy(mediator~ : Int32)
  MediatorSeries(mediator~ : Int32)
  MediatorDraws(mediator~ : Int32)
}

///|
/// The models a result is computed from: the outcome model, whose last channels are the mediators,
/// and the models of those; without mediators the one model alone.
priv struct Funnel {
  outcome : Source
  draws : Array[FixedArray[Double]]
  mediators : Array[Mediator]
  sources : Array[Source]
}

///|
fn Funnel::new(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  mediators : Array[Mediator],
) -> Funnel raise FunnelError {
  let outcome = Source::new(model)
  let sources = mediators.map(m => Source::new(m.model))
  let c = outcome.n_channels() - mediators.length()
  for j, mediator in mediators {
    let i = c + j
    guard c >= 0 && outcome.spec.is_linear[i] && outcome.spec.is_share[i] else {
      raise MediatorChannel(mediator=j)
    }
    let { moved_by, .. } = mediator
    guard moved_by.length() == sources[j].n_channels() else {
      raise MovedBy(mediator=j)
    }
    for k, i in moved_by {
      guard i >= 0 &&
        i < c &&
        moved_by.search(i) == Some(k) &&
        sources[j].spec.is_rf[k] == outcome.spec.is_rf[i] else {
        raise MovedBy(mediator=j)
      }
    }
    guard outcome.reads(i, sources[j]) else { raise MediatorSeries(mediator=j) }
    guard mediator.draws.length() == draws.length() else {
      raise MediatorDraws(mediator=j)
    }
  }
  { outcome, draws, mediators, sources, }
}

///|
/// How far a mediator may be from the KPI of its own model, which was scaled
/// and scaled back.
const SAME_SERIES : Double = 1.0e-9

///|
/// Whether channel `i` is the KPI of the model of `mediator`, geo by geo.
fn Source::reads(self : Source, i : Int32, mediator : Source) -> Bool {
  let kpi = match mediator.model {
    National(data) => [data.y]
    Geo(data) => data.y
  }
  let { y_std, y_mean, .. } = mediator.spec
  guard kpi.length() == self.media[i].length() &&
    mediator.n_times == self.n_times else {
    return false
  }
  for s, series in self.media[i] {
    let unit = self.unit_of(i, s)
    let x = self.spec.in_periods(series)
    for t in 0..<self.n_times {
      let y = (kpi[s][t] * y_std + y_mean) * mediator.population[s]
      guard (x[t] - y * unit).abs() <= SAME_SERIES * (1.0 + x[t].abs()) else {
        return false
      }
    }
  }
  true
}

///|
/// What one unit of series `s` of channel `i` is in the model: per person of its geo, or of the
/// country for a national channel, and over the channel's median.
fn Source::unit_of(self : Source, i : Int32, s : Int32) -> Double {
  let people = if self.is_nationwide(i) {
    @num.sum(self.population)
  } else {
    self.population[s]
  }
  1.0 / people / self.spec.media_median[i]
}

///|
/// The number of channels of advertising, without the mediators.
fn Funnel::n_channels(self : Funnel) -> Int32 {
  self.outcome.n_channels() - self.mediators.length()
}

///|
/// One way from a channel to the KPI: `part` 0 directly, `1 + j` through mediator `j`; `channel` is
/// its number in the model of `source`.
priv struct Path {
  part : Int32
  source : Source
  channel : Int32
}

///|
/// The ways from channel `i` to the KPI, the direct one first.
fn Funnel::paths(self : Funnel, i : Int32) -> Array[Path] {
  let paths = [{ part: 0, source: self.outcome, channel: i, }]
  for j, mediator in self.mediators {
    if mediator.moved_by.search(i) is Some(channel) {
      paths.push({ part: 1 + j, source: self.sources[j], channel, })
    }
  }
  paths
}

///|
/// One draw of every model, by part: the outcome model's, then each mediator's as it goes through
/// to the KPI (`Draw::through`). A result of a channel is the sum of that result over its paths.
priv struct FunnelDraw {
  funnel : Funnel
  parts : Array[Draw]
}

///|
/// Draw `d` of every model. Raises when a draw does not have the values of its model.
fn Funnel::draw(
  self : Funnel,
  d : Int32,
) -> FunnelDraw raise @model.ParamsError {
  let outcome = self.outcome.draw(self.draws[d])
  let parts = [outcome]
  for j, mediator in self.mediators {
    let draw = self.sources[j].draw(mediator.draws[d])
    parts.push(draw.through(outcome, self.n_channels() + j))
  }
  { funnel: self, parts, }
}

///|
/// Every draw, for a result that goes over them more than once.
fn Funnel::read(self : Funnel) -> Array[FunnelDraw] raise @model.ParamsError {
  let read = []
  for d in 0..<self.draws.length() {
    read.push(self.draw(d))
  }
  read
}

///|
/// The draw of a mediator's model in units of the KPI of `outcome`, where the mediator is channel
/// `i`: a unit in geo `g` is worth `kappa w[g,i]`, in period `t` of a sum `lambda[t]` of it (MODEL.md
/// "What goes through a mediator"); its series still have to go through the mediator's adstock.
fn Draw::through(self : Draw, outcome : Draw, i : Int32) -> Draw {
  let units = outcome.worth(i)
  let people = self.people.mapi((g, n) => n * units[g])
  let tail = lambda(
    self.source.n_times,
    outcome.alpha[i],
    outcome.source.spec.max_lag,
  )
  let in_kpi = {
    ..self,
    people,
    tail,
    weights: self.source.weights(self.spread, people),
    noise: self.noise.mapi((g, noise) => noise * units[g]),
  }
  {
    ..in_kpi,
    total: self.total.mapi((k, total) => total * in_kpi.reach(k) / self.reach(k)),
  }
}

///|
/// The sum over the periods of the shape of channel `i`, which its total is
/// spread over.
fn Draw::reach(self : Draw, i : Int32) -> Double {
  let h = FixedArray::make(self.source.n_times, 0.0)
  self.channel_shape(i, h)
  self.over_periods(h)
}

///|
/// What one unit of each series of the linear channel `i` brings to the KPI once
/// its adstock has run out.
fn Draw::worth(self : Draw, i : Int32) -> FixedArray[Double] {
  let gain = self.total[i] / self.reach(i)
  self.weights[i].mapi((s, weight) => gain * weight * self.source.unit_of(i, s))
}

///|
/// `lambda[t]` of the last periods of `n`, those whose adstock runs past the end:
/// it is 1 before them (MODEL.md "What goes through a mediator").
fn lambda(n : Int32, alpha : Double, max_lag : Int32) -> FixedArray[Double] {
  let reached = FixedArray::make(max_lag + 1, 0.0)
  let mut sum = 0.0
  let mut weight = 1.0
  for lag in 0..<=max_lag {
    sum += weight
    weight *= alpha
    reached[lag] = sum
  }
  let cut = if n < max_lag { n } else { max_lag }
  FixedArray::makei(cut, t => reached[cut - 1 - t] / sum)
}

///|
/// The total contribution of channel `i` over the data, directly and through the
/// mediators.
fn FunnelDraw::channel_total(self : FunnelDraw, i : Int32) -> Double {
  let mut total = 0.0
  for path in self.funnel.paths(i) {
    total += self.parts[path.part].channel_total(path.channel)
  }
  total
}

///|
/// The KPI of some periods split over what brings it: the baseline, each channel's contribution by
/// part (0 through a mediator it does not move) and `own`, what each mediator brings without the
/// advertising.
priv struct Split {
  baseline : FixedArray[Double]
  parts : Array[Array[FixedArray[Double]]]
  own : Array[FixedArray[Double]]
}

///|
/// The contribution of channel `i` in each period: the sum of its parts.
fn Split::total(self : Split, i : Int32) -> FixedArray[Double] {
  sum_of(self.parts[i])
}

///|
/// The split of the KPI in the last periods from the `outcome` model's decomposition of them and,
/// per mediator, what each of its channels adds to it from the first period of the data on.
fn FunnelDraw::split(
  self : FunnelDraw,
  outcome : Decomposition,
  added : Array[Array[FixedArray[Double]]],
) -> Split {
  let { funnel, parts: draws, } = self
  let n = outcome.baseline.length()
  let c = funnel.n_channels()
  let own = Array::makei(added.length(), j => {
    outcome.contributions[c + j].copy()
  })
  let parts = Array::makei(c, i => {
    Array::makei(1 + added.length(), part => {
      if part == 0 {
        outcome.contributions[i]
      } else {
        FixedArray::make(n, 0.0)
      }
    })
  })
  for j, mediator in funnel.mediators {
    for k, i in mediator.moved_by {
      let through = parts[i][1 + j]
      draws[0].carry(c + j, added[j][k], through)
      for t in 0..<n {
        own[j][t] -= through[t]
      }
    }
  }
  { baseline: outcome.baseline, parts, own, }
}

///|
/// The adstock of the linear channel `i` run over `series`, into the last periods.
fn Draw::carry(
  self : Draw,
  i : Int32,
  series : FixedArray[Double],
  out : FixedArray[Double],
) -> Unit {
  @transform.adstock(series, self.alpha[i], self.source.spec.max_lag, out)
}

///|
/// The split of the fitted KPI over the data.
fn FunnelDraw::decompose(self : FunnelDraw) -> Split {
  let added = Array::makei(self.funnel.mediators.length(), j => {
    let draw = self.parts[1 + j]
    Array::makei(draw.source.n_channels(), k => draw.contribution(k))
  })
  self.split(self.parts[0].decompose(), added)
}

///|
/// The split of the expected KPI in the periods after the data, `later` as each model reads them:
/// a mediator is its own model's expected value there, never an observed one (MODEL.md "Results of
/// a full funnel", "Forecast").
fn FunnelDraw::ahead(self : FunnelDraw, later : Array[Later]) -> Split {
  let outcome = self.parts[0]
  let { baseline, contributions, } = outcome.later_parts(later[0])
  let added = []
  for j in 0..<self.funnel.mediators.length() {
    let i = self.funnel.n_channels() + j
    let (expected, paths) = self.parts[1 + j].later_mediator(later[1 + j])
    let brought = FixedArray::make(baseline.length(), 0.0)
    outcome.carry(i, joined(outcome.incoming(i), expected), brought)
    contributions.push(brought)
    added.push(paths)
  }
  self.split({ baseline, contributions, }, added)
}

///|
/// What a mediator is expected to be in the `later` periods, and what each of its
/// channels adds to it from the first period of the data on.
fn Draw::later_mediator(
  self : Draw,
  later : Later,
) -> (FixedArray[Double], Array[FixedArray[Double]]) {
  let t = self.source.n_times
  let expected = self.baseline(later.shared, later.controls, later.horizon)
  let paths = Array::makei(self.source.n_channels(), k => {
    let path = self.extended_contribution(k, later, 0)
    for h in 0..<later.horizon {
      expected[h] += path[t + h]
    }
    path
  })
  (expected, paths)
}

///|
/// The linear channel `i` in units of the KPI before its adstock, from the
/// history on.
fn Draw::incoming(self : Draw, i : Int32) -> FixedArray[Double] {
  let gain = self.total[i] / self.reach(i)
  let out = FixedArray::make(self.source.media[i][0].length(), 0.0)
  for s, weight in self.weights[i] {
    for t, x in self.source.media[i][s] {
      out[t] += gain * weight * x
    }
  }
  out
}
