///|
/// The longest carry-over of spend, in periods (MODEL.md "Defaults").
pub const MAX_LAG : Int32 = 8

///|
/// The baseline and carry-over settings of a run (MODEL.md "Defaults").
/// `season_sd` and `season_power` set the prior of the seasonal coefficients
/// (`coef_sd`), `group_rho` the correlation of the log ROIs of a group of
/// media (MODEL.md "Groups of media"), `first_weekday` the day of the week of
/// the first period for the weekday columns, or `@transform.NO_WEEKDAY` for
/// none (MODEL.md "Baseline").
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
/// The settings chosen from the length of the data alone (MODEL.md
/// "Defaults"): one knot per whole year of data plus one; from one year of
/// data yearly seasonality of order `min(SEASON_ORDER, P / 2)` with `P` the
/// whole periods of a year, shrunk with the order (`SEASON_SD`,
/// `SEASON_POWER`), none below that; the log ROIs of a group correlated by
/// `GROUP_RHO`; no weekday columns, which the preparation of a model of days
/// sets. `periods_per_year` must be at least 1 (the entry refuses less).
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
/// (MODEL.md "Priors"): `COEF_SD` for a knot or a control, `season_sd *
/// k^-season_power` for the sine and the cosine of order `k`. It raises
/// `SeasonPrior` for a `season_sd` that is not positive and finite or a
/// `season_power` that is negative or not finite, and `SeriesLength` when
/// `n_base` is short of the knots and the seasonality.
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
