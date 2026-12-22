///|
/// A model as its results read it, in one form for the national model and a model of geos (MODEL.md
/// "Results of a geo model"): each channel as its series, one per geo or one for the country, from
/// `history` periods before the KPI. The national model reads as one geo of population 1.
struct Source {
  model : @model.Model
  scales : @model.ModelData
  n_times : Int32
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
        scales: data,
        n_times: data.n_times(),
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
        scales: data.model,
        n_times: data.n_times(),
        population: data.population,
        shared: Array::makei(data.n_shared, j => data.model.base[j]),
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
    return self.scales.in_periods(self.media[i][0])
  }
  let out = FixedArray::make(self.n_times, 0.0)
  for g, series in self.media[i] {
    let x = self.scales.in_periods(series)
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
    @num.sum(self.scales.in_periods(self.media[i][g]))
  })
  let total = @num.dot(self.population, sums)
  sums.map(sum => sum / total)
}

///|
/// One draw of a model with what its results need of it: the channels' parameters (as in
/// `@model.Params`), the baseline's `b`, `tau` per geo and `gamma` per geo and control, `noise` the
/// standard deviation of the KPI per geo in KPI units, `weights` what each series' shape counts for.
struct Draw {
  source : Source
  effect : FixedArray[Double]
  roi : FixedArray[Double]
  share : FixedArray[Double]
  alpha : FixedArray[Double]
  ec : FixedArray[Double]
  slope : FixedArray[Double]
  b : FixedArray[Double]
  tau : FixedArray[Double]
  gamma : FixedArray[Double]
  noise : FixedArray[Double]
  weights : Array[FixedArray[Double]]
}

///|
/// The draw at the unconstrained parameters `theta`. Raises when their number is not the model's.
pub fn Source::draw(
  self : Source,
  theta : FixedArray[Double],
) -> Draw raise @model.ParamsError {
  match self.model {
    National(data) => {
      let p = @model.constrain(theta, data)
      {
        source: self,
        effect: p.effect,
        roi: p.roi,
        share: p.share,
        alpha: p.alpha,
        ec: p.ec,
        slope: p.slope,
        b: p.b,
        tau: [0.0],
        gamma: [],
        noise: [p.sigma * data.y_std],
        weights: Array::make(data.n_channels(), [1.0]),
      }
    }
    Geo(data) => {
      let p = @model.geo_constrain(theta, data)
      let sigma = (g : Int32) => {
        if data.sigma_per_geo {
          p.sigma[g]
        } else {
          p.sigma[0]
        }
      }
      {
        source: self,
        effect: p.effect,
        roi: p.roi,
        share: p.share,
        alpha: p.alpha,
        ec: p.ec,
        slope: p.slope,
        b: p.b,
        tau: p.tau,
        gamma: p.gamma,
        noise: FixedArray::makei(data.n_geos(), g => {
          sigma(g) * data.model.y_std * data.population[g]
        }),
        weights: Array::makei(data.n_channels(), i => geo_weights(p, data, i)),
      }
    }
  }
}

///|
/// `pop[g] w[g,c]` of channel `i`, `w[g,c] = exp(eta[c] z[g,c])` (MODEL.md "Results of a geo
/// model"): one per geo, or their sum for a national channel, whose shape is the same in every geo.
fn geo_weights(
  p : @model.GeoParams,
  data : @model.GeoData,
  i : Int32,
) -> FixedArray[Double] {
  let c = data.n_channels()
  let weights = FixedArray::makei(data.n_geos(), g => {
    data.population[g] * @num.exp(p.eta[i] * p.z[g * c + i])
  })
  if data.national[i] {
    [@num.sum(weights)]
  } else {
    weights
  }
}
