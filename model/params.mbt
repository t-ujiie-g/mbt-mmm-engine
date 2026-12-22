///|
/// The parameters on their own scales, one value per channel but for `b` and
/// `sigma`. `effect` is each channel's ROI or share, which `roi` (NaN without
/// spend) and `share` restate; `slope` is 1 outside reach and frequency.
pub(all) struct Params {
  effect : FixedArray[Double]
  roi : FixedArray[Double]
  share : FixedArray[Double]
  alpha : FixedArray[Double]
  ec : FixedArray[Double]
  slope : FixedArray[Double]
  b : FixedArray[Double]
  sigma : Double
}

///|
/// A parameter vector whose length is not the `n_params` of the model.
pub suberror ParamsError {
  ThetaLength(expected~ : Int32, got~ : Int32)
}

///|
fn check_length(
  theta : FixedArray[Double],
  n_params : Int32,
) -> Unit raise ParamsError {
  if theta.length() != n_params {
    raise ThetaLength(expected=n_params, got=theta.length())
  }
}

///|
fn logit(v : Double) -> Double {
  @num.log(v) - @num.log1p(-v)
}

///|
/// The effect of channel `i` from its unconstrained coordinate: a share from
/// its logit, an ROI from its logarithm.
fn channel_effect(data : ModelData, i : Int32, raw : Double) -> Double {
  if data.is_share[i] {
    @num.sigmoid(raw)
  } else {
    @num.exp(raw)
  }
}

///|
/// The `ec` of channel `i` from its unconstrained coordinate (MODEL.md
/// "Priors").
fn channel_ec(data : ModelData, i : Int32, raw : Double) -> Double {
  if data.is_rf[i] {
    RF_EC_SHIFT + @num.exp(raw)
  } else {
    EC_LO + (EC_HI - EC_LO) * @num.sigmoid(raw)
  }
}

///|
/// The unconstrained vector `[effect, logit_alpha, ec coordinate, log_slope,
/// b, log_sigma]` (MODEL.md "Priors") as the parameters of the model `data`.
pub fn constrain(
  theta : FixedArray[Double],
  data : ModelData,
) -> Params raise ParamsError {
  check_length(theta, data.n_params())
  channel_params(theta, data)
}

///|
/// `constrain` of a vector whose first `3 C + R + K + 1` coordinates are those
/// of the model `data`, read without checking its length: a geo model's vector
/// starts so.
fn channel_params(theta : FixedArray[Double], data : ModelData) -> Params {
  let c = data.n_channels()
  let n_base = data.n_base()
  let first_b = data.first_b()
  let effect = FixedArray::makei(c, i => channel_effect(data, i, theta[i]))
  let total = FixedArray::makei(c, i => effect[i] * data.effect_scale[i])
  {
    effect,
    roi: FixedArray::makei(c, i => {
      if data.spend_total[i] > 0.0 {
        total[i] * data.kpi_value / data.spend_total[i]
      } else {
        @double.not_a_number
      }
    }),
    share: FixedArray::makei(c, i => total[i] / data.kpi_total),
    alpha: FixedArray::makei(c, i => @num.sigmoid(theta[c + i])),
    ec: FixedArray::makei(c, i => channel_ec(data, i, theta[2 * c + i])),
    slope: FixedArray::makei(c, i => {
      if data.is_rf[i] {
        @num.exp(theta[3 * c + data.slope_index[i]])
      } else {
        1.0
      }
    }),
    b: FixedArray::makei(n_base, k => theta[first_b + k]),
    sigma: @num.exp(theta[first_b + n_base]),
  }
}

///|
/// The parameters of the model `data` as the unconstrained vector, the inverse
/// of `constrain`. `roi` and `share` follow from `effect` and are not read.
pub fn unconstrain(params : Params, data : ModelData) -> FixedArray[Double] {
  let c = data.n_channels()
  let n_base = data.n_base()
  let first_b = data.first_b()
  let theta = FixedArray::make(data.n_params(), 0.0)
  for i in 0..<c {
    theta[i] = if data.is_share[i] {
      logit(params.effect[i])
    } else {
      @num.log(params.effect[i])
    }
    theta[c + i] = logit(params.alpha[i])
    if data.is_rf[i] {
      theta[2 * c + i] = @num.log(params.ec[i] - RF_EC_SHIFT)
      theta[3 * c + data.slope_index[i]] = @num.log(params.slope[i])
    } else {
      theta[2 * c + i] = logit((params.ec[i] - EC_LO) / (EC_HI - EC_LO))
    }
  }
  for k in 0..<n_base {
    theta[first_b + k] = params.b[k]
  }
  theta[first_b + n_base] = @num.log(params.sigma)
  theta
}
