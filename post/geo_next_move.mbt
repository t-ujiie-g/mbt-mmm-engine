///|
/// The `NextMove` of a model of geos (MODEL.md "Next move of a geo model") from its unconstrained
/// `draws`: `future_base` as for `forecast`, `media` and `frequency` a row per geo where the model has
/// one. Its effective draws are not a number. Raises `PlanError`, `ParamsError`.
pub fn geo_next_move(
  draws : Array[FixedArray[Double]],
  data : @model.GeoData,
  future_base : Array[FixedArray[Double]],
  media : Array[@model.GeoSeries],
  frequency~ : Array[@model.GeoSeries] = [],
) -> NextMove raise {
  let n = draws.length()
  guard n > 0 else { raise NoDraws }
  let source = Source::new(Geo(data))
  let later = source.planned_by_geo(future_base, media, frequency)
  let g_all = source.population.length()
  let known = g_all * later.horizon
  let c = source.n_channels()
  // The KPI of each geo and period, then the log of each channel's total: a value per draw.
  let values = Array::makei(known + c, _ => FixedArray::make(n, 0.0))
  let noise = FixedArray::make(known, 0.0)
  for d, theta in draws {
    let draw = source.draw(theta)
    for g, expected in draw.geos_ahead(later) {
      for h, x in expected {
        let at = g * later.horizon + h
        values[at][d] = x
        noise[at] += draw.noise[g] * draw.noise[g] / n.to_double()
      }
    }
    for i in 0..<c {
      values[known + i][d] = @num.log(draw.channel_total(i))
    }
  }
  {
    ratio: narrowing(values, noise),
    direct_ratio: [],
    effective_draws: @double.not_a_number,
    draws: n,
  }
}

///|
/// The periods of a plan per geo: the controls the same in every geo, as in a plan of the country.
fn Source::planned_by_geo(
  self : Source,
  future_base : Array[FixedArray[Double]],
  media : Array[@model.GeoSeries],
  frequency : Array[@model.GeoSeries],
) -> Later raise PlanError {
  let horizon = check_plan(self.spec, 0, future_base, [], [])
  guard media.length() == self.n_channels() else {
    raise MediaPlan(channel=media.length())
  }
  let (scaled, frequency) = self.media_ahead(media, frequency, horizon)
  { ..self.planned(future_base, [], [], horizon), scaled, frequency, }
}

///|
/// The KPI expected in each geo in the `later` periods.
fn Draw::geos_ahead(self : Draw, later : Later) -> Array[FixedArray[Double]] {
  let { shared, controls, horizon, .. } = later
  let t = self.source.n_times
  let common = Array::makei(horizon, h => self.common(shared, h))
  let out = Array::makei(self.people.length(), g => {
    FixedArray::makei(horizon, h => self.geo_baseline(g, common[h], controls, h))
  })
  for i in 0..<self.source.n_channels() {
    let (x, f) = self.source.extended(i, later)
    let log_f = f.map(@transform.log_frequency)
    let shapes = self.geo_shapes_of(i, x, f, log_f, t + horizon)
    let gain = self.channel_total(i) / self.sum_of_geos(shapes)
    for g, shape in shapes {
      for h in 0..<horizon {
        out[g][h] += gain * shape[t + h]
      }
    }
  }
  out
}

///|
/// The standard deviation of each of the last `values` when the first ones, one per variance of
/// `noise`, are observed with it, over that before, all taken as jointly normal; `values` holds a
/// value per draw and is centred in place. `rows` are those of the Cholesky factor.
fn narrowing(
  values : Array[FixedArray[Double]],
  noise : FixedArray[Double],
) -> FixedArray[Double] {
  let n = values[0].length().to_double()
  let known = noise.length()
  let rows : Array[FixedArray[Double]] = []
  let ratios = []
  for i, x in values {
    let varies = !@num.is_constant(x)
    let mean = @num.sum(x) / n
    for d, value in x {
      x[d] = value - mean
    }
    let row = FixedArray::make(known, 0.0)
    let mut left = @num.dot(x, x) / n + (if i < known { noise[i] } else { 0.0 })
    let before = left
    for j in 0..<(if i < known { i } else { known }) {
      let mut covariance = @num.dot(x, values[j]) / n
      for k in 0..<j {
        covariance -= row[k] * rows[j][k]
      }
      row[j] = covariance / rows[j][j]
      left -= row[j] * row[j]
    }
    if i < known {
      row[i] = left.sqrt()
      rows.push(row)
    } else if varies {
      ratios.push((if left > 0.0 { left / before } else { 0.0 }).sqrt())
    } else {
      ratios.push(@double.not_a_number)
    }
  }
  FixedArray::from_array(ratios)
}
