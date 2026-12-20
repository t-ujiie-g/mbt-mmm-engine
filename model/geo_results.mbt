///|
/// Each geo's baseline in each period in KPI units at `theta`, laid out geo by
/// geo: `((B bs)[t] + tau[g] + sum_k xc[g,t,k] gamma[g,k]) sd + ybar`, times
/// `pop[g]` (MODEL.md "Results of a geo model", before the sum over geos).
pub fn geo_baseline(
  theta : FixedArray[Double],
  data : GeoData,
) -> FixedArray[Double] raise ParamsError {
  if theta.length() != data.n_params() {
    raise ThetaLength(expected=data.n_params(), got=theta.length())
  }
  let t = data.n_times()
  let mean = Array::makei(data.n_geos(), _ => FixedArray::make(t, 0.0))
  geo_baseline_into(theta, data, FixedArray::make(t, 0.0), mean)
  let m = data.model
  FixedArray::makei(data.n_geos() * t, at => {
    (mean[at / t][at % t] * m.y_std + m.y_mean) * data.population[at / t]
  })
}

///|
/// Each channel's contribution in each geo and period in KPI units at `theta`,
/// laid out geo by geo: `total[c] pop[g] w[g,c] h[g,t,c] / D[c]` (MODEL.md
/// "Geography", "Mean and likelihood"); over all `g, t` it sums to `total[c]`.
pub fn geo_contributions(
  theta : FixedArray[Double],
  data : GeoData,
) -> Array[FixedArray[Double]] raise ParamsError {
  if theta.length() != data.n_params() {
    raise ThetaLength(expected=data.n_params(), got=theta.length())
  }
  let work = GeoWorkspace::new(data)
  ignore(
    geo_logp_and_grad(theta, data, work, FixedArray::make(data.n_params(), 0.0)),
  )
  let m = data.model
  let t = data.n_times()
  Array::makei(data.n_channels(), i => {
    let total = channel_effect(m, i, theta[i]) * m.effect_scale[i]
    let w = work.w[i]
    let big_d = work.big_d[i]
    FixedArray::makei(data.n_geos() * t, at => {
      let g = at / t
      let h = work.h[i][data.piece(i, g)]
      total * data.population[g] * w[g] * h[at % t] / big_d
    })
  })
}
