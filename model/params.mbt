///|
/// The mean of `log_roi`. This and the constants below are the priors of
/// MODEL.md "Priors"; those of a channel are its defaults (`Priors`).
pub const ROI_MU : Double = 0.2

///|
/// The standard deviation of `log_roi`.
pub const ROI_SD : Double = 0.9

///|
/// The first parameter of the Beta prior of a share of the KPI total.
pub const SHARE_A : Double = 1.0

///|
/// The second parameter of the Beta prior of a share of the KPI total.
pub const SHARE_B : Double = 99.0

///|
/// The share of the KPI the channels with spend explain together under the
/// prior of a count KPI without a value per unit (`paid_total_prior`).
pub const PAID_SHARE_MEAN : Double = 0.4

///|
/// The standard deviation of that share.
pub const PAID_SHARE_SD : Double = 0.2

///|
/// The first parameter of the Beta prior of `alpha`.
pub const ALPHA_A : Double = 1.0

///|
/// The second parameter of the Beta prior of `alpha`.
pub const ALPHA_B : Double = 1.0

///|
/// The location of `ec` before truncation.
pub const EC_MU : Double = 0.8

///|
/// The scale of `ec` before truncation.
pub const EC_SD : Double = 0.8

///|
/// The mean of `log(ec - RF_EC_SHIFT)` of a reach-and-frequency channel.
pub const RF_EC_MU : Double = 0.7

///|
/// The standard deviation of `log(ec - RF_EC_SHIFT)`.
pub const RF_EC_SD : Double = 0.4

///|
/// The lower bound of the `ec` of a reach-and-frequency channel.
pub const RF_EC_SHIFT : Double = 0.1

///|
/// The mean of the `log_slope` of a reach-and-frequency channel.
pub const RF_SLOPE_MU : Double = 0.7

///|
/// The standard deviation of `log_slope`.
pub const RF_SLOPE_SD : Double = 0.4

///|
/// The lower bound of `ec`.
pub const EC_LO : Double = 0.1

///|
/// The upper bound of `ec`.
pub const EC_HI : Double = 10.0

///|
/// The standard deviation of each baseline coefficient.
pub const COEF_SD : Double = 5.0

///|
/// The scale of the half-normal prior of `sigma`.
pub const SIGMA_SD : Double = 5.0

///|
/// `log(Phi((EC_HI - EC_MU) / EC_SD) - Phi((EC_LO - EC_MU) / EC_SD))`, the
/// truncation constant of the prior of `ec` under its default parameters
/// (MODEL.md "Log density and gradient").
pub const EC_LOG_NORM : Double = -0.21169305030457777

///|
/// The parameters on their own scales, one value per channel but for `b` and
/// `sigma`. `effect` is the parameter of each channel, its ROI or its share
/// of the KPI total; `roi` and `share` say the same contribution both ways,
/// `roi` being NaN for a channel without spend; `slope` is 1 outside reach
/// and frequency.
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
/// A parameter vector whose length is not `3 C + R + K + 1`.
pub suberror ParamsError {
  ThetaLength(expected~ : Int32, got~ : Int32)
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
  let c = data.n_channels()
  let n_base = data.n_base()
  let first_b = 3 * c + data.n_rf()
  if theta.length() != data.n_params() {
    raise ThetaLength(expected=data.n_params(), got=theta.length())
  }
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
/// The parameters of the model `data` as the unconstrained vector: the
/// inverse of `constrain`. It reads `effect`, `alpha`, `ec`, the `slope` of
/// the reach-and-frequency channels, `b` and `sigma`; `roi` and `share`
/// follow from `effect` and are not read.
pub fn unconstrain(params : Params, data : ModelData) -> FixedArray[Double] {
  let c = data.n_channels()
  let n_base = data.n_base()
  let first_b = 3 * c + data.n_rf()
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
