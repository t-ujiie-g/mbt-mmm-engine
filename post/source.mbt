///|
/// A model as its results read it, national or of geos (MODEL.md "Results of a geo model"): each
/// channel as its series, per geo or one for the country, from `history` periods before the KPI. The
/// national model is one geo of population 1; only it has periods without a record.
struct Source {
  model : @model.Model
  spec : @model.ModelSpec
  n_times : Int32
  recorded : FixedArray[Bool]
  population : FixedArray[Double]
  shared : Array[FixedArray[Double]]
  controls : Array[Array[FixedArray[Double]]]
  media : Array[Array[FixedArray[Double]]]
  frequency : Array[Array[FixedArray[Double]]]
  log_frequency : Array[Array[FixedArray[Double]]]
}

///|
/// `model` as its results read it.
pub fn Source::new(model : @model.Model) -> Source {
  match model {
    National(data) => {
      let one = (series : Array[FixedArray[Double]]) => series.map(x => [x])
      {
        model,
        spec: data.spec,
        n_times: data.n_times(),
        recorded: data.recorded,
        population: [1.0],
        shared: data.base,
        controls: [],
        media: one(data.media),
        frequency: one(data.frequency),
        log_frequency: one(data.log_frequency),
      }
    }
    Geo(data) =>
      {
        model,
        spec: data.spec,
        n_times: data.n_times(),
        recorded: FixedArray::make(data.n_times(), true),
        population: data.population,
        shared: data.shared,
        controls: data.controls,
        media: data.media,
        frequency: data.frequency,
        log_frequency: data.log_frequency,
      }
  }
}

///|
/// The number of channels.
fn Source::n_channels(self : Source) -> Int32 {
  self.media.length()
}

///|
/// Whether channel `i` is one series for every geo (a national channel).
fn Source::is_nationwide(self : Source, i : Int32) -> Bool {
  self.media[i].length() == 1
}

///|
/// The variable of channel `i` for the country in each period, over the channel's median: the sum
/// over the geos of its scaled variable times the population.
fn Source::variable(self : Source, i : Int32) -> FixedArray[Double] {
  if self.is_nationwide(i) {
    return self.spec.in_periods(self.media[i][0])
  }
  let out = FixedArray::make(self.n_times, 0.0)
  for g, series in self.media[i] {
    let x = self.spec.in_periods(series)
    for t in 0..<self.n_times {
      out[t] += self.population[g] * x[t]
    }
  }
  out
}

///|
/// What one unit of the country's variable of channel `i` is per person in each of its series
/// (MODEL.md "Results of a geo model", "Forecast"): each geo's share of the data's periods over its
/// population, or one over the country's population for a national channel.
fn Source::per_capita(self : Source, i : Int32) -> FixedArray[Double] {
  if self.is_nationwide(i) {
    return [1.0 / @num.sum(self.population)]
  }
  let sums = FixedArray::makei(self.population.length(), g => {
    @num.sum(self.spec.in_periods(self.media[i][g]))
  })
  let total = @num.dot(self.population, sums)
  sums.map(sum => sum / total)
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
/// One draw of a model with what its results need: channel totals, the parameters, `spread` the
/// `w[g,c]` (channel by geo), `noise` per geo in KPI units, and what counts for how much: `people`
/// one unit per person of each geo, `weights` each series' shape, `tail` the last periods in a sum.
struct Draw {
  source : Source
  total : FixedArray[Double]
  alpha : FixedArray[Double]
  ec : FixedArray[Double]
  slope : FixedArray[Double]
  b : FixedArray[Double]
  tau : FixedArray[Double]
  gamma : FixedArray[Double]
  noise : FixedArray[Double]
  spread : Array[FixedArray[Double]]
  people : FixedArray[Double]
  weights : Array[FixedArray[Double]]
  tail : FixedArray[Double]
}

///|
/// The draw at the unconstrained parameters `theta`. Raises when their number is not the model's.
pub fn Source::draw(
  self : Source,
  theta : FixedArray[Double],
) -> Draw raise @model.ParamsError {
  let { effect_scale, y_std, .. } = self.spec
  let people = self.population
  match self.model {
    National(data) => {
      let p = @model.constrain(theta, data)
      let spread = Array::make(self.n_channels(), FixedArray::make(1, 1.0))
      {
        source: self,
        total: FixedArray::makei(self.n_channels(), i => {
          p.effect[i] * effect_scale[i]
        }),
        alpha: p.alpha,
        ec: p.ec,
        slope: p.slope,
        b: p.b,
        tau: [0.0],
        gamma: [],
        noise: [p.sigma * y_std],
        spread,
        people,
        weights: self.weights(spread, people),
        tail: [],
      }
    }
    Geo(data) => {
      let p = @model.geo_constrain(theta, data)
      let c = self.n_channels()
      let sigma = (g : Int32) => {
        if data.sigma_per_geo {
          p.sigma[g]
        } else {
          p.sigma[0]
        }
      }
      let spread = Array::makei(c, i => {
        FixedArray::makei(people.length(), g => {
          @num.exp(p.eta[i] * p.z[g * c + i])
        })
      })
      {
        source: self,
        total: FixedArray::makei(c, i => p.effect[i] * effect_scale[i]),
        alpha: p.alpha,
        ec: p.ec,
        slope: p.slope,
        b: p.b,
        tau: p.tau,
        gamma: p.gamma,
        noise: FixedArray::makei(people.length(), g => {
          sigma(g) * y_std * people[g]
        }),
        spread,
        people,
        weights: self.weights(spread, people),
        tail: [],
      }
    }
  }
}

///|
/// `people[g] w[g,c]` of each channel (MODEL.md "Results of a geo model"): one per geo, or their
/// sum for a national channel, whose shape is the same in every geo.
fn Source::weights(
  self : Source,
  spread : Array[FixedArray[Double]],
  people : FixedArray[Double],
) -> Array[FixedArray[Double]] {
  spread.mapi((i, w) => {
    let weights = FixedArray::makei(people.length(), g => people[g] * w[g])
    if self.is_nationwide(i) {
      [@num.sum(weights)]
    } else {
      weights
    }
  })
}
