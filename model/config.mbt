///|
/// The longest carry-over of spend, in periods (MODEL.md "Defaults").
pub const MAX_LAG : Int32 = 8

///|
/// The baseline and carry-over settings of a run (MODEL.md "Defaults"; the
/// seasonal prior and `group_rho` in "Priors", `first_weekday` in "Baseline",
/// `@transform.NO_WEEKDAY` for no weekday columns).
pub(all) struct Config {
  n_knots : Int32
  fourier_order : Int32
  period : Double
  max_lag : Int32
  season_sd : Double
  season_power : Double
  group_rho : Double
  first_weekday : Int32
}

///|
/// The highest order of the yearly seasonality by default (MODEL.md
/// "Defaults").
pub const SEASON_ORDER : Int32 = 8

///|
/// The default width of the prior of the seasonal pair of order 1.
pub const SEASON_SD : Double = 1.0

///|
/// The default power with which the seasonal prior narrows with the order.
pub const SEASON_POWER : Double = 1.0

///|
/// The default correlation of the log ROIs of the media of a group.
pub const GROUP_RHO : Double = 0.5

///|
/// The settings chosen from the length of the data alone, by the rules of
/// MODEL.md "Defaults". `periods_per_year` must be at least 1, which is not checked, and is 2
/// or more in practice: at 1 the baseline has more knots than periods, which no model takes.
pub fn default_config(n_times : Int32, periods_per_year : Double) -> Config {
  let whole = periods_per_year.to_int()
  let half = whole / 2
  let fourier_order = if n_times < whole {
    0
  } else if half < SEASON_ORDER {
    half
  } else {
    SEASON_ORDER
  }
  {
    n_knots: n_times / whole + 1,
    fourier_order,
    period: periods_per_year,
    max_lag: MAX_LAG,
    season_sd: SEASON_SD,
    season_power: SEASON_POWER,
    group_rho: GROUP_RHO,
    first_weekday: @transform.NO_WEEKDAY,
  }
}

///|
/// The prior standard deviation of each of the `n_base` baseline columns
/// (MODEL.md "Priors"). Raises `SeasonPrior` for a seasonal prior out of range
/// ("Input errors") and `SeriesLength` for fewer columns than knots and seasons.
pub fn coef_sd(
  config : Config,
  n_base : Int32,
) -> FixedArray[Double] raise DataError {
  let { season_sd, season_power, n_knots, fourier_order, .. } = config
  if !(season_sd.is_finite() && season_sd > 0.0) ||
    !(season_power.is_finite() && season_power >= 0.0) {
    raise SeasonPrior
  }
  if n_base < n_knots + 2 * fourier_order {
    raise SeriesLength(Base(n_base))
  }
  let out = FixedArray::make(n_base, COEF_SD)
  for k in 1..<=fourier_order {
    let sd = season_sd * @num.exp(-season_power * @num.log(k.to_double()))
    out[n_knots + 2 * (k - 1)] = sd
    out[n_knots + 2 * k - 1] = sd
  }
  out
}
