///|
let kpi : Array[Double] = []

///|
let spend : Array[Array[Double]] = []

///|
let controls : Array[Array[Double]] = []

///|
/// The variable of each described channel: its spend, another delivery, or the
/// reach of a reach-and-frequency channel.
let media : Array[Array[Double]] = []

///|
let frequency : Array[Array[Double]] = []

///|
/// Each described channel: whether it has reach and frequency, and whether
/// its effect is a share.
let kinds : Array[(Bool, Bool)] = []

///|
/// The number of fields of `@model.Priors`.
const PRIORS_PER_CHANNEL : Int32 = 10

///|
/// The prior parameters of each described channel, in the order of the fields
/// of `@model.Priors`.
let priors : Array[Array[Double]] = []

///|
/// The built model and what `bench_logp` works on. `described` says that the
/// model was built from a description of its channels (MODEL.md "Channels").
priv struct Prepared {
  data : @model.ModelData
  described : Bool
  work : @model.Workspace
  theta : FixedArray[Double]
  grad : FixedArray[Double]
}

///|
let prepared : Ref[Prepared?] = Ref(None)

///|
/// Appends `value` to series `index`, which is one of those pushed to before
/// or the next one; any other index is ignored.
fn push_to(
  series : Array[Array[Double]],
  index : Int32,
  value : Double,
) -> Unit {
  guard index >= 0 && index <= series.length() else { return }
  if index == series.length() {
    series.push([])
  }
  series[index].push(value)
}

///|
/// Forgets the pushed dataset and its model.
#export_name("bench_reset")
pub fn reset() -> Unit {
  kpi.clear()
  spend.clear()
  controls.clear()
  media.clear()
  frequency.clear()
  kinds.clear()
  priors.clear()
  prepared.val = None
}

///|
/// Appends one period of the KPI.
#export_name("bench_push_kpi")
pub fn push_kpi(value : Double) -> Unit {
  kpi.push(value)
}

///|
/// Appends one period of a channel's spend.
#export_name("bench_push_spend")
pub fn push_spend(channel : Int32, value : Double) -> Unit {
  push_to(spend, channel, value)
}

///|
/// Appends one period of a control.
#export_name("bench_push_control")
pub fn push_control(control : Int32, value : Double) -> Unit {
  push_to(controls, control, value)
}

///|
/// Appends one period of the variable of a described channel.
#export_name("bench_push_media")
pub fn push_media(channel : Int32, value : Double) -> Unit {
  push_to(media, channel, value)
}

///|
/// Appends one period of the frequency of a described channel.
#export_name("bench_push_frequency")
pub fn push_frequency(channel : Int32, value : Double) -> Unit {
  push_to(frequency, channel, value)
}

///|
/// Appends the description of a channel: `reach_frequency` and `share` are 0
/// or 1.
#export_name("bench_push_channel")
pub fn push_channel(reach_frequency : Int32, share : Int32) -> Unit {
  kinds.push((reach_frequency != 0, share != 0))
}

///|
/// Appends one prior parameter of a described channel; a channel has
/// `PRIORS_PER_CHANNEL`, in the order of the fields of `@model.Priors`.
#export_name("bench_push_prior")
pub fn push_prior(channel : Int32, value : Double) -> Unit {
  push_to(priors, channel, value)
}

///|
fn columns(series : Array[Array[Double]]) -> Array[FixedArray[Double]] {
  series.map(values => FixedArray::from_array(values))
}

///|
fn prepare(data : @model.ModelData, described : Bool) -> Int32 {
  let n = data.n_params()
  prepared.val = Some({
    data,
    described,
    work: @model.Workspace::new(data),
    theta: FixedArray::make(n, 0.0),
    grad: FixedArray::make(n, 0.0),
  })
  n
}

