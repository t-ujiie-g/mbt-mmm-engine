///|
/// The parameters of a geo model on their own scales: those of `Params`, a
/// `sigma` per entry of `log_sigma`, and per channel `eta`, per geo `z` and
/// `tau` (0 for the baseline geo), per control `xi`, per geo `dev` and `gamma`.
pub(all) struct GeoParams {
  effect : FixedArray[Double]
  roi : FixedArray[Double]
  share : FixedArray[Double]
  alpha : FixedArray[Double]
  ec : FixedArray[Double]
  slope : FixedArray[Double]
  b : FixedArray[Double]
  sigma : FixedArray[Double]
  eta : FixedArray[Double]
  z : FixedArray[Double]
  tau : FixedArray[Double]
  xi : FixedArray[Double]
  dev : FixedArray[Double]
  gamma : FixedArray[Double]
}

///|
/// The unconstrained vector of MODEL.md "Geography", "Parameter vector" as the
/// parameters of the geo model `data`; `z`, `dev` and `gamma` geo by geo
/// (`g C + c`, `g Kc + k`), each geo's control coefficients `gamma`.
pub fn geo_constrain(
  theta : FixedArray[Double],
  data : GeoData,
) -> GeoParams raise ParamsError {
  if theta.length() != data.n_params() {
    raise ThetaLength(expected=data.n_params(), got=theta.length())
  }
  let channels = channel_params(theta, data.model)
  let n_geos = data.n_geos()
  let c = data.n_channels()
  let kc = data.n_controls()
  let block = (first : Int32, n : Int32) => {
    FixedArray::makei(n, k => theta[first + k])
  }
  let xi = FixedArray::makei(kc, k => @num.exp(theta[data.first_xi() + k]))
  let dev = block(data.first_dev(), n_geos * kc)
  {
    effect: channels.effect,
    roi: channels.roi,
    share: channels.share,
    alpha: channels.alpha,
    ec: channels.ec,
    slope: channels.slope,
    b: channels.b,
    sigma: block(data.first_sigma(), data.n_sigma()).map(v => @num.exp(v)),
    eta: block(data.first_eta(), c).map(v => @num.exp(v)),
    z: block(data.first_z(), n_geos * c),
    tau: FixedArray::makei(n_geos, g => {
      if g == data.baseline_geo {
        0.0
      } else {
        theta[data.first_tau() + data.tau_index(g)]
      }
    }),
    xi,
    dev,
    gamma: FixedArray::makei(n_geos * kc, at => {
      channels.b[data.n_shared + at % kc] + xi[at % kc] * dev[at]
    }),
  }
}

///|
/// The parameters of the geo model `data` as the unconstrained vector, the
/// inverse of `geo_constrain`. `roi`, `share` and `gamma` follow from the rest
/// and are not read, nor is the baseline geo's `tau`.
pub fn geo_unconstrain(
  params : GeoParams,
  data : GeoData,
) -> FixedArray[Double] {
  let national = unconstrain(
    {
      effect: params.effect,
      roi: params.roi,
      share: params.share,
      alpha: params.alpha,
      ec: params.ec,
      slope: params.slope,
      b: params.b,
      sigma: 1.0,
    },
    data.model,
  )
  let n_geos = data.n_geos()
  let c = data.n_channels()
  let kc = data.n_controls()
  let theta = FixedArray::make(data.n_params(), 0.0)
  for at in 0..<data.first_sigma() {
    theta[at] = national[at]
  }
  for at, sigma in params.sigma {
    theta[data.first_sigma() + at] = @num.log(sigma)
  }
  for i in 0..<c {
    theta[data.first_eta() + i] = @num.log(params.eta[i])
  }
  for at in 0..<(n_geos * c) {
    theta[data.first_z() + at] = params.z[at]
  }
  for g in 0..<n_geos {
    if g != data.baseline_geo {
      theta[data.first_tau() + data.tau_index(g)] = params.tau[g]
    }
  }
  for k in 0..<kc {
    theta[data.first_xi() + k] = @num.log(params.xi[k])
  }
  for at in 0..<(n_geos * kc) {
    theta[data.first_dev() + at] = params.dev[at]
  }
  theta
}
