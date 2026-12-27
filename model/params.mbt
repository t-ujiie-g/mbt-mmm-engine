///|
/// The parameters on their own scales, one per channel but for `b` and `sigma`.
/// `effect` is the ROI or share, which `roi` (NaN without spend) and `share`
/// restate; `slope` is 1 without a frequency, `ec` NaN for a linear channel.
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
fn channel_effect(spec : ModelSpec, i : Int32, raw : Double) -> Double {
  if spec.is_share[i] {
    @num.sigmoid(raw)
  } else {
    @num.exp(raw)
  }
}

///|
/// What turns the shape of channel `i`, its mean over the periods 1 or its sum, into the scaled KPI:
/// its total contribution over `y_std`.
fn channel_gain(
  spec : ModelSpec,
  i : Int32,
  theta : FixedArray[Double],
) -> Double {
  channel_effect(spec, i, theta[i]) * spec.effect_scale[i] / spec.y_std
}

///|
/// The `ec` of channel `i` from its coordinate in `theta` (MODEL.md "Priors"),
/// NaN for a linear channel, which has none.
fn channel_ec(
  spec : ModelSpec,
  i : Int32,
  theta : FixedArray[Double],
) -> Double {
  if spec.is_linear[i] {
    return @double.not_a_number
  }
  let raw = theta[spec.ec_at(i)]
  if spec.is_rf[i] {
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
  channel_params(theta, data.spec)
}

///|
/// The parameters of the channels, of the baseline and the first `sigma` of a
/// vector of a model of `spec`, read without checking its length.
fn channel_params(theta : FixedArray[Double], spec : ModelSpec) -> Params {
  let c = spec.n_channels()
  let n_base = spec.n_base()
  let first_b = spec.first_b()
  let effect = FixedArray::makei(c, i => channel_effect(spec, i, theta[i]))
  let total = FixedArray::makei(c, i => effect[i] * spec.effect_scale[i])
  {
    effect,
    roi: FixedArray::makei(c, i => {
      if spec.spend_total[i] > 0.0 {
        total[i] * spec.kpi_value / spec.spend_total[i]
      } else {
        @double.not_a_number
      }
    }),
    share: FixedArray::makei(c, i => total[i] / spec.kpi_total),
    alpha: FixedArray::makei(c, i => @num.sigmoid(theta[c + i])),
    ec: FixedArray::makei(c, i => channel_ec(spec, i, theta)),
    slope: FixedArray::makei(c, i => {
      if spec.is_rf[i] {
        @num.exp(theta[spec.slope_at(i)])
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
  let theta = FixedArray::make(data.n_params(), 0.0)
  write_channel_params(theta, params, data.spec)
  theta
}

///|
/// Writes what `channel_params` reads.
fn write_channel_params(
  theta : FixedArray[Double],
  params : Params,
  spec : ModelSpec,
) -> Unit {
  let c = spec.n_channels()
  let n_base = spec.n_base()
  let first_b = spec.first_b()
  for i in 0..<c {
    theta[i] = if spec.is_share[i] {
      logit(params.effect[i])
    } else {
      @num.log(params.effect[i])
    }
    theta[c + i] = logit(params.alpha[i])
    if spec.is_rf[i] {
      theta[spec.ec_at(i)] = @num.log(params.ec[i] - RF_EC_SHIFT)
      theta[spec.slope_at(i)] = @num.log(params.slope[i])
    } else if !spec.is_linear[i] {
      theta[spec.ec_at(i)] = logit((params.ec[i] - EC_LO) / (EC_HI - EC_LO))
    }
  }
  for k in 0..<n_base {
    theta[first_b + k] = params.b[k]
  }
  theta[first_b + n_base] = @num.log(params.sigma)
}