///|
/// The baseline the synthetic datasets carry (`fixture_config` of
/// bench/reference/synthetic.py and of testdata, which an entry cannot import):
/// one knot per whole year plus one, seasonality of order 2 from two years
/// and 1 from one year, the flat seasonal prior and independent groups. Their
/// goldens and PyMC posteriors are of this model, whatever the defaults are.
fn fixture_config(n_times : Int32, periods_per_year : Double) -> @model.Config {
  let whole = periods_per_year.to_int()
  {
    n_knots: n_times / whole + 1,
    fourier_order: if n_times >= 2 * whole {
      2
    } else if n_times >= whole {
      1
    } else {
      0
    },
    period: periods_per_year,
    max_lag: @model.MAX_LAG,
    season_sd: @model.COEF_SD,
    season_power: 0.0,
    group_rho: 0.0,
    first_weekday: -1,
  }
}

///|
/// Builds the model of the pushed dataset with the baseline of the synthetic
/// datasets (`fixture_config`). Returns
/// the number of parameters, or -1 when the data cannot be modelled or a year
/// has less than one period.
#export_name("bench_build")
pub fn build(periods_per_year : Double) -> Int32 {
  guard periods_per_year >= 1.0 else { return -1 }
  let config = fixture_config(kpi.length(), periods_per_year)
  let data = try {
    let base = @model.base_design(kpi.length(), config, columns(controls))
    @model.build_model_data(
      FixedArray::from_array(kpi),
      columns(spend),
      base,
      config.max_lag,
    )
  } catch {
    _ => return -1
  }
  prepare(data, false)
}

///|
/// Builds the model of the pushed dataset and the pushed description of its
/// channels with the baseline of the synthetic datasets. Every channel has a spend series (zeros
/// without spend), a variable series and a frequency series (zeros without
/// reach and frequency). Returns the number of parameters, or -1 when the data
/// or the description cannot be modelled or a year has less than one period.
#export_name("bench_build_channels")
pub fn build_channels(periods_per_year : Double, kpi_value : Double) -> Int32 {
  guard periods_per_year >= 1.0 &&
    priors.length() == kinds.length() &&
    priors.all(values => values.length() == PRIORS_PER_CHANNEL) else {
    return -1
  }
  let channels = kinds.mapi((i, kind) => {
    let p = priors[i]
    // The order of the keys `loadDataset` pushes (bench/lib/harness.mjs).
    @model.Channel::{
      variable: if kind.0 {
        ReachFrequency
      } else {
        Media
      },
      effect: if kind.1 {
        Share
      } else {
        Roi
      },
      priors: {
        roi_mu: p[0],
        roi_sd: p[1],
        share_a: p[2],
        share_b: p[3],
        alpha_a: p[4],
        alpha_b: p[5],
        ec_mu: p[6],
        ec_sd: p[7],
        slope_mu: p[8],
        slope_sd: p[9],
      },
    }
  })
  let config = fixture_config(kpi.length(), periods_per_year)
  let data = try {
    let base = @model.base_design(kpi.length(), config, columns(controls))
    @model.build_channel_model_data(
      FixedArray::from_array(kpi),
      columns(spend),
      base,
      config.max_lag,
      channels,
      media=columns(media),
      frequency=columns(frequency),
      kpi_value~,
    )
  } catch {
    _ => return -1
  }
  prepare(data, true)
}

///|
/// Sets one coordinate of the point `bench_logp` evaluates; an index the
/// model does not have is ignored.
#export_name("bench_set_theta")
pub fn set_theta(index : Int32, value : Double) -> Unit {
  if prepared.val is Some(p) && index >= 0 && index < p.theta.length() {
    p.theta[index] = value
  }
}

///|
/// Calls `logp_and_grad` `times` times at the current theta and returns the
/// log density; the gradient is read with `bench_grad`.
#export_name("bench_logp")
pub fn logp(times : Int32) -> Double {
  guard prepared.val is Some(p) else { return @double.not_a_number }
  let mut value = 0.0
  for _ in 0..<times {
    value = @model.logp_and_grad(p.theta, p.data, p.work, p.grad)
  }
  value
}

///|
/// One coordinate of the gradient of the last `bench_logp`, or NaN for an
/// index the model does not have.
#export_name("bench_grad")
pub fn grad(index : Int32) -> Double {
  guard prepared.val is Some(p) && index >= 0 && index < p.grad.length() else {
    return @double.not_a_number
  }
  p.grad[index]
}
