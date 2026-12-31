///|
/// The most KPIs of a plan per geo, its geos times its periods, that `mmm_next_move` takes: the time
/// grows with their cube (MODEL.md "Next move of a geo model").
pub const MAX_GEO_PLAN : Int32 = 4000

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
  let noise = FixedArray::make(known, 0.0)
  // Per draw the KPI of each geo and period, then the log of each channel's total.
  let values = draws.map(theta => {
    let draw = source.draw(theta)
    let row = FixedArray::make(known + c, 0.0)
    for g, expected in draw.geos_ahead(later) {
      for h, x in expected {
        let at = g * later.horizon + h
        row[at] = x
        noise[at] += draw.noise[g] * draw.noise[g] / n.to_double()
      }
    }
    for i in 0..<c {
      row[known + i] = @num.log(draw.channel_total(i))
    }
    row
  })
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
/// The standard deviation of each of the last `values` of a draw when the first ones, one per variance
/// of `noise`, are observed with it, over that before, all taken as jointly normal; not a number for one
/// that is the same in every draw. The `values` are centred in place.
fn narrowing(
  values : Array[FixedArray[Double]],
  noise : FixedArray[Double],
) -> FixedArray[Double] {
  let known = noise.length()
  let varies = values[0].mapi((i, x) => {
    i >= known && values.iter().any(draw => draw[i] != x)
  })
  // Row by row the covariances become the Cholesky factor of the first ones.
  let rows = covariances(values)
  let ratios = []
  for i, row in rows {
    let mut left = row[i] + (if i < known { noise[i] } else { 0.0 })
    let before = left
    for j in 0..<(if i < known { i } else { known }) {
      row[j] = without_products(row, rows[j], j) / rows[j][j]
      left -= row[j] * row[j]
    }
    if i < known {
      row[i] = left.sqrt()
    } else if varies[i] {
      ratios.push((if left > 0.0 { left / before } else { 0.0 }).sqrt())
    } else {
      ratios.push(@double.not_a_number)
    }
  }
  FixedArray::from_array(ratios)
}

///|
/// The covariance of value `i` and each value `j <= i` over the draws, a row of `values` each, which
/// it centres in place. Four draws are added at a time, in their order, which takes half the time.
fn covariances(values : Array[FixedArray[Double]]) -> Array[FixedArray[Double]] {
  let n = values.length()
  let size = values[0].length()
  let means = sum_of(values).map(sum => sum / n.to_double())
  for draw in values {
    for i, mean in means {
      draw[i] -= mean
    }
  }
  // A last group that is short is filled up with draws at the mean, which add nothing.
  let at_mean = FixedArray::make(size, 0.0)
  let draw = (d : Int32) => if d < n { values[d] } else { at_mean }
  let sums = Array::makei(size, i => FixedArray::make(i + 1, 0.0))
  for d = 0; d < n; d = d + 4 {
    let (a, b, c, e) = (draw(d), draw(d + 1), draw(d + 2), draw(d + 3))
    for i, row in sums {
      add_products(row, i, a, b, c, e)
    }
  }
  sums.map(row => row.map(sum => sum / n.to_double()))
}

///|
/// Adds to each of `row` the products of value `i` and its own in the draws `a` to `e`. A function of
/// its own, as `without_products`: a browser optimises one that is called often, not a long loop.
fn add_products(
  row : FixedArray[Double],
  i : Int32,
  a : FixedArray[Double],
  b : FixedArray[Double],
  c : FixedArray[Double],
  e : FixedArray[Double],
) -> Unit {
  let (ai, bi, ci, ei) = (a[i], b[i], c[i], e[i])
  for j in 0..<row.length() {
    row[j] = row[j] + ai * a[j] + bi * b[j] + ci * c[j] + ei * e[j]
  }
}

///|
/// `row[j]` less the products of the first `j` values of `row` and `above`.
fn without_products(
  row : FixedArray[Double],
  above : FixedArray[Double],
  j : Int32,
) -> Double {
  let mut left = row[j]
  for k in 0..<j {
    left -= row[k] * above[k]
  }
  left
}
