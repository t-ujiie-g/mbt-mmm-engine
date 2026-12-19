"""Reference implementation of the mbt-mmm v1 model. NumPy only.

docs/dev/MODEL.md states the model; this file is its arithmetic, and the MoonBit engine is a
port of it. make_fixtures.py writes the goldens the MoonBit tests compare with, and
pymc_model.py states the same model in PyMC as an independent check.
"""

from __future__ import annotations

import datetime as dt
import math
from dataclasses import dataclass

import numpy as np

MAX_LAG = 8
ROI_MU, ROI_SD = 0.2, 0.9
SHARE_A, SHARE_B = 1.0, 99.0
PAID_SHARE_MEAN, PAID_SHARE_SD = 0.4, 0.2
ALPHA_A, ALPHA_B = 1.0, 1.0
EC_MU, EC_SD, EC_LO, EC_HI = 0.8, 0.8, 0.1, 10.0
# Log of the mass of Normal(EC_MU, EC_SD) within [EC_LO, EC_HI], which the engine holds as a
# constant for a channel under the default prior of ec.
EC_LOG_NORM = -0.21169305030457777
# The quick estimate starts ec at ec_mu, kept this share of [EC_LO, EC_HI] inside its ends.
EC_START_INSET = 0.01
RF_EC_MU, RF_EC_SD, RF_EC_SHIFT = 0.7, 0.4, 0.1
RF_SLOPE_MU, RF_SLOPE_SD = 0.7, 0.4
COEF_SD = 5.0
SIGMA_SD = 5.0
LOG_2PI = math.log(2.0 * math.pi)

# The quick estimate (MODEL.md "Sampler"). Initial values.
QUICK_MEMORY = 8
QUICK_MAX_ITERATIONS = 500
QUICK_MAX_HALVINGS = 40
QUICK_GRADIENT_TOLERANCE = 1e-6
QUICK_IMPROVEMENT_TOLERANCE = 1e-12
QUICK_ARMIJO = 1e-4
QUICK_CURVATURE = 1e-10

# Reliability thresholds (MODEL.md "Reliability labels"). Initial values, to be tuned on real data.
RATIO_LOW, RATIO_HIGH = 5.0, 15.0
MIN_ACTIVE_PERIODS = 8
MIN_VARIATION = 0.2
MAX_CORRELATION = 0.8
MIN_CONTRACTION = 0.2
INTERVAL_MEDIUM, INTERVAL_LOW = 3.0, 6.0
MAX_RHAT = 1.01
MIN_ESS = 400.0
# Divergent transitions after the warm-up, as a share of the draws kept, from which every channel
# is labelled low; any divergent transition keeps every channel from high.
MAX_DIVERGENT_SHARE = 0.01
# The flags that make a channel's label low.
# Calendar share (chance-adjusted) from which a channel whose variable and KPI both reach it is
# labelled low, and the median contribution share below which an effect is too small to read.
# Provisional, 2026-12-09.
SEASON_OVERLAP = 0.4
MIN_EFFECT_SHARE = 0.02
# Correlation with the KPI from which a control is mostly the KPI again (MODEL.md "Reliability
# labels"). Provisional, 2026-12-16.
KPI_LIKE_CORRELATION = 0.95
# Correlation of the effect draws of two media of a group below which they trade off (MODEL.md
# "Layers"). Decided 2026-12-11.
TRADE_OFF_CORRELATION = -0.5
# Recurring peaks of the KPI (MODEL.md "Recurring peaks of the KPI"). Provisional, 2026-12-09.
PEAK_RISE = 3.0
MAD_SCALE = 1.4826
LOW_FLAGS = (
    "prior_dominated",
    "wide_interval",
    "not_converged",
    "reported_outcome",
    "reported_kpi",
    "many_divergent_transitions",
    "negative_baseline",
    "seasonal_overlap",
    "season_unchecked",
    "small_effect",
    "kpi_like_control",
)


# The defaults of the seasonal prior and of the correlation of groups (MODEL.md "Defaults").
SEASON_ORDER = 8
SEASON_SD = 1.0
SEASON_POWER = 1.0
GROUP_RHO = 0.5
# The weekday columns (MODEL.md "Baseline"): a week's days, and the value of first_weekday for none.
WEEKDAYS = 7
NO_WEEKDAY = -1


def default_config(n_times: int, periods_per_year: float) -> dict:
    """Baseline settings chosen from the length of the data alone (MODEL.md "Defaults").

    With P = floor(periods_per_year): one knot per whole year of data plus one; from one year of
    data yearly seasonality of order min(SEASON_ORDER, P // 2), shrunk with order (SEASON_SD,
    SEASON_POWER), none below that; the log ROIs of a group correlated by GROUP_RHO.
    """
    whole = int(math.floor(periods_per_year))
    return {
        "n_knots": n_times // whole + 1,
        "fourier_order": min(SEASON_ORDER, whole // 2) if n_times >= whole else 0,
        "period": periods_per_year,
        "max_lag": MAX_LAG,
        "season_sd": SEASON_SD,
        "season_power": SEASON_POWER,
        "group_rho": GROUP_RHO,
        "first_weekday": NO_WEEKDAY,
    }


def first_weekday(config: dict) -> int:
    """The day of the week of the first period (Monday 0), or NO_WEEKDAY for no weekday columns
    (MODEL.md "Baseline"); a config without the key has none ("Defaults")."""
    w = config.get("first_weekday", NO_WEEKDAY)
    if not (isinstance(w, (int, np.integer)) and not isinstance(w, bool) and NO_WEEKDAY <= w < WEEKDAYS):
        raise ValueError("first_weekday must be a whole number from -1 to 6")
    return int(w)


def coef_sd(config: dict, n_base: int) -> np.ndarray:
    """The prior standard deviation of each baseline column (MODEL.md "Priors"): COEF_SD for a
    knot or a control, `season_sd k^-season_power` for the sine and the cosine of order k. A
    config without the two keys has their defaults, SEASON_SD and SEASON_POWER ("Defaults")."""
    season_sd = float(config.get("season_sd", SEASON_SD))
    season_power = float(config.get("season_power", SEASON_POWER))
    if not (math.isfinite(season_sd) and season_sd > 0.0 and math.isfinite(season_power) and season_power >= 0.0):
        raise ValueError("season_sd must be positive and finite, season_power not negative and finite")
    knots, order = config["n_knots"], config["fourier_order"]
    if n_base < knots + 2 * order:
        raise ValueError("the base has fewer columns than the knots and the seasonality")
    out = np.full(n_base, COEF_SD)
    for k in range(1, order + 1):
        out[knots + 2 * (k - 1) : knots + 2 * k] = season_sd * math.exp(-season_power * math.log(k))
    return out


# --- Scaling and design matrices ---------------------------------------------------------


def scale_media(spend: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    """Divides each column by the median of its non-zero values. Returns (scaled, medians)."""
    spend = np.asarray(spend, dtype=np.float64)
    medians = np.empty(spend.shape[1])
    for c in range(spend.shape[1]):
        nonzero = spend[:, c][spend[:, c] > 0.0]
        if nonzero.size == 0:
            raise ValueError(f"channel {c} has no spend")
        medians[c] = float(np.median(nonzero))
    return spend / medians, medians


def scale_kpi(y: np.ndarray) -> tuple[np.ndarray, float, float]:
    """Centres and scales the KPI with the population standard deviation."""
    y = np.asarray(y, dtype=np.float64)
    mean = float(y.mean())
    std = float(y.std())
    if std == 0.0:
        raise ValueError("the KPI is constant")
    return (y - mean) / std, mean, std


def knot_design(n_times: int, n_knots: int) -> np.ndarray:
    """Weights of the time-varying intercept, n_times x n_knots.

    Knots sit at k * (n_times - 1) / (n_knots - 1); row t interpolates linearly between the two
    knots around t. One knot is a constant intercept.
    """
    if n_knots < 1 or n_knots > n_times:
        raise ValueError("n_knots must be between 1 and n_times")
    w = np.zeros((n_times, n_knots))
    if n_knots == 1:
        w[:, 0] = 1.0
        return w
    step = (n_times - 1) / (n_knots - 1)
    for t in range(n_times):
        pos = t / step
        k = min(int(math.floor(pos)), n_knots - 2)
        frac = pos - k
        w[t, k] = 1.0 - frac
        w[t, k + 1] = frac
    return w


def fourier_design(n_times: int, period: float, order: int) -> np.ndarray:
    """Seasonality columns sin(2 pi k t / period), cos(2 pi k t / period) for k = 1..order; its
    2 order columns are at most n_times (MODEL.md "Baseline")."""
    if order < 0 or 2 * order > n_times:
        raise ValueError("the seasonal columns must be between 0 and n_times")
    t = np.arange(n_times, dtype=np.float64)
    cols = []
    for k in range(1, order + 1):
        angle = 2.0 * math.pi * k * t / period
        cols.append(np.sin(angle))
        cols.append(np.cos(angle))
    return np.column_stack(cols) if cols else np.zeros((n_times, 0))


def weekday_design(n_times: int, first_weekday: int, start: int = 0) -> np.ndarray:
    """The weekday columns of periods `start` to `start + n_times - 1` (MODEL.md "Baseline"):
    column j - 1 is 1 where the day of the week (first_weekday + t) mod 7 is j, for j = 1..6
    (Tuesday to Sunday; Monday is the reference). No columns for first_weekday = NO_WEEKDAY."""
    if first_weekday == NO_WEEKDAY:
        return np.zeros((n_times, 0))
    if not 0 <= first_weekday < WEEKDAYS:
        raise ValueError("first_weekday must be a whole number from -1 to 6")
    day = (first_weekday + np.arange(start, start + n_times)) % WEEKDAYS
    return np.column_stack([(day == j).astype(np.float64) for j in range(1, WEEKDAYS)])


def standardize(x: np.ndarray) -> np.ndarray:
    """Centres and scales a control column; a constant column becomes zeros."""
    x = np.asarray(x, dtype=np.float64)
    std = float(x.std())
    return (x - x.mean()) / std if std > 0.0 else np.zeros_like(x)


# --- Media transforms ----------------------------------------------------------------------


def adstock(x: np.ndarray, alpha: float, max_lag: int = MAX_LAG) -> np.ndarray:
    """Geometric adstock with normalised weights; spend before the first period is zero."""
    x = np.asarray(x, dtype=np.float64)
    num = np.zeros_like(x)
    den = 0.0
    w = 1.0
    for lag in range(max_lag + 1):
        num[lag:] += w * x[: x.size - lag]
        den += w
        w *= alpha
    return num / den


def adstock_dalpha(x: np.ndarray, alpha: float, max_lag: int = MAX_LAG) -> np.ndarray:
    """Derivative of adstock() with respect to alpha."""
    x = np.asarray(x, dtype=np.float64)
    num = np.zeros_like(x)
    dnum = np.zeros_like(x)
    den = 0.0
    dden = 0.0
    w = 1.0
    dw = 0.0
    for lag in range(max_lag + 1):
        num[lag:] += w * x[: x.size - lag]
        dnum[lag:] += dw * x[: x.size - lag]
        den += w
        dden += dw
        dw = (lag + 1) * w
        w *= alpha
    return (dnum * den - num * dden) / (den * den)


def hill(a: np.ndarray, ec: float) -> np.ndarray:
    """Hill saturation with slope 1: a / (a + ec)."""
    return a / (a + ec)


# --- Model ---------------------------------------------------------------------------------


@dataclass
class ModelData:
    """Scaled inputs of one model and the description of its channels (MODEL.md "Channels").

    `media` (T x C) holds each channel's scaled variable: spend, another measure of delivery, or
    the reach of a reach-and-frequency channel, whose frequency is the same column of
    `frequency`. `is_share` marks the channels whose effect is a share of the KPI total and not
    an ROI. The arrays of prior parameters have one value per channel; a channel reads only the
    ones of its kind. Everything after `max_lag` has the default of a model of spend alone.
    """

    y: np.ndarray
    media: np.ndarray
    base: np.ndarray
    spend_total: np.ndarray
    y_mean: float
    y_std: float
    max_lag: int = MAX_LAG
    frequency: np.ndarray | None = None
    is_rf: np.ndarray | None = None
    is_share: np.ndarray | None = None
    kpi_total: float = 0.0
    kpi_value: float = 1.0
    roi_mu: np.ndarray | None = None
    roi_sd: np.ndarray | None = None
    share_a: np.ndarray | None = None
    share_b: np.ndarray | None = None
    alpha_a: np.ndarray | None = None
    alpha_b: np.ndarray | None = None
    ec_mu: np.ndarray | None = None
    ec_sd: np.ndarray | None = None
    slope_mu: np.ndarray | None = None
    slope_sd: np.ndarray | None = None
    media_median: np.ndarray | None = None
    coef_sd: np.ndarray | None = None
    group: np.ndarray | None = None
    group_rho: float = 0.0

    def __post_init__(self) -> None:
        c = self.media.shape[1]
        if self.group is None:
            self.group = np.full(c, -1, dtype=np.int64)
        if self.coef_sd is None:
            self.coef_sd = np.full(self.base.shape[1], COEF_SD)
        if self.media_median is None:
            self.media_median = np.ones(c)
        if self.is_rf is None:
            self.is_rf = np.zeros(c, dtype=bool)
        if self.is_share is None:
            self.is_share = np.zeros(c, dtype=bool)
        defaults = {
            "roi_mu": ROI_MU,
            "roi_sd": ROI_SD,
            "share_a": SHARE_A,
            "share_b": SHARE_B,
            "alpha_a": ALPHA_A,
            "alpha_b": ALPHA_B,
            "slope_mu": RF_SLOPE_MU,
            "slope_sd": RF_SLOPE_SD,
        }
        for name, value in defaults.items():
            if getattr(self, name) is None:
                setattr(self, name, np.full(c, value))
        if self.ec_mu is None:
            self.ec_mu = np.where(self.is_rf, RF_EC_MU, EC_MU)
        if self.ec_sd is None:
            self.ec_sd = np.where(self.is_rf, RF_EC_SD, EC_SD)

    @property
    def n_times(self) -> int:
        return self.y.size

    @property
    def n_channels(self) -> int:
        return self.media.shape[1]

    @property
    def n_base(self) -> int:
        return self.base.shape[1]

    @property
    def n_rf(self) -> int:
        return int(self.is_rf.sum())

    @property
    def n_params(self) -> int:
        return 3 * self.n_channels + self.n_rf + self.n_base + 1

    @property
    def effect_scale(self) -> np.ndarray:
        """What a channel's effect parameter multiplies to give its total contribution in KPI
        units: the spend over the value of one unit of KPI for an ROI, the KPI total for a share."""
        return np.where(self.is_share, self.kpi_total, self.spend_total / self.kpi_value)

    @property
    def ec_log_norm(self) -> np.ndarray:
        """Log of the mass of each channel's Normal(ec_mu, ec_sd) within [EC_LO, EC_HI]."""
        return np.array(
            [
                math.log(_norm_cdf((EC_HI - mu) / sd) - _norm_cdf((EC_LO - mu) / sd))
                for mu, sd in zip(self.ec_mu, self.ec_sd)
            ]
        )


# The least mass a Normal(ec_mu, ec_sd) may put within [EC_LO, EC_HI].
EC_MASS_MIN = 0.01

PRIOR_KEYS = ("roi_mu", "roi_sd", "share_a", "share_b", "alpha_a", "alpha_b", "ec_mu", "ec_sd", "slope_mu", "slope_sd")


def build_model_data(
    kpi: np.ndarray,
    spend: np.ndarray,
    base: np.ndarray,
    max_lag: int = MAX_LAG,
    channels: list[dict] | None = None,
    media: np.ndarray | None = None,
    frequency: np.ndarray | None = None,
    kpi_value: float = 1.0,
    coef_sd: np.ndarray | None = None,
    group: list[int] | None = None,
    group_rho: float = 0.0,
) -> ModelData:
    """Scales raw inputs. `base` holds the knot, seasonality and control columns, already built,
    and `coef_sd` the prior standard deviation of each (`coef_sd()`; COEF_SD for all by default).
    `group` gives each channel its group (-1 for none) and `group_rho` the correlation of the log
    ROIs within a group (MODEL.md "Priors", "Groups of media"); by default none.

    Without `channels` every channel is spend with an ROI. Otherwise `channels` has one entry a
    channel: `variable` ("media" or "reach_frequency"), `effect` ("roi" or "share") and any of
    PRIOR_KEYS; `media` (T x C) holds the variable of each channel (the reach of a
    reach-and-frequency channel) and defaults to the spend; `frequency` (T x C) is read in the
    columns of the reach-and-frequency channels. `kpi_value` is the currency value of one unit
    of a KPI that is a count.
    """
    kpi = np.asarray(kpi, dtype=np.float64)
    spend = np.asarray(spend, dtype=np.float64)
    base = np.asarray(base, dtype=np.float64)
    media = spend if media is None else np.asarray(media, dtype=np.float64)
    _check_inputs(kpi, spend, base, max_lag, media, kpi_value)
    if coef_sd is not None:
        coef_sd = np.asarray(coef_sd, dtype=np.float64)
        if coef_sd.shape != (base.shape[1],) or not np.all(np.isfinite(coef_sd)) or bool(np.any(coef_sd <= 0.0)):
            raise ValueError("coef_sd must hold one positive, finite width for each base column")
    if not (math.isfinite(group_rho) and 0.0 <= group_rho < 1.0):
        raise ValueError("group_rho must be in [0, 1)")
    if group is not None:
        if len(group) != spend.shape[1] or any(not isinstance(g, (int, np.integer)) or g < -1 for g in group):
            raise ValueError("group must hold one whole number from -1 for each channel")
        group = np.asarray(group, dtype=np.int64)
    y, y_mean, y_std = scale_kpi(kpi)
    scaled, medians = scale_media(media)
    data = ModelData(
        y=y,
        media=scaled,
        media_median=medians,
        base=base,
        spend_total=spend.sum(axis=0),
        y_mean=y_mean,
        y_std=y_std,
        max_lag=max_lag,
        kpi_total=float(kpi.sum()),
        kpi_value=kpi_value,
        coef_sd=coef_sd,
        group=group,
        group_rho=group_rho,
    )
    if channels is None:
        return data
    if len(channels) != data.n_channels:
        raise ValueError("channels must describe every column")
    data.is_rf = np.array([ch.get("variable", "media") == "reach_frequency" for ch in channels])
    data.is_share = np.array([ch.get("effect", "roi") == "share" for ch in channels])
    data.ec_mu = np.where(data.is_rf, RF_EC_MU, EC_MU)
    data.ec_sd = np.where(data.is_rf, RF_EC_SD, EC_SD)
    for i, ch in enumerate(channels):
        for key in PRIOR_KEYS:
            if key in ch:
                getattr(data, key)[i] = float(ch[key])
    for i in range(data.n_channels):
        positive = [key for key in PRIOR_KEYS if key not in ("roi_mu", "ec_mu", "slope_mu")]
        values = {key: float(getattr(data, key)[i]) for key in PRIOR_KEYS}
        if not all(math.isfinite(v) for v in values.values()) or any(values[key] <= 0.0 for key in positive):
            raise ValueError(f"channel {i} has a prior parameter out of range")
        if not data.is_rf[i]:
            mass = _norm_cdf((EC_HI - values["ec_mu"]) / values["ec_sd"]) - _norm_cdf((EC_LO - values["ec_mu"]) / values["ec_sd"])
            if mass < EC_MASS_MIN:
                raise ValueError(f"channel {i} has a prior of ec outside its range")
        try:
            constants = [
                _log_beta(values["share_a"], values["share_b"]),
                _log_beta(values["alpha_a"], values["alpha_b"]),
                1.0 / (values["roi_sd"] * values["roi_sd"]),
                1.0 / (values["ec_sd"] * values["ec_sd"]),
                1.0 / (values["slope_sd"] * values["slope_sd"]),
            ]
        except (OverflowError, ZeroDivisionError):
            constants = [math.nan]
        if not all(math.isfinite(v) for v in constants):
            raise ValueError(f"channel {i} has a prior parameter out of range")
    if data.n_rf > 0:
        if frequency is None:
            raise ValueError("a reach-and-frequency channel needs its frequency")
        data.frequency = np.asarray(frequency, dtype=np.float64)
        for i in np.flatnonzero(data.is_rf):
            f = data.frequency[:, i] if data.frequency.shape == media.shape else np.array([math.nan])
            if f.shape != kpi.shape or not np.all(np.isfinite(f)) or bool(np.any(f < 0.0)):
                raise ValueError(f"the frequency of channel {i} is not a series of numbers that are not negative")
            if bool(np.any((f > 0.0) != (media[:, i] > 0.0))):
                raise ValueError(f"the frequency of channel {i} must be 0 exactly where its reach is 0")
    if bool(data.is_share.any()) and data.kpi_total <= 0.0:
        raise ValueError("a share needs a KPI total above 0")
    roi_without_spend = ~data.is_share & (data.spend_total <= 0.0)
    if bool(roi_without_spend.any()):
        raise ValueError("a channel without spend cannot have an ROI")
    return data


def _check_inputs(kpi: np.ndarray, spend: np.ndarray, base: np.ndarray, max_lag: int, media: np.ndarray, kpi_value: float) -> None:
    """The inputs no model can be built from (MODEL.md "Input errors")."""
    n = kpi.shape[0]
    if kpi.ndim != 1 or n == 0 or not np.all(np.isfinite(kpi)):
        raise ValueError("the KPI must be a series of finite numbers")
    for name, series in (("spend", spend), ("media", media)):
        if series.ndim != 2 or series.shape[0] != n or not np.all(np.isfinite(series)) or bool(np.any(series < 0.0)):
            raise ValueError(f"{name} must hold one series a channel, as long as the KPI, of numbers that are not negative")
    if media.shape != spend.shape:
        raise ValueError("spend and media must hold the same channels")
    if base.ndim != 2 or base.shape[0] != n or not np.all(np.isfinite(base)):
        raise ValueError("the base columns must be as long as the KPI and finite")
    if not (0 <= max_lag <= n):
        raise ValueError("max_lag must be between 0 and the number of periods")
    if not (math.isfinite(kpi_value) and kpi_value > 0.0):
        raise ValueError("the value of a unit of KPI must be positive")


def paid_total_prior(kpi_total: float, spend_total: np.ndarray) -> tuple[float, float]:
    """The ROI prior of the channels with spend when the KPI is a count without a value per
    unit (MODEL.md "Channels"): (roi_mu, roi_sd) of one LogNormal, in units of KPI per currency,
    under which the channels together explain PAID_SHARE_MEAN of the KPI, give or take
    PAID_SHARE_SD. `spend_total` holds the totals of the channels with spend."""
    spend_total = np.asarray(spend_total, dtype=np.float64)
    if not (math.isfinite(kpi_total) and kpi_total > 0.0 and spend_total.size > 0 and np.all(np.isfinite(spend_total)) and bool(np.all(spend_total > 0.0))):
        raise ValueError("the prior of the paid total needs a KPI total and spend totals above 0")
    mean = PAID_SHARE_MEAN * kpi_total / float(spend_total.sum())
    sd = PAID_SHARE_SD * kpi_total / math.sqrt(float(np.sum(spend_total**2)))
    sigma = math.sqrt(math.log(sd * sd / (mean * mean) + 1.0))
    return math.log(mean) - 0.5 * sigma * sigma, sigma


# The steps a screen offers for the priors of alpha and of the ec of a media channel (MODEL.md
# "Priors as they are asked"): (alpha_a, alpha_b) and (ec_mu, ec_sd).
ALPHA_QUICK_A, ALPHA_QUICK_B = 1.0, 3.0
ALPHA_LASTING_A, ALPHA_LASTING_B = 3.0, 2.0
EC_EARLY_MU, EC_EARLY_SD = 0.4, 0.4
EC_LATE_MU, EC_LATE_SD = 2.0, 1.0


def weeks_to_half(alpha: float, max_lag: int = MAX_LAG) -> float:
    """The time, in periods from the start of the period of delivery, by which half of a
    channel's effect has arrived under the normalised weights of `adstock`: the `h` with
    (1 - alpha^h) / (1 - alpha^(max_lag + 1)) = 1/2."""
    if not 0.0 < alpha < 1.0:
        return math.nan
    return math.log(1.0 - 0.5 * (1.0 - alpha ** (max_lag + 1))) / math.log(alpha)


# A range given for a prior is read as the middle PRIOR_RANGE_MASS of it; RANGE_Z is the
# standard normal quantile at (1 + PRIOR_RANGE_MASS) / 2.
PRIOR_RANGE_MASS = 0.9
RANGE_Z = 1.6448536269514722


def roi_prior_from_range(low: float, high: float) -> tuple[float, float]:
    """(roi_mu, roi_sd) of the LogNormal whose middle PRIOR_RANGE_MASS is `low` to `high`
    (MODEL.md "Priors as they are asked")."""
    if not (math.isfinite(low) and math.isfinite(high) and 0.0 < low < high):
        raise ValueError("a range needs 0 < low < high")
    sd = (math.log(high) - math.log(low)) / (2.0 * RANGE_Z)
    if sd <= 0.0:
        raise ValueError("a range needs 0 < low < high")
    return 0.5 * (math.log(low) + math.log(high)), sd


def roi_prior_range(roi_mu: float, roi_sd: float) -> tuple[float, float]:
    """The middle PRIOR_RANGE_MASS of a LogNormal(roi_mu, roi_sd), low to high: what a screen
    says of a prior; it inverts roi_prior_from_range. NaN unless roi_sd is positive."""
    if not (math.isfinite(roi_mu) and math.isfinite(roi_sd) and roi_sd > 0.0):
        return math.nan, math.nan
    return math.exp(roi_mu - RANGE_Z * roi_sd), math.exp(roi_mu + RANGE_Z * roi_sd)


def roi_prior_from_estimate(estimate: float, standard_error: float) -> tuple[float, float]:
    """(roi_mu, roi_sd) of the LogNormal with mean `estimate` and standard deviation
    `standard_error`: the result of an experiment as a prior."""
    if not (math.isfinite(estimate) and math.isfinite(standard_error) and estimate > 0.0 and standard_error > 0.0):
        raise ValueError("an estimate and its standard error must be positive")
    sigma = math.sqrt(math.log1p(standard_error * standard_error / (estimate * estimate)))
    if not (math.isfinite(sigma) and sigma > 0.0):
        raise ValueError("an estimate and its standard error must be positive")
    return math.log(estimate) - 0.5 * sigma * sigma, sigma


def roi_prior_above(roi_mu: float, roi_sd: float, value: float = 1.0) -> float:
    """The probability a LogNormal(roi_mu, roi_sd) puts above `value`: what a screen says of
    a prior ("an ROI above 1 with probability ...")."""
    if not (roi_sd > 0.0 and value > 0.0):
        return math.nan
    return _norm_cdf((roi_mu - math.log(value)) / roi_sd)


def _sigmoid(v: np.ndarray) -> np.ndarray:
    return 1.0 / (1.0 + np.exp(-v))


def _log_sigmoid(v: np.ndarray) -> np.ndarray:
    return -np.logaddexp(0.0, -v)


def _norm_cdf(z: float) -> float:
    return 0.5 * (1.0 + math.erf(z / math.sqrt(2.0)))


# trigamma(x) is shifted up to this argument by the recurrence before its asymptotic series is
# used: the first term left out of the series is then below 1e-15 of the value.
TRIGAMMA_SHIFT = 20.0


def trigamma(x: float) -> float:
    """The derivative of the digamma function, for x > 0: the variance of log(G) for G ~ Gamma(x),
    so that trigamma(a) + trigamma(b) is the variance of logit(p) for p ~ Beta(a, b).
    trigamma(x) = trigamma(x + 1) + 1 / x^2 up to TRIGAMMA_SHIFT, then the asymptotic series
    1/x + 1/(2x^2) + 1/(6x^3) - 1/(30x^5) + 1/(42x^7) - 1/(30x^9)."""
    total = 0.0
    while x < TRIGAMMA_SHIFT:
        total += 1.0 / (x * x)
        x += 1.0
    inv = 1.0 / x
    inv2 = inv * inv
    series = inv * (1.0 + inv * (0.5 + inv * (1.0 / 6.0 + inv2 * (-1.0 / 30.0 + inv2 * (1.0 / 42.0 - inv2 / 30.0)))))
    return total + series


def _log_beta(a: float, b: float) -> float:
    return math.lgamma(a) + math.lgamma(b) - math.lgamma(a + b)


def unpack(theta: np.ndarray, data: ModelData) -> dict[str, np.ndarray]:
    """Splits the unconstrained vector of a model of `data`: log_roi, logit_alpha, ec_raw,
    log_slope, b, log_sigma.

    The blocks keep the names of a model of spend alone. `log_roi` holds the effect of every
    channel (the logit of the share for a share channel) and `ec_raw` its half-saturation
    coordinate (log(ec - RF_EC_SHIFT) for a reach-and-frequency channel); `log_slope` has one
    value per reach-and-frequency channel, in channel order.
    """
    c, n_rf, n_base = data.n_channels, data.n_rf, data.n_base
    theta = np.asarray(theta, dtype=np.float64)
    if theta.size != 3 * c + n_rf + n_base + 1:
        raise ValueError("theta has the wrong length")
    return {
        "log_roi": theta[:c],
        "logit_alpha": theta[c : 2 * c],
        "ec_raw": theta[2 * c : 3 * c],
        "log_slope": theta[3 * c : 3 * c + n_rf],
        "b": theta[3 * c + n_rf : 3 * c + n_rf + n_base],
        "log_sigma": theta[3 * c + n_rf + n_base :],
    }


def constrain(theta: np.ndarray, data: ModelData) -> dict[str, np.ndarray]:
    """Unconstrained vector to the parameters of a model of `data`, its channels read as it
    describes them: `effect` (the ROI or the share of each channel), `roi` in currency per
    currency (NaN for a channel without spend), `share` (the share of the KPI total, of every
    channel), `alpha`, `ec`, `slope` (1 outside reach and frequency), `b` and `sigma`.
    """
    n_channels = data.n_channels
    p = unpack(theta, data)
    with np.errstate(over="ignore"):
        effect = np.where(data.is_share, _sigmoid(p["log_roi"]), np.exp(p["log_roi"]))
        ec = np.where(
            data.is_rf, RF_EC_SHIFT + np.exp(p["ec_raw"]), EC_LO + (EC_HI - EC_LO) * _sigmoid(p["ec_raw"])
        )
    slope = np.ones(n_channels)
    slope[data.is_rf] = np.exp(p["log_slope"])
    total = effect * data.effect_scale
    with np.errstate(divide="ignore", invalid="ignore"):
        roi = np.where(data.spend_total > 0.0, total * data.kpi_value / data.spend_total, np.nan)
    return {
        "effect": effect,
        "roi": roi,
        "share": total / data.kpi_total,
        "alpha": _sigmoid(p["logit_alpha"]),
        "ec": ec,
        "slope": slope,
        "b": p["b"].copy(),
        "sigma": np.exp(p["log_sigma"]),
    }


def unconstrain(
    effect: np.ndarray,
    alpha: np.ndarray,
    ec: np.ndarray,
    b: np.ndarray,
    sigma: float,
    data: ModelData,
    slope: np.ndarray | None = None,
) -> np.ndarray:
    """Parameters of a model of `data` to the unconstrained vector (the inverse of constrain()).
    `effect` is the ROI of each channel, its share for a share channel; `slope` has one value
    per reach-and-frequency channel and may be left out when there is none."""
    effect = np.asarray(effect, dtype=np.float64)
    alpha = np.asarray(alpha, dtype=np.float64)
    ec = np.asarray(ec, dtype=np.float64)
    frac = (ec - EC_LO) / (EC_HI - EC_LO)
    with np.errstate(divide="ignore", invalid="ignore"):
        effect_raw = np.where(data.is_share, np.log(effect) - np.log1p(-effect), np.log(effect))
        ec_raw = np.where(data.is_rf, np.log(ec - RF_EC_SHIFT), np.log(frac) - np.log1p(-frac))
    slope_raw = np.log(np.asarray(slope if slope is not None else [], dtype=np.float64))
    return np.concatenate(
        [
            effect_raw,
            np.log(alpha) - np.log1p(-alpha),
            ec_raw,
            slope_raw,
            np.asarray(b, dtype=np.float64),
            [math.log(sigma)],
        ]
    )


def frequency_hill(frequency: np.ndarray, ec: float, slope: float) -> np.ndarray:
    """Hill saturation of a frequency: f^slope / (f^slope + ec^slope), 0 where there is none."""
    f = np.asarray(frequency, dtype=np.float64)
    g = np.zeros_like(f)
    seen = f > 0.0
    g[seen] = 1.0 / (1.0 + np.exp(slope * (math.log(ec) - np.log(f[seen]))))
    return g


def channel_shape(data: ModelData, c: int, alpha: float, ec: float, slope: float = 1.0) -> np.ndarray:
    """The shape of channel `c` over time, before it is divided by its sum (MODEL.md "Media
    transforms"): hill(adstock(media)), or adstock(reach * hill(frequency))."""
    if data.is_rf[c]:
        return adstock(data.media[:, c] * frequency_hill(data.frequency[:, c], ec, slope), alpha, data.max_lag)
    return hill(adstock(data.media[:, c], alpha, data.max_lag), ec)


def media_shapes(
    data: ModelData, alpha: np.ndarray, ec: np.ndarray, slope: np.ndarray | None = None
) -> np.ndarray:
    """h[t, c], the shape of every channel. `slope` has one value per channel."""
    h = np.empty_like(data.media)
    for c in range(data.n_channels):
        h[:, c] = channel_shape(data, c, alpha[c], ec[c], 1.0 if slope is None else slope[c])
    return h


def grouped_roi(data: ModelData) -> list[list[int]]:
    """The channels whose log ROIs share a joint prior (MODEL.md "Groups of media"): for each group
    with at least two channels with an ROI, those channels in order; none when group_rho is 0."""
    if data.group_rho == 0.0:
        return []
    out = []
    for g in sorted({int(g) for g in data.group if g >= 0}):
        members = [i for i in range(data.n_channels) if data.group[i] == g and not data.is_share[i]]
        if len(members) >= 2:
            out.append(members)
    return out


def group_roi_prior(x: np.ndarray, mu: np.ndarray, sd: np.ndarray, rho: float) -> tuple[float, np.ndarray]:
    """The joint log density of the log ROIs `x` of one group, each Normal(mu, sd) and any two
    correlated by `rho`, and its gradient (MODEL.md "Groups of media")."""
    n = x.size
    z = (x - mu) / sd
    q, s = float(z @ z), float(z.sum())
    shrink = rho / (1.0 + (n - 1) * rho)
    lp = -0.5 * (q - shrink * s * s) / (1.0 - rho) - float(np.sum(np.log(sd))) - 0.5 * n * LOG_2PI
    lp -= 0.5 * ((n - 1) * math.log(1.0 - rho) + math.log(1.0 + (n - 1) * rho))
    return lp, -(z - shrink * s) / ((1.0 - rho) * sd)


def logp_and_grad(theta: np.ndarray, data: ModelData) -> tuple[float, np.ndarray]:
    """Log posterior density on the unconstrained scale, with all constants, and its gradient."""
    c, k, t = data.n_channels, data.n_base, data.n_times
    p = unpack(theta, data)
    log_roi, logit_alpha, ec_raw, b = p["log_roi"], p["logit_alpha"], p["ec_raw"], p["b"]
    log_slope = p["log_slope"]
    log_sigma = float(p["log_sigma"][0])
    share, rf = data.is_share, data.is_rf
    with np.errstate(over="ignore"):
        effect = np.where(share, _sigmoid(log_roi), np.exp(log_roi))
        alpha = _sigmoid(logit_alpha)
        ec_frac = _sigmoid(ec_raw)
        ec = np.where(rf, RF_EC_SHIFT + np.exp(ec_raw), EC_LO + (EC_HI - EC_LO) * ec_frac)
    slope = np.exp(log_slope)
    sigma = math.exp(log_sigma)
    gain = effect * data.effect_scale / data.y_std

    mean = data.base @ b
    q = np.empty((t, c))
    dq_dalpha = np.empty((t, c))
    dq_dec = np.empty((t, c))
    dq_dslope = np.empty((t, data.n_rf))
    j = 0
    for i in range(c):
        x = data.media[:, i]
        if rf[i]:
            f = data.frequency[:, i]
            seen = f > 0.0
            log_ratio = np.zeros(t)
            log_ratio[seen] = np.log(f[seen]) - math.log(ec[i])
            g = frequency_hill(f, ec[i], slope[j])
            curve = g * (1.0 - g)
            h = adstock(x * g, alpha[i], data.max_lag)
            dh_dalpha = adstock_dalpha(x * g, alpha[i], data.max_lag)
            dh_dec = adstock(x * (-slope[j] / ec[i] * curve), alpha[i], data.max_lag)
            dh_dslope = adstock(x * (curve * log_ratio), alpha[i], data.max_lag)
        else:
            a = adstock(x, alpha[i], data.max_lag)
            da = adstock_dalpha(x, alpha[i], data.max_lag)
            den = a + ec[i]
            h = a / den
            dh_dalpha = ec[i] / (den * den) * da
            dh_dec = -a / (den * den)
        total = h.sum()
        q[:, i] = h / total
        dq_dalpha[:, i] = dh_dalpha / total - h * dh_dalpha.sum() / (total * total)
        dq_dec[:, i] = dh_dec / total - h * dh_dec.sum() / (total * total)
        if rf[i]:
            dq_dslope[:, j] = dh_dslope / total - h * dh_dslope.sum() / (total * total)
            j += 1
        mean = mean + gain[i] * q[:, i]

    resid = data.y - mean
    ss = float(resid @ resid)
    var = sigma * sigma

    log_roi_sd = np.array([math.log(v) for v in data.roi_sd])
    log_ec_sd = np.array([math.log(v) for v in data.ec_sd])
    share_norm = np.array([_log_beta(a, b_) for a, b_ in zip(data.share_a, data.share_b)])
    alpha_norm = np.array([_log_beta(a, b_) for a, b_ in zip(data.alpha_a, data.alpha_b)])
    pooled = grouped_roi(data)
    own = np.array([not any(i in members for members in pooled) for i in range(c)])
    lp = float(
        np.sum(
            np.where(
                share,
                data.share_a * _log_sigmoid(log_roi) + data.share_b * _log_sigmoid(-log_roi) - share_norm,
                np.where(own, -0.5 * ((log_roi - data.roi_mu) / data.roi_sd) ** 2 - log_roi_sd - 0.5 * LOG_2PI, 0.0),
            )
        )
    )
    roi_prior_grad = -(log_roi - data.roi_mu) / data.roi_sd**2
    for members in pooled:
        group_lp, group_grad = group_roi_prior(log_roi[members], data.roi_mu[members], data.roi_sd[members], data.group_rho)
        lp += group_lp
        roi_prior_grad[members] = group_grad
    lp += float(
        np.sum(data.alpha_a * _log_sigmoid(logit_alpha) + data.alpha_b * _log_sigmoid(-logit_alpha) - alpha_norm)
    )
    lp += float(
        np.sum(
            np.where(
                rf,
                -0.5 * ((ec_raw - data.ec_mu) / data.ec_sd) ** 2 - log_ec_sd - 0.5 * LOG_2PI,
                -0.5 * ((ec - data.ec_mu) / data.ec_sd) ** 2
                - log_ec_sd
                - 0.5 * LOG_2PI
                - data.ec_log_norm
                + math.log(EC_HI - EC_LO)
                + _log_sigmoid(ec_raw)
                + _log_sigmoid(-ec_raw),
            )
        )
    )
    if data.n_rf > 0:
        slope_mu, slope_sd = data.slope_mu[rf], data.slope_sd[rf]
        lp += float(np.sum(-0.5 * ((log_slope - slope_mu) / slope_sd) ** 2 - np.log(slope_sd) - 0.5 * LOG_2PI))
    lp += float(np.sum(-0.5 * (b / data.coef_sd) ** 2 - np.log(data.coef_sd) - 0.5 * LOG_2PI))
    lp += math.log(2.0) - 0.5 * var / SIGMA_SD**2 - math.log(SIGMA_SD) - 0.5 * LOG_2PI + log_sigma
    lp += -0.5 * ss / var - t * log_sigma - 0.5 * t * LOG_2PI

    r = resid / var
    dec_draw = (EC_HI - EC_LO) * ec_frac * (1.0 - ec_frac)
    pull = gain * (r @ q)
    pull_ec = gain * (r @ dq_dec)
    grad_parts = [
        np.where(
            share,
            pull * (1.0 - effect) + data.share_a - (data.share_a + data.share_b) * effect,
            pull + roi_prior_grad,
        ),
        gain * (r @ dq_dalpha) * alpha * (1.0 - alpha) + (data.alpha_a - (data.alpha_a + data.alpha_b) * alpha),
        np.where(
            rf,
            pull_ec * (ec - RF_EC_SHIFT) - (ec_raw - data.ec_mu) / data.ec_sd**2,
            (pull_ec - (ec - data.ec_mu) / data.ec_sd**2) * dec_draw + (1.0 - 2.0 * ec_frac),
        ),
    ]
    if data.n_rf > 0:
        grad_parts.append(gain[rf] * (r @ dq_dslope) * slope - (log_slope - slope_mu) / slope_sd**2)
    grad_parts += [data.base.T @ r - b / data.coef_sd**2, [-t + ss / var - var / SIGMA_SD**2 + 1.0]]
    return lp, np.concatenate(grad_parts)


# --- Results in KPI units --------------------------------------------------------------------


def decompose(theta: np.ndarray, data: ModelData) -> tuple[np.ndarray, np.ndarray]:
    """Baseline (T) and per-channel contributions (T x C) in KPI units; they sum to the fit."""
    p = constrain(theta, data)
    h = media_shapes(data, p["alpha"], p["ec"], p["slope"])
    contrib = p["effect"] * data.effect_scale * h / h.sum(axis=0)
    baseline = data.base @ p["b"] * data.y_std + data.y_mean
    return baseline, contrib


def response_curve(
    theta: np.ndarray, data: ModelData, channel: int, multipliers: np.ndarray
) -> np.ndarray:
    """Incremental KPI of one channel when its variable in every period is scaled by each
    multiplier. For reach and frequency it is the reach that is scaled, at the frequency of
    the data, so the curve is a straight line."""
    p = constrain(theta, data)
    total = p["effect"][channel] * data.effect_scale[channel]
    multipliers = np.asarray(multipliers, dtype=np.float64)
    if data.is_rf[channel]:
        return total * multipliers
    a = adstock(data.media[:, channel], p["alpha"][channel], data.max_lag)
    ec = p["ec"][channel]
    beta = total / hill(a, ec).sum()
    return np.array([beta * hill(m * a, ec).sum() for m in multipliers])


def marginal_roi(theta: np.ndarray, data: ModelData, channel: int) -> float:
    """The slope of the response curve at a multiplier of 1, in KPI value per unit of spend;
    NaN for a channel without spend (MODEL.md "Results")."""
    if not data.spend_total[channel] > 0.0:
        return math.nan
    p = constrain(theta, data)
    total = p["effect"][channel] * data.effect_scale[channel]
    if data.is_rf[channel]:
        slope = total
    else:
        a = adstock(data.media[:, channel], p["alpha"][channel], data.max_lag)
        ec = p["ec"][channel]
        beta = total / hill(a, ec).sum()
        slope = beta * (a * ec / (a + ec) ** 2).sum()
    return float(slope * data.kpi_value / data.spend_total[channel])


SUMMARY_QUANTILES = (0.05, 0.5, 0.95)


def summarize(values: np.ndarray) -> dict:
    """Mean and the quantiles of SUMMARY_QUANTILES over the first axis (the draws), each with the
    shape of what remains; NaN wherever any draw is NaN (MODEL.md "Results")."""
    values = np.asarray(values, dtype=np.float64)
    mean = values.mean(axis=0)
    q05, q50, q95 = np.quantile(values, SUMMARY_QUANTILES, axis=0)
    out = {"mean": mean, "q05": q05, "q50": q50, "q95": q95}
    missing = np.isnan(values).any(axis=0)
    return {k: np.where(missing, np.nan, v) for k, v in out.items()}


def baseline_share(baseline, totals) -> float:
    """B / (B + sum_c total[c]) with B the sum of the baseline over the periods, both summed from
    the first (MODEL.md "Results")."""
    b = 0.0
    for x in baseline:
        b += float(x)
    c = 0.0
    for x in totals:
        c += float(x)
    return b / (b + c)


def results(draws: np.ndarray, data: ModelData, multipliers: np.ndarray) -> dict:
    """What a run reports, summarised over the unconstrained draws (draws x parameters): the
    baseline (T) and contributions (T x C) in each period, and per channel its total
    contribution, ROI, contribution share, marginal ROI and response curve (C x multipliers)."""
    draws = np.asarray(draws, dtype=np.float64)
    c = data.n_channels
    baselines, contributions, totals, rois, shares, marginals, curves = [], [], [], [], [], [], []
    baseline_shares = []
    for theta in draws:
        p = constrain(theta, data)
        baseline, contrib = decompose(theta, data)
        baselines.append(baseline)
        contributions.append(contrib)
        totals.append(p["effect"] * data.effect_scale)
        baseline_shares.append(baseline_share(baseline, totals[-1]))
        rois.append(p["roi"])
        shares.append(p["share"])
        marginals.append([marginal_roi(theta, data, i) for i in range(c)])
        curves.append([response_curve(theta, data, i, multipliers) for i in range(c)])
    return {
        "baseline": summarize(np.array(baselines)),
        "contributions": summarize(np.array(contributions)),
        "baseline_share": summarize(np.array(baseline_shares)),
        "contribution": summarize(np.array(totals)),
        "roi": summarize(np.array(rois)),
        "share": summarize(np.array(shares)),
        "marginal_roi": summarize(np.array(marginals)),
        "response_curves": summarize(np.array(curves)),
    }


def spans(draws: np.ndarray, data: ModelData, kpi, spend, ranges: list[tuple[int, int]]) -> list[dict]:
    """What the run says about each span (first period, number of periods) of the data (MODEL.md
    "Results over a span"), summarised over the unconstrained draws: `kpi` and `spend` (T x C)
    are the data's, unscaled."""
    draws = np.asarray(draws, dtype=np.float64)
    kpi = np.asarray(kpi, dtype=np.float64)
    spend_all = np.asarray(spend, dtype=np.float64).reshape(data.n_times, data.n_channels)
    t, c = data.n_times, data.n_channels
    for first, periods in ranges:
        if periods < 1 or first < 0 or first + periods > t:
            raise ValueError("a span outside the data")
    per = [{"baseline": [], "within": [], "activity": [], "roi": [], "share": []} for _ in ranges]
    for theta in draws:
        p = constrain(theta, data)
        baseline, contrib = decompose(theta, data)
        total = p["effect"] * data.effect_scale
        h = media_shapes(data, p["alpha"], p["ec"], p["slope"])
        for j, (first, periods) in enumerate(ranges):
            end = first + periods
            within = np.array([sum_from_first(list(contrib[first:end, i])) for i in range(c)])
            activity = np.empty(c)
            for i in range(c):
                x = data.media[:, i].copy()
                x[first:end] = 0.0
                if data.is_rf[i]:
                    hp = adstock(x * frequency_hill(data.frequency[:, i], p["ec"][i], p["slope"][i]), p["alpha"][i], data.max_lag)
                else:
                    hp = hill(adstock(x, p["alpha"][i], data.max_lag), p["ec"][i])
                big, small = sum_from_first(list(h[:, i])), sum_from_first(list(hp))
                activity[i] = total[i] * (big - small) / big
            spent = np.array([sum_from_first(list(spend_all[first:end, i])) for i in range(c)])
            kpi_span = sum_from_first(list(kpi[first:end]))
            per[j]["baseline"].append(sum_from_first(list(baseline[first:end])))
            per[j]["within"].append(within)
            per[j]["activity"].append(activity)
            per[j]["roi"].append(np.where(spent > 0.0, activity * data.kpi_value / np.where(spent > 0.0, spent, 1.0), math.nan))
            per[j]["share"].append(within / kpi_span)
    out = []
    for j, (first, periods) in enumerate(ranges):
        end = first + periods
        out.append(
            {
                "first": first,
                "periods": periods,
                "kpi": sum_from_first(list(kpi[first:end])),
                "spend": [sum_from_first(list(spend_all[first:end, i])) for i in range(c)],
                "baseline": summarize(np.array(per[j]["baseline"])),
                "contribution": summarize(np.array(per[j]["within"]).reshape(len(draws), c)),
                "activity": summarize(np.array(per[j]["activity"]).reshape(len(draws), c)),
                "roi": summarize(np.array(per[j]["roi"]).reshape(len(draws), c)),
                "share": summarize(np.array(per[j]["share"]).reshape(len(draws), c)),
            }
        )
    return out


def _period_set(data: ModelData, spend, periods, multipliers) -> tuple[np.ndarray, np.ndarray, list[float]]:
    """The checks of a set of periods and its multipliers (MODEL.md "Response curves over
    periods"): the data's spend (T x C), the set as a mask, the multipliers as floats."""
    t, c = data.n_times, data.n_channels
    spend_all = np.asarray(spend, dtype=np.float64).reshape(t, c)
    periods = [int(p) for p in periods]
    multipliers = [float(m) for m in multipliers]
    if not periods or any(p < 0 or p >= t for p in periods):
        raise ValueError("a set of periods that is empty or reaches outside the data")
    if any(not math.isfinite(m) or m < 0.0 for m in multipliers):
        raise ValueError("a multiplier below 0 or not finite")
    inside = np.zeros(t, dtype=bool)
    inside[periods] = True
    return spend_all, inside, multipliers


def _period_channel(data: ModelData, spend_all: np.ndarray, inside: np.ndarray, i: int) -> tuple[float, float] | None:
    """The spend of channel `i` in the set and the end of the spend seen; None when it has no
    spend in the set or at all."""
    spent = sum_from_first([float(spend_all[p, i]) for p in np.flatnonzero(inside)])
    if not (spent > 0.0 and data.spend_total[i] > 0.0):
        return None
    x = data.media[:, i]
    seen = float(x[inside].max())
    return spent, (float(x.max()) / seen if seen > 0.0 else math.inf)


def _period_draw(theta: np.ndarray, data: ModelData, i: int, inside: np.ndarray, spent: float, multipliers) -> tuple[list[float], list[float]]:
    """At one draw, channel `i`'s curve over the set and its next unit's return at each multiplier."""
    p = constrain(theta, data)
    total = p["effect"][i] * data.effect_scale[i]
    alpha, ec = p["alpha"][i], p["ec"][i]
    x = data.media[:, i]
    if data.is_rf[i]:
        g = frequency_hill(data.frequency[:, i], ec, p["slope"][i])
        big = sum_from_first(list(adstock(x * g, alpha, data.max_lag)))
        part = sum_from_first(list(adstock(np.where(inside, x * g, 0.0), alpha, data.max_lag)))
        return [total * m * part / big for m in multipliers], [total * part / big * data.kpi_value / spent for _ in multipliers]
    big = sum_from_first(list(hill(adstock(x, alpha, data.max_lag), ec)))
    a_out = adstock(np.where(inside, 0.0, x), alpha, data.max_lag)
    a_in = adstock(np.where(inside, x, 0.0), alpha, data.max_lag)
    zero = sum_from_first(list(hill(a_out, ec)))
    row, slope_row = [], []
    for m in multipliers:
        a = adstock(np.where(inside, m * x, x), alpha, data.max_lag)
        row.append(total * (sum_from_first(list(hill(a, ec))) - zero) / big)
        slope = sum_from_first(list(ec * a_in / (a + ec) ** 2))
        slope_row.append(total * slope / big * data.kpi_value / spent)
    return row, slope_row


def period_curves(draws: np.ndarray, data: ModelData, spend, periods, multipliers) -> list[dict]:
    """The response curve of each channel over the set of periods `periods` (MODEL.md "Response
    curves over periods"), summarised over the unconstrained draws: per channel with spend in the
    set, its index, its spend in the set `S_P` (`spend` T x C is the data's, unscaled), the end of
    the spend seen `b_P`, and at each multiplier the curve and the next unit's return."""
    draws = np.asarray(draws, dtype=np.float64)
    spend_all, inside, multipliers = _period_set(data, spend, periods, multipliers)
    out = []
    for i in range(data.n_channels):
        found = _period_channel(data, spend_all, inside, i)
        if found is None:
            continue
        spent, boundary = found
        rows = [_period_draw(theta, data, i, inside, spent, multipliers) for theta in draws]
        out.append(
            {
                "channel": i,
                "spend": spent,
                "boundary": boundary,
                "curve": summarize(np.array([r[0] for r in rows])),
                "marginal": summarize(np.array([r[1] for r in rows])),
            }
        )
    return out


def period_trial(draws: np.ndarray, data: ModelData, spend, periods, multipliers) -> dict:
    """New amounts tried over the set of periods `periods` (MODEL.md "Response curves over
    periods", "Trying amounts"): `multipliers` one per channel of the model. Per channel with spend
    in the set its index, spend in the set, end of the spend seen, multiplier and the summaries of
    its curve, its change against the present spend and its next unit's return at the multiplier;
    the summary of the total change, the changes summed draw by draw; and the present and tried
    spend of those channels together, summed from the first."""
    draws = np.asarray(draws, dtype=np.float64)
    if len(multipliers) != data.n_channels:
        raise ValueError("not one multiplier per channel")
    spend_all, inside, multipliers = _period_set(data, spend, periods, multipliers)
    channels = []
    totals = np.zeros(len(draws))
    present, tried = 0.0, 0.0
    for i in range(data.n_channels):
        found = _period_channel(data, spend_all, inside, i)
        if found is None:
            continue
        spent, boundary = found
        m = multipliers[i]
        present += spent
        tried += m * spent
        curve, change, marginal = [], [], []
        for d, theta in enumerate(draws):
            (now, at), (_, slope) = _period_draw(theta, data, i, inside, spent, [1.0, m])
            curve.append(at)
            change.append(at - now)
            marginal.append(slope)
            totals[d] += at - now
        channels.append(
            {
                "channel": i,
                "spend": spent,
                "boundary": boundary,
                "multiplier": m,
                "curve": summarize(np.array(curve)),
                "change": summarize(np.array(change)),
                "marginal": summarize(np.array(marginal)),
            }
        )
    return {"channels": channels, "total": summarize(totals), "spend": present, "tried": tried}


def pooled_roi(draws: np.ndarray, data: ModelData, members) -> dict:
    """The ROI of the channels `members` taken together, per draw `sum total[c] v / sum S[c]` over
    the members with spend, both sums from the first member, summarised; not a number when no
    member has spend (MODEL.md "Layers")."""
    paid = [int(c) for c in members if data.spend_total[int(c)] > 0.0]
    if not paid:
        return summarize(np.full(len(draws), np.nan))
    spend = 0.0
    for c in paid:
        spend += float(data.spend_total[c])
    values = []
    for theta in np.asarray(draws, dtype=np.float64):
        total = constrain(theta, data)["effect"] * data.effect_scale
        value = 0.0
        for c in paid:
            value += float(total[c]) * data.kpi_value
        values.append(value / spend)
    return summarize(np.array(values))


def correlation(a, b) -> float:
    """Pearson's correlation of two series, means and sums from the first value; not a number
    when either has no spread."""
    n = len(a)
    ma = 0.0
    mb = 0.0
    for i in range(n):
        ma += float(a[i])
        mb += float(b[i])
    ma /= n
    mb /= n
    ab = aa = bb = 0.0
    for i in range(n):
        da = float(a[i]) - ma
        db = float(b[i]) - mb
        ab += da * db
        aa += da * da
        bb += db * db
    if not (aa > 0.0 and bb > 0.0):
        return math.nan
    return ab / math.sqrt(aa * bb)


def trade_offs(effect: np.ndarray, group_of) -> list[dict]:
    """Per channel the lowest correlation of its effect draws (chains x draws x C, pooled chain
    after chain) with another channel of its group (`group_of[c] >= 0`), that channel, and
    `trades_off` when it is below TRADE_OFF_CORRELATION (MODEL.md "Layers"). A tie goes to the
    first channel; a pair whose correlation is not a number is passed over."""
    effect = np.asarray(effect, dtype=np.float64)
    flat = effect.reshape(-1, effect.shape[2])
    c = flat.shape[1]
    out = []
    for i in range(c):
        lowest, partner = math.nan, -1
        for j in range(c):
            if j == i or group_of[i] < 0 or group_of[j] != group_of[i]:
                continue
            r = correlation(flat[:, i], flat[:, j])
            if not math.isnan(r) and (partner < 0 or r < lowest):
                lowest, partner = r, j
        out.append({"correlation": lowest, "partner": partner, "trades_off": partner >= 0 and lowest < TRADE_OFF_CORRELATION})
    return out


LEVELS = ("high", "medium", "low")


def lower_label(*labels: str) -> str:
    """The lowest of the labels (MODEL.md "Layers"); `low` when none is given."""
    return max(labels, key=LEVELS.index, default="low")


# Budget reallocation (MODEL.md "Budget reallocation"): how far each channel's spend may move by
# default, as a share of its present spend, and the steps the budget is given out in.
REALLOCATION_RANGE = 0.3
REALLOCATION_STEPS = 1000


class _Curves:
    """The response curve of one channel in every draw, kept in the form a step needs: for a
    media channel its adstocked variable, `ec` and `beta`, for reach and frequency its total.
    Sums run from the first period and the means from the first draw, as the engine adds them."""

    def __init__(self, draws: np.ndarray, data: ModelData, channel: int) -> None:
        self.rf = bool(data.is_rf[channel])
        self.parts = []
        for theta in draws:
            p = constrain(theta, data)
            total = float(p["effect"][channel] * data.effect_scale[channel])
            if self.rf:
                self.parts.append((None, 0.0, total))
                continue
            a = [float(x) for x in adstock(data.media[:, channel], p["alpha"][channel], data.max_lag)]
            ec = float(p["ec"][channel])
            saturated = 0.0
            for x in a:
                saturated += x / (x + ec)
            self.parts.append((a, ec, total / saturated))

    def values(self, m: float) -> list[float]:
        """The curve at multiplier m in each draw."""
        out = []
        for a, ec, beta in self.parts:
            if a is None:
                out.append(beta * m)
                continue
            total = 0.0
            for x in a:
                scaled = m * x
                total += scaled / (scaled + ec)
            out.append(beta * total)
        return out


def _mean(values: list[float]) -> float:
    total = 0.0
    for v in values:
        total += v
    return total / len(values)


def reallocate(
    draws: np.ndarray,
    data: ModelData,
    budget: float | None = None,
    lower: np.ndarray | None = None,
    upper: np.ndarray | None = None,
    steps: int = REALLOCATION_STEPS,
) -> dict:
    """The spend of each channel that gives the most KPI, on average over the draws, for a total
    budget, each channel between lower and upper times its present spend scaled to the budget
    (MODEL.md "Budget reallocation"), and what it gives, summarised over the draws."""
    draws = np.asarray(draws, dtype=np.float64)
    c = data.n_channels
    spend = data.spend_total
    lower = np.full(c, 1.0 - REALLOCATION_RANGE) if lower is None else np.asarray(lower, dtype=np.float64)
    upper = np.full(c, 1.0 + REALLOCATION_RANGE) if upper is None else np.asarray(upper, dtype=np.float64)
    if lower.shape != (c,) or upper.shape != (c,):
        raise ValueError("lower and upper need one bound per channel")
    for i in range(c):
        if not (0.0 <= lower[i] <= upper[i] < math.inf):
            raise ValueError(f"the bounds of channel {i} are not 0 <= lower <= upper, finite")
    if budget is not None and not (math.isfinite(budget) and budget >= 0.0):
        raise ValueError("the budget is not a finite number at or above 0")
    if steps < 1:
        raise ValueError("there must be at least one step")
    moving = [i for i in range(c) if spend[i] > 0.0]
    present = 0.0
    for i in moving:
        present += spend[i]
    asked = present if budget is None else float(budget)
    # The present spend scaled to the budget: each channel's bounds follow it.
    g = asked / present if present > 0.0 else 1.0
    low = [lower[i] * (g * spend[i]) for i in range(c)]
    high = [upper[i] * (g * spend[i]) for i in range(c)]
    low_total = 0.0
    high_total = 0.0
    for i in moving:
        low_total += low[i]
        high_total += high[i]
    used = min(max(asked, low_total), high_total)
    step = (used - low_total) / steps
    taken = [0] * c

    def at(i: int, k: int) -> float:
        """Channel i's spend after k steps."""
        return low[i] + k * step

    curves = {i: _Curves(draws, data, i) for i in moving}
    current = {i: curves[i].values(at(i, 0) / spend[i]) for i in moving}

    def gain(i: int) -> float:
        ahead = curves[i].values(at(i, taken[i] + 1) / spend[i])
        return _mean([x - y for x, y in zip(ahead, current[i])])

    gains = {i: gain(i) for i in moving}
    if step > 0.0:
        for _ in range(steps):
            best = -1
            for i in moving:
                if at(i, taken[i] + 1) > high[i]:
                    continue
                if best < 0 or gains[i] > gains[best]:
                    best = i
            if best < 0:
                break
            taken[best] += 1
            current[best] = curves[best].values(at(best, taken[best]) / spend[best])
            gains[best] = gain(best)
    after = np.array([at(i, taken[i]) if spend[i] > 0.0 else 0.0 for i in range(c)])
    before_draws = np.array([[float(p["effect"][i] * data.effect_scale[i]) for i in range(c)] for p in (constrain(t, data) for t in draws)])
    after_draws = before_draws.copy()
    for i in moving:
        after_draws[:, i] = curves[i].values(after[i] / spend[i])
    with np.errstate(divide="ignore", invalid="ignore"):
        roi_after = np.where(after > 0.0, after_draws * data.kpi_value / after, np.nan)
    total_before = before_draws.sum(axis=1)
    total_after = after_draws.sum(axis=1)
    return {
        "budget": used,
        "spend_before": spend.copy(),
        "spend_after": after,
        "steps_taken": taken,
        "contribution_before": summarize(before_draws),
        "contribution_after": summarize(after_draws),
        "roi_after": summarize(roi_after),
        "total_before": summarize(total_before),
        "total_after": summarize(total_after),
        "uplift": summarize(total_after - total_before),
    }


def future_base_design(
    n_times: int,
    config: dict,
    horizon: int,
    controls: list[np.ndarray],
    planned: list[np.ndarray | None],
) -> tuple[np.ndarray, list[int]]:
    """The baseline columns of the `horizon` periods after `n_times` (MODEL.md "Forecast"): the
    trend at its last knot, the seasonality and the weekdays continued, each control's planned values standardised
    with its history, or 0 (its mean) where there are none. Returns the rows (horizon x K) and the
    controls assumed at their mean. A control past the end of `planned` is at its mean."""
    if horizon < 0:
        raise ValueError("the horizon is negative")
    if len(planned) > len(controls):
        raise ValueError(f"the plan of control {len(controls)} has no control")
    planned = list(planned) + [None] * (len(controls) - len(planned))
    t = np.arange(n_times, n_times + horizon, dtype=np.float64)
    knots = np.zeros((horizon, config["n_knots"]))
    knots[:, -1] = 1.0
    cols = [knots]
    for k in range(1, config["fourier_order"] + 1):
        angle = 2.0 * math.pi * k * t / config["period"]
        cols.append(np.column_stack([np.sin(angle), np.cos(angle)]))
    cols.append(weekday_design(horizon, first_weekday(config), n_times))
    assumed = []
    for j, (history, future) in enumerate(zip(controls, planned)):
        if future is None:
            assumed.append(j)
            cols.append(np.zeros((horizon, 1)))
            continue
        history = np.asarray(history, dtype=np.float64)
        future = np.asarray(future, dtype=np.float64)
        if future.shape != (horizon,) or not np.all(np.isfinite(future)):
            raise ValueError(f"the plan of control {j} is not {horizon} finite numbers")
        std = float(history.std())
        column = (future - history.mean()) / std if std > 0.0 else np.zeros(horizon)
        cols.append(column[:, None])
    return np.column_stack(cols), assumed


def plan_parts(
    p: dict, data: ModelData, future_base: np.ndarray, scaled: np.ndarray, frequency: np.ndarray | None
) -> tuple[np.ndarray, np.ndarray]:
    """The baseline (H) and each channel's contribution (H x C) over the periods of a plan, in KPI
    units, under the constrained parameters `p`: `scaled` (H x C) is the planned variable over
    the channel's median (MODEL.md "Forecast")."""
    horizon, c = future_base.shape[0], data.n_channels
    baseline = future_base @ p["b"] * data.y_std + data.y_mean
    contrib = np.empty((horizon, c))
    for i in range(c):
        x = np.concatenate([data.media[:, i], scaled[:, i]])
        if data.is_rf[i]:
            f = np.concatenate([data.frequency[:, i], frequency[:, i]])
            h = adstock(x * frequency_hill(f, p["ec"][i], p["slope"][i]), p["alpha"][i], data.max_lag)
        else:
            h = hill(adstock(x, p["alpha"][i], data.max_lag), p["ec"][i])
        total = p["effect"][i] * data.effect_scale[i]
        contrib[:, i] = total * h[data.n_times :] / h[: data.n_times].sum()
    return baseline, contrib


def check_plan(
    data: ModelData, future_base: np.ndarray, media: np.ndarray, frequency: np.ndarray | None
) -> np.ndarray | None:
    """Raises on a plan `forecast` refuses (MODEL.md "Forecast"); returns the frequency as an array."""
    horizon = future_base.shape[0]
    c = data.n_channels
    if media.shape != (horizon, c) or not np.all(np.isfinite(media)) or bool(np.any(media < 0.0)):
        raise ValueError("the plan needs, per channel, a variable that is not negative in every period")
    if data.n_rf > 0:
        frequency = np.asarray(frequency, dtype=np.float64)
        if frequency.shape != (horizon, c) or not np.all(np.isfinite(frequency[:, data.is_rf])) or bool(
            np.any(frequency[:, data.is_rf] < 0.0)
        ):
            raise ValueError("the plan needs the frequency of every reach-and-frequency channel")
    if future_base.shape[1] != data.n_base:
        raise ValueError("future_base must have the columns of the baseline")
    return frequency


def forecast(
    draws: np.ndarray,
    data: ModelData,
    future_base: np.ndarray,
    media: np.ndarray,
    frequency: np.ndarray | None = None,
    noise_seed: int | None = None,
) -> dict:
    """The KPI over the periods of a plan (MODEL.md "Forecast"): `future_base` (H x K) from
    future_base_design(), `media` (H x C) each channel's planned variable in the data's units,
    `frequency` (H x C) read in the reach-and-frequency channels. Summarised over the draws."""
    draws = np.asarray(draws, dtype=np.float64)
    future_base = np.asarray(future_base, dtype=np.float64)
    media = np.asarray(media, dtype=np.float64)
    horizon = future_base.shape[0]
    frequency = check_plan(data, future_base, media, frequency)
    scaled = media / data.media_median
    rng = None if noise_seed is None else Rng(noise_seed, 0)
    baselines, contributions, expected, predicted = [], [], [], []
    for theta in draws:
        p = constrain(theta, data)
        baseline, contrib = plan_parts(p, data, future_base, scaled, frequency)
        fit = baseline + contrib.sum(axis=1)
        baselines.append(baseline)
        contributions.append(contrib)
        expected.append(fit)
        if rng is not None:
            noise = float(p["sigma"][0]) * data.y_std
            predicted.append(np.array([fit[h] + noise * rng.normal() for h in range(horizon)]))
    contributions = np.array(contributions)
    expected = np.array(expected)
    out = {
        "baseline": summarize(np.array(baselines)),
        "contributions": summarize(contributions),
        "expected": summarize(expected),
        "channel_totals": summarize(contributions.sum(axis=1)),
        "uplift": summarize(contributions.sum(axis=(1, 2))),
        "expected_total": summarize(expected.sum(axis=1)),
    }
    if rng is not None:
        predicted = np.array(predicted)
        out["predicted"] = summarize(predicted)
        out["predicted_total"] = summarize(predicted.sum(axis=1))
    return out


# Evaluation of an event (MODEL.md "Evaluation of an event"): the days whose mean spend is the
# pace of the advertising, the check windows, and the rule of the label ("Reliability labels").
EVENT_PACE_DAYS = 56
EVENT_CHECKS = 4
EVENT_CHECK_BAND = 0.1
EVENT_CHECKS_LOW = 2
EVENT_CHECK_WIDTH = 1.25
# How much the multiplier changes, with a control at its usual level, for it to have moved with the event.
EVENT_USUAL_CHANGE = 0.05


def event_pace(x, start: int) -> float:
    """The pace of a channel's variable before day `start`: its mean over the EVENT_PACE_DAYS days
    before it (all of them when fewer), the sum from the first day; 0 with no day before."""
    days = [float(v) for v in x[max(0, start - EVENT_PACE_DAYS) : start]]
    return sum_from_first(days) / len(days) if days else 0.0


def check_windows(start: int, length: int, declared: list[tuple[int, int]], periods_per_year: float) -> list[int]:
    """The first days of the check windows of the event of `length` days from day `start`
    (MODEL.md "Evaluation of an event"): up to EVENT_CHECKS, the latest first, each with at least
    P days before it and clear of the `declared` periods (first day, number of days)."""
    if length < 1:
        raise ValueError("an event of no days")
    whole = int(math.floor(periods_per_year))
    out = []
    end = start
    while len(out) < EVENT_CHECKS and end - length >= whole:
        a = end - length
        clash = [first for first, days in declared if first < a + length and a < first + days]
        if clash:
            end = min(clash)
            continue
        out.append(a)
        end = a
    return out


def event_effect(
    draws: np.ndarray,
    data: ModelData,
    future_base: np.ndarray,
    media: np.ndarray,
    frequency: np.ndarray | None,
    actual,
    segments: list[tuple[int, int]],
    noise_seed: int,
) -> list[dict]:
    """The multiplier and the uplift of each segment (first day, number of days) of the plan
    (MODEL.md "Evaluation of an event"): per draw the predicted KPI as forecast() draws it, summed
    over the segment's days, against the `actual` KPI of those days. Summarised over the draws."""
    draws = np.asarray(draws, dtype=np.float64)
    future_base = np.asarray(future_base, dtype=np.float64)
    media = np.asarray(media, dtype=np.float64)
    horizon = future_base.shape[0]
    frequency = check_plan(data, future_base, media, frequency)
    actual = [float(v) for v in actual]
    if len(actual) != horizon or not all(math.isfinite(v) for v in actual):
        raise ValueError(f"the actual KPI is not {horizon} finite numbers")
    for first, days in segments:
        if days < 1 or first < 0 or first + days > horizon:
            raise ValueError("a segment outside the plan")
    scaled = media / data.media_median
    rng = Rng(noise_seed, 0)
    baselines = [[] for _ in segments]
    for theta in draws:
        p = constrain(theta, data)
        baseline, contrib = plan_parts(p, data, future_base, scaled, frequency)
        fit = baseline + contrib.sum(axis=1)
        noise = float(p["sigma"][0]) * data.y_std
        predicted = [fit[h] + noise * rng.normal() for h in range(horizon)]
        for j, (first, days) in enumerate(segments):
            baselines[j].append(sum_from_first(predicted[first : first + days]))
    out = []
    for j, (first, days) in enumerate(segments):
        a = sum_from_first(actual[first : first + days])
        b = np.array(baselines[j])
        baseline = summarize(b)
        out.append(
            {
                "first": first,
                "days": days,
                "actual": a,
                "baseline": baseline,
                "multiplier": event_multiplier(a, b, baseline),
                "uplift": summarize(a - b),
            }
        )
    return out


def event_multiplier(actual: float, b: np.ndarray, baseline: dict) -> dict:
    """The summary of the multiplier `actual / B` from the draws `b` of the baseline and their
    summary (MODEL.md "Evaluation of an event"): its quantiles from the baseline's, the 95% point
    infinite when the baseline's 5% point is not above 0 but its median is."""
    b05, b50, b95 = float(baseline["q05"]), float(baseline["q50"]), float(baseline["q95"])
    nan = math.nan
    if b05 > 0.0:
        low, high = actual / b95, actual / b05
        mean = float(np.mean(actual / b)) if bool(np.all(b > 0.0)) else nan
        return {"mean": mean, "q05": min(low, high), "q50": actual / b50, "q95": max(low, high)}
    if b50 > 0.0 and actual > 0.0:
        return {"mean": nan, "q05": actual / b95, "q50": actual / b50, "q95": math.inf}
    return {"mean": nan, "q05": nan, "q50": nan, "q95": nan}


def moved_with_event(multiplier: float, usual: float) -> bool:
    """Whether a control moved with the event, from the medians of the event's multiplier as the
    plan has the control and with it at its usual level (MODEL.md "Evaluation of an event"): they
    differ by a factor of at least 1 + EVENT_USUAL_CHANGE, either way. False when either is not
    finite or not above 0."""
    if not (math.isfinite(multiplier) and math.isfinite(usual) and multiplier > 0.0 and usual > 0.0):
        return False
    return max(usual / multiplier, multiplier / usual) >= 1.0 + EVENT_USUAL_CHANGE


def event_label(
    n_times: int, periods_per_year: float, checks: list[tuple[float, float]], kpi_like: bool = False
) -> tuple[str, list[str], int]:
    """The label of an evaluated event fitted on `n_times` days, from the 5% and 95% points of the
    multipliers of its check windows (MODEL.md "Reliability labels"): the label, its flags and the
    number of check windows outside 1 +- EVENT_CHECK_BAND or whose multiplier is not a number.
    Check windows of which none is as narrow as EVENT_CHECK_WIDTH (95% point over 5% point) cannot
    tell: the label is medium at most. `kpi_like`, a control of the event's model that is mostly
    the KPI again (`kpi_like_controls` over the days fitted), makes it low."""
    flags = []
    level = "high"
    if n_times < int(math.floor(periods_per_year)):
        flags.append("short_history")
        level = "low"
    if not checks:
        flags.append("no_check_windows")
        level = lower_label(level, "medium")
    off = sum(
        1 for q05, q95 in checks if math.isnan(q05) or math.isnan(q95) or q05 > 1.0 + EVENT_CHECK_BAND or q95 < 1.0 - EVENT_CHECK_BAND
    )
    if off > 0:
        flags.append("check_windows_off")
        level = lower_label(level, "low" if off >= EVENT_CHECKS_LOW else "medium")
    if checks and not any(q05 > 0.0 and q95 <= EVENT_CHECK_WIDTH * q05 for q05, q95 in checks):
        flags.append("check_windows_wide")
        level = lower_label(level, "medium")
    if kpi_like:
        flags.append("kpi_like_control")
        level = "low"
    return level, flags, off


# Next move (MODEL.md "Next move"): KPIs simulated per plan, and the share of the draws below
# which the effective draws lower the label.
NEXT_MOVE_REPLICATIONS = 30
NEXT_MOVE_ESS_SHARE = 0.4
NEXT_MOVE_LOW, NEXT_MOVE_HIGH = 0.05, 0.95


def weighted_quantile(x: list[float], c: list[float], p: float) -> float:
    """The quantile `p` of sorted values `x` whose cumulative weights at their midpoints are `c`
    (MODEL.md "Next move")."""
    if p <= c[0]:
        return x[0]
    for j in range(1, len(x)):
        if c[j] >= p:
            return x[j - 1] + (x[j] - x[j - 1]) * (p - c[j - 1]) / (c[j] - c[j - 1])
    return x[-1]


def weighted_log_width(values: np.ndarray, weights: np.ndarray, order: np.ndarray | None = None) -> float:
    """q(0.95) - q(0.05) of the logs of positive `values` under `weights` (MODEL.md "Next move");
    `order` the ascending order of the values, ties in the order of the draws, when known."""
    if order is None:
        order = np.argsort(values, kind="stable")
    x = [math.log(float(values[i])) for i in order]
    total = sum_from_first([float(weights[i]) for i in order])
    c, run = [], 0.0
    for i in order:
        w = float(weights[i]) / total
        run += w
        c.append(run - 0.5 * w)
    return weighted_quantile(x, c, NEXT_MOVE_HIGH) - weighted_quantile(x, c, NEXT_MOVE_LOW)


def next_move(
    draws: np.ndarray,
    data: ModelData,
    future_base: np.ndarray,
    media: np.ndarray,
    frequency: np.ndarray | None = None,
    seed: int = 0,
    replications: int = NEXT_MOVE_REPLICATIONS,
) -> dict:
    """How much the interval of each channel's effect would narrow if the plan's periods were
    observed (MODEL.md "Next move"): per channel the mean over the replications of the ratio of
    the weighted log width after to the width before, and the median effective draws."""
    draws = np.asarray(draws, dtype=np.float64)
    future_base = np.asarray(future_base, dtype=np.float64)
    media = np.asarray(media, dtype=np.float64)
    n = draws.shape[0]
    if n < 1:
        raise ValueError("next_move needs at least one draw")
    if replications < 1:
        raise ValueError("next_move needs at least one replication")
    horizon = future_base.shape[0]
    frequency = check_plan(data, future_base, media, frequency)
    scaled = media / data.media_median
    means, noise, totals = [], [], []
    for theta in draws:
        p = constrain(theta, data)
        baseline, contrib = plan_parts(p, data, future_base, scaled, frequency)
        means.append([float(baseline[h]) + sum_from_first([float(v) for v in contrib[h]]) for h in range(horizon)])
        noise.append(float(p["sigma"][0]) * data.y_std)
        totals.append(p["effect"] * data.effect_scale)
    totals = np.array(totals)
    c = data.n_channels
    orders = [np.argsort(totals[:, i], kind="stable") for i in range(c)]
    equal = np.full(n, 1.0 / n)
    before = [weighted_log_width(totals[:, i], equal, orders[i]) for i in range(c)]
    rng = Rng(seed, 0)
    ratios = [[] for _ in range(c)]
    ess = []
    for _ in range(replications):
        k = min(int(rng.uniform() * n), n - 1)
        y = [means[k][h] + noise[k] * rng.normal() for h in range(horizon)]
        logl = []
        for d in range(n):
            ss = 0.0
            for h in range(horizon):
                z = (y[h] - means[d][h]) / noise[d]
                ss += z * z
            logl.append(-0.5 * ss - horizon * math.log(noise[d]))
        top = max(logl)
        w = [math.exp(v - top) for v in logl]
        cap = sum_from_first(w) / n * math.sqrt(n)
        w = [min(v, cap) for v in w]
        sw = sum_from_first(w)
        ess.append(sw * sw / sum_from_first([v * v for v in w]))
        for i in range(c):
            ratios[i].append(weighted_log_width(totals[:, i], np.array(w), orders[i]) / before[i] if before[i] > 0.0 else math.nan)
    return {
        "ratio": [sum_from_first(r) / replications for r in ratios],
        "effective_draws": float(np.median(ess)),
        "draws": n,
    }


def next_move_flags(effective_draws: float, draws: int, n_times: int, horizon: int, periods_per_year: float) -> list[str]:
    """The flags of a next move (MODEL.md "Reliability labels"): `few_effective_draws` below
    NEXT_MOVE_ESS_SHARE of the draws, `form_changes` when data under one year reaches it."""
    flags = []
    if not effective_draws >= NEXT_MOVE_ESS_SHARE * draws:
        flags.append("few_effective_draws")
    whole = int(math.floor(periods_per_year))
    if n_times < whole <= n_times + horizon:
        flags.append("form_changes")
    return flags


def next_move_label(channel_label: str, flags: list[str]) -> str:
    """The channel's label lowered by the flags of a next move (MODEL.md "Reliability labels")."""
    out = channel_label
    if "few_effective_draws" in flags:
        out = lower_label(out, "medium")
    if "form_changes" in flags:
        out = "low"
    return out


# --- Model comparison ----------------------------------------------------------------------------

# One period in HOLDOUT_DIVISOR, rounded up, is held out at the end (MODEL.md "Model comparison").
HOLDOUT_DIVISOR = 10


def holdout_length(n_times: int) -> int:
    """The number of last periods held out: ceil(n_times / HOLDOUT_DIVISOR), in integers."""
    return (n_times + HOLDOUT_DIVISOR - 1) // HOLDOUT_DIVISOR


def fitted(draws: np.ndarray, data: ModelData) -> np.ndarray:
    """In each period the mean over the draws of the expected KPI, baseline plus contributions."""
    fits = []
    for theta in np.asarray(draws, dtype=np.float64):
        baseline, contrib = decompose(theta, data)
        fits.append(baseline + contrib.sum(axis=1))
    return summarize(np.array(fits))["mean"]


def fit_metrics(actual: np.ndarray, fitted: np.ndarray) -> dict:
    """R², MAPE (over the periods where the KPI is not 0, with the number left out) and wMAPE,
    as fractions (MODEL.md "Model comparison"). Sums run from the first period."""
    y = [float(v) for v in actual]
    f = [float(v) for v in fitted]
    if len(y) != len(f):
        raise ValueError("actual and fitted must have the same length")
    n = len(y)
    mean = math.nan if n == 0 else sum_from_first(y) / n
    residual = sum_from_first([(a - b) ** 2 for a, b in zip(y, f)])
    spread = sum_from_first([(a - mean) ** 2 for a in y])
    errors = [abs(a - b) / abs(a) for a, b in zip(y, f) if a != 0.0]
    absolute = sum_from_first([abs(a) for a in y])
    return {
        "r2": 1.0 - residual / spread if spread > 0.0 else math.nan,
        "mape": sum_from_first(errors) / len(errors) if errors else math.nan,
        "mape_excluded": n - len(errors),
        "wmape": sum_from_first([abs(a - b) for a, b in zip(y, f)]) / absolute if absolute > 0.0 else math.nan,
    }


def sum_from_first(values: list[float]) -> float:
    """The sum of `values` added one by one from the first, as the engine adds them."""
    total = 0.0
    for v in values:
        total += v
    return total


# --- Quick estimate ------------------------------------------------------------------------------


def quick_start(data: ModelData) -> np.ndarray:
    """The centre of each prior on the unconstrained scale; for the ec of a media channel,
    ec_mu kept inside [EC_LO, EC_HI]."""
    ec_start = np.empty(data.n_channels)
    for c in range(data.n_channels):
        if data.is_rf[c]:
            ec_start[c] = data.ec_mu[c]
        else:
            frac = (data.ec_mu[c] - EC_LO) / (EC_HI - EC_LO)
            frac = min(max(frac, EC_START_INSET), 1.0 - EC_START_INSET)
            ec_start[c] = math.log(frac) - math.log1p(-frac)
    return np.concatenate(
        [
            np.where(data.is_share, np.log(data.share_a) - np.log(data.share_b), data.roi_mu),
            np.log(data.alpha_a) - np.log(data.alpha_b),
            ec_start,
            data.slope_mu[data.is_rf],
            np.zeros(data.n_base),
            [0.0],
        ]
    )


def quick_estimate(
    data: ModelData, start: np.ndarray | None = None, max_iterations: int = QUICK_MAX_ITERATIONS
) -> dict:
    """The posterior mode on the unconstrained scale by L-BFGS on -logp (MODEL.md "Sampler").

    `start` replaces quick_start(); the engine always starts there, the tests also elsewhere.
    `max_iterations` stops it early, which is how its path is compared with the engine's.
    """

    def f(x: np.ndarray) -> tuple[float, np.ndarray]:
        lp, grad = logp_and_grad(x, data)
        return -lp, -grad

    def result(stop: str) -> dict:
        return {"theta": x, "logp": -fx, "iterations": iterations, "evaluations": evaluations, "stop": stop}

    x = quick_start(data) if start is None else np.asarray(start, dtype=np.float64)
    fx, g = f(x)
    evaluations = 1
    pairs: list[tuple[np.ndarray, np.ndarray]] = []
    for iterations in range(max_iterations):
        if float(np.max(np.abs(g))) <= QUICK_GRADIENT_TOLERANCE:
            return result("gradient")
        q = g.copy()
        weights = []
        for s, y in reversed(pairs):
            weight = float(s @ q) / float(y @ s)
            weights.append(weight)
            q -= weight * y
        if pairs:
            s, y = pairs[-1]
            q *= float(s @ y) / float(y @ y)
        for (s, y), weight in zip(pairs, reversed(weights)):
            q += s * (weight - float(y @ q) / float(y @ s))
        d = -q
        slope = float(g @ d)
        if slope >= 0.0:
            d = -g
            slope = float(g @ d)
            pairs = []
        step = 1.0 if pairs else min(1.0, 1.0 / math.sqrt(float(g @ g)))
        for _ in range(QUICK_MAX_HALVINGS):
            x_new = x + step * d
            f_new, g_new = f(x_new)
            evaluations += 1
            if math.isfinite(f_new) and f_new <= fx + QUICK_ARMIJO * step * slope:
                break
            step *= 0.5
        else:
            return result("line_search")
        s = x_new - x
        y = g_new - g
        if float(s @ y) > QUICK_CURVATURE * math.sqrt(float(s @ s) * float(y @ y)):
            pairs.append((s, y))
            if len(pairs) > QUICK_MEMORY:
                pairs.pop(0)
        improvement = fx - f_new
        x, fx, g = x_new, f_new, g_new
        if improvement <= QUICK_IMPROVEMENT_TOLERANCE * max(1.0, abs(fx)):
            iterations += 1
            return result("improvement")
    iterations = max_iterations
    return result("iterations")


# --- Random numbers --------------------------------------------------------------------------------
#
# MODEL.md "Random numbers". xoshiro256++ 1.0 and its jump are by David Blackman and Sebastiano
# Vigna (public domain, https://prng.di.unimi.it/); splitmix64 is the seeding they recommend.

MASK64 = (1 << 64) - 1
XOSHIRO_JUMP = (0x180EC6D33CFD0ABA, 0xD5A61266F0C9392C, 0xA9582618E03FC9AA, 0x39ABDC4529B1661C)
TWO_PI = 6.283185307179586


def splitmix64(state: int) -> tuple[int, int]:
    """The next state and the output of splitmix64."""
    state = (state + 0x9E3779B97F4A7C15) & MASK64
    z = state
    z = ((z ^ (z >> 30)) * 0xBF58476D1CE4E5B9) & MASK64
    z = ((z ^ (z >> 27)) * 0x94D049BB133111EB) & MASK64
    return state, z ^ (z >> 31)


def _rotl(x: int, k: int) -> int:
    return ((x << k) | (x >> (64 - k))) & MASK64


class Rng:
    """The stream of chain `chain` for `seed`: xoshiro256++ seeded by splitmix64, jumped `chain` times."""

    def __init__(self, seed: int, chain: int = 0):
        state = seed & MASK64
        self.s = [0, 0, 0, 0]
        for i in range(4):
            state, self.s[i] = splitmix64(state)
        self.spare: float | None = None
        for _ in range(chain):
            self.jump()

    def next_u64(self) -> int:
        s = self.s
        result = (_rotl((s[0] + s[3]) & MASK64, 23) + s[0]) & MASK64
        t = (s[1] << 17) & MASK64
        s[2] ^= s[0]
        s[3] ^= s[1]
        s[1] ^= s[2]
        s[0] ^= s[3]
        s[2] ^= t
        s[3] = _rotl(s[3], 45)
        return result

    def jump(self) -> None:
        """Advances by 2^128 outputs."""
        acc = [0, 0, 0, 0]
        for word in XOSHIRO_JUMP:
            for bit in range(64):
                if (word >> bit) & 1:
                    for i in range(4):
                        acc[i] ^= self.s[i]
                self.next_u64()
        self.s = acc

    def uniform(self) -> float:
        """In [0, 1): the top 53 bits of one output."""
        return (self.next_u64() >> 11) * 2.0**-53

    def normal(self) -> float:
        """Standard normal by Box-Muller: two outputs give two values, returned one after the other."""
        if self.spare is not None:
            value, self.spare = self.spare, None
            return value
        u1 = ((self.next_u64() >> 11) + 1) * 2.0**-53
        u2 = (self.next_u64() >> 11) * 2.0**-53
        r = math.sqrt(-2.0 * math.log(u1))
        angle = TWO_PI * u2
        self.spare = r * math.sin(angle)
        return r * math.cos(angle)


# --- Sampler -------------------------------------------------------------------------------------
#
# MODEL.md "Sampler". NUTS with multinomial sampling, step-size adaptation by dual averaging and
# a diagonal mass matrix adapted in windows: a port of nuts-rs 0.19.0 (Adrian Seyboldt and the
# PyMC developers, MIT, https://github.com/pymc-devs/nuts-rs), reduced to what one model with
# a diagonal mass matrix needs. As there, the state moves in the scaled space `z = x / scale` with
# unit kinetic energy; `scale` is the square root of the diagonal of the inverse mass matrix.

SAMPLER_CHAINS = 4
SAMPLER_WARMUP = 1000
SAMPLER_DRAWS = 2000
SAMPLER_TARGET_ACCEPT = 0.99
SAMPLER_MAX_DEPTH = 10
SAMPLER_MAX_ENERGY_ERROR = 1000.0
SAMPLER_START_JITTER = 1.0
SAMPLER_SCALE_FROM = "draws"  # "draws_and_gradients", the default of nuts-rs, mixes worse on this model
STEP_INITIAL = 0.1
STEP_JITTER = 0.1
STEP_MAX = math.pi
STEP_SEARCH_ITERATIONS = 100
STEP_SEARCH_MAX = 1e5
STEP_SEARCH_MIN = 1e-10
DUAL_AVERAGE_K = 0.75
DUAL_AVERAGE_T0 = 10.0
DUAL_AVERAGE_GAMMA = 0.05
WARMUP_EARLY_SHARE = 0.3
WARMUP_STEP_SHARE = 0.15
WINDOW_EARLY = 10
WINDOW_FIRST = 80
WINDOW_GROWTH = 1.5
SCALE_MIN_SAMPLES = 3
SCALE_LOWER = 1e-20
SCALE_UPPER = 1e20
SCALE_MIN_STEPS_DIVERGED = 4
EXP_LIMIT = 709.0


def _dot(a, b) -> float:
    total = 0.0
    for x, y in zip(a, b):
        total += x * y
    return total


def _exp(x: float) -> float:
    return math.exp(x) if x < EXP_LIMIT else math.inf


def logaddexp(a: float, b: float) -> float:
    if a == b:
        return a + math.log(2.0)
    diff = a - b
    if diff > 0.0:
        return a + math.log1p(_exp(-diff))
    if diff < 0.0:
        return b + math.log1p(_exp(diff))
    return diff


@dataclass
class State:
    """A point of a trajectory: `index` counts the steps from its start, negative backwards."""

    x: np.ndarray
    grad: np.ndarray
    velocity: np.ndarray
    logp: float
    kinetic: float
    index: int

    @property
    def energy(self) -> float:
        return self.kinetic - self.logp


@dataclass
class Tree:
    left: State
    right: State
    draw: State
    depth: int
    log_size: float
    is_main: bool


class DualAverage:
    def __init__(self, step: float):
        self.log_step = math.log(step)
        self.log_step_adapted = math.log(step)
        self.hbar = 0.0
        self.mu = math.log(10.0 * step)
        self.count = 1

    def advance(self, accept: float, target: float) -> None:
        w = 1.0 / (self.count + DUAL_AVERAGE_T0)
        self.hbar = (1.0 - w) * self.hbar + w * (target - accept)
        self.log_step = self.mu - self.hbar * math.sqrt(self.count) / DUAL_AVERAGE_GAMMA
        self.log_step = min(self.log_step, math.log(STEP_MAX))
        mk = self.count**-DUAL_AVERAGE_K
        self.log_step_adapted = mk * self.log_step + (1.0 - mk) * self.log_step_adapted
        self.count += 1

    def restart_at(self, step: float) -> None:
        """A new step size to adapt from; `hbar` and `count` carry on."""
        self.log_step = math.log(step)
        self.log_step_adapted = math.log(step)
        self.mu = math.log(10.0 * step)


class RunningVariance:
    """The running mean and the sum of `(x_n - mean_{n-1})^2`, which is what nuts-rs accumulates."""

    def __init__(self, n: int):
        self.mean = np.zeros(n)
        self.squares = np.zeros(n)
        self.count = 0

    def add(self, x: np.ndarray) -> None:
        self.count += 1
        if self.count == 1:
            self.mean = x.copy()
        else:
            diff = x - self.mean
            self.mean = self.mean + diff * (1.0 / self.count)
            self.squares = self.squares + diff * diff


class Chain:
    """One chain. `transition()` makes one draw and adapts while `draw_index < warmup`."""

    def __init__(
        self,
        data: ModelData,
        rng: Rng,
        start: np.ndarray,
        warmup: int = SAMPLER_WARMUP,
        target_accept: float = SAMPLER_TARGET_ACCEPT,
        max_depth: int = SAMPLER_MAX_DEPTH,
        step_jitter: float = STEP_JITTER,
        initial_scale: str = "gradient",
        density=None,
        scale_from: str = SAMPLER_SCALE_FROM,
    ):
        """`density` replaces the model's `logp_and_grad`, for tests on a distribution with a known answer."""
        self.density = density if density is not None else (lambda x: logp_and_grad(x, data))
        self.rng = rng
        self.n = len(start)
        self.warmup = warmup
        self.target = target_accept
        self.max_depth = max_depth
        self.step_jitter = step_jitter
        self.scale_from = scale_from
        self.early_end = int(WARMUP_EARLY_SHARE * warmup)
        self.step_window_start = warmup - int(WARMUP_STEP_SHARE * warmup)
        self.window = WINDOW_FIRST
        self.scale_is_initial = True
        self.draw_index = 0
        self.events: list[tuple[int, str]] = []

        self.x = np.array(start, dtype=float)
        self.logp, self.grad = self.density(self.x)
        self.draws = RunningVariance(self.n)
        self.grads = RunningVariance(self.n)
        self.draws_next = RunningVariance(self.n)
        self.grads_next = RunningVariance(self.n)
        for estimator in (self.draws, self.draws_next):
            estimator.add(self.x)
        for estimator in (self.grads, self.grads_next):
            estimator.add(self.grad)
        if initial_scale == "gradient":
            self.scale = np.array([math.sqrt(1.0 / min(max(abs(g), SCALE_LOWER), SCALE_UPPER)) for g in self.grad])
        else:
            self.scale = np.ones(self.n)
        self.dual = DualAverage(STEP_INITIAL)
        self.step = self.find_step()

    # -- one trajectory --

    def momentum(self) -> State:
        velocity = np.array([self.rng.normal() for _ in range(self.n)])
        return State(self.x, self.grad, velocity, self.logp, 0.5 * _dot(velocity, velocity), 0)

    def leapfrog(self, start: State, direction: int, step: float, initial_energy: float) -> tuple[State, float]:
        """One step and its energy error; the caller decides whether that is a divergence."""
        eps = direction * step
        velocity = start.velocity + (0.5 * eps) * (start.grad * self.scale)
        x = start.x + eps * (velocity * self.scale)
        try:
            logp, grad = self.density(x)
        except ArithmeticError:
            # Python raises (an overflow, a division by zero) where the engine's arithmetic gives an
            # infinity or NaN; both end as a divergence.
            logp, grad = -math.inf, np.full(self.n, math.nan)
        velocity = velocity + (0.5 * eps) * (grad * self.scale)
        end = State(x, grad, velocity, logp, 0.5 * _dot(velocity, velocity), start.index + direction)
        return end, end.energy - initial_energy

    @staticmethod
    def diverged(energy_error: float) -> bool:
        return not math.isfinite(energy_error) or energy_error > SAMPLER_MAX_ENERGY_ERROR

    def is_turning(self, a: State, b: State) -> bool:
        start, end = (a, b) if a.index < b.index else (b, a)
        span = (end.x - start.x) / self.scale
        return _dot(span, start.velocity) < 0.0 or _dot(span, end.velocity) < 0.0

    def single_step(self, tree: Tree, direction: int) -> Tree | None:
        start = tree.right if direction > 0 else tree.left
        end, energy_error = self.leapfrog(start, direction, self.step, self.initial_energy)
        self.n_steps += 1
        if self.diverged(energy_error):
            return None
        self.accept_sum += _exp(min(-energy_error, 0.0))
        self.accept_sym_sum += 2.0 * _exp(min(-energy_error, 0.0)) / (1.0 + _exp(-energy_error))
        return Tree(end, end, end, 0, -energy_error, False)

    def extend(self, tree: Tree, direction: int) -> str:
        """Doubles `tree` in `direction`. Unless it returns "ok" the trajectory ends; the new half
        has been merged into `tree` only when the U-turn is between the two halves themselves."""
        other = self.single_step(tree, direction)
        if other is None:
            return "diverging"
        while other.depth < tree.depth:
            status = self.extend(other, direction)
            if status != "ok":
                return status
        first, last = (tree.left, other.right) if direction > 0 else (other.left, tree.right)
        turning = self.is_turning(first, last)
        if tree.depth > 0:
            turning = turning or self.is_turning(tree.right, other.right)
            turning = turning or self.is_turning(tree.left, other.left)
        self.merge(tree, other, direction)
        return "turning" if turning else "ok"

    def merge(self, tree: Tree, other: Tree, direction: int) -> None:
        if direction > 0:
            tree.right = other.right
        else:
            tree.left = other.left
        log_size = logaddexp(tree.log_size, other.log_size)
        # The tree that holds the start prefers the new half (biased progressive sampling);
        # inside a half the draw is chosen by weight.
        own = tree.log_size if tree.is_main else log_size
        if other.log_size >= own or self.rng.uniform() < _exp(other.log_size - own):
            tree.draw = other.draw
        tree.depth += 1
        tree.log_size = log_size

    def transition(self) -> dict:
        start = self.momentum()
        self.initial_energy = start.energy
        self.n_steps = 0
        self.accept_sum = 0.0
        self.accept_sym_sum = 0.0
        tree = Tree(start, start, start, 0, 0.0, True)
        status = "ok"
        while tree.depth < self.max_depth:
            direction = 1 if self.rng.next_u64() >> 63 else -1
            status = self.extend(tree, direction)
            if status != "ok":
                break
        draw = tree.draw
        diverging = status == "diverging"
        step_used = self.step
        self.x, self.grad, self.logp = draw.x, draw.grad, draw.logp
        accept = self.accept_sum / self.n_steps
        accept_sym = self.accept_sym_sum / self.n_steps
        moved = abs(draw.index) > SCALE_MIN_STEPS_DIVERGED if diverging else draw.index != 0
        self.adapt(accept, accept_sym, moved)
        self.draw_index += 1
        return {
            "theta": draw.x,
            "logp": draw.logp,
            "energy": draw.energy,
            "index": draw.index,
            "depth": tree.depth,
            "n_steps": self.n_steps,
            "diverging": diverging,
            "max_depth_reached": status == "ok",
            "accept": accept,
            "accept_sym": accept_sym,
            "step": step_used,
            "warmup": self.draw_index <= self.warmup,
        }

    # -- adaptation --

    def find_step(self) -> float:
        """A step size whose first step is accepted about as often as the target, by doubling or
        halving from STEP_INITIAL; the dual average restarts from it."""
        start = self.momentum()

        def accept(step: float, direction: int) -> float:
            _, energy_error = self.leapfrog(start, direction, step, start.energy)
            return 0.0 if self.diverged(energy_error) else _exp(min(-energy_error, 0.0))

        step = STEP_INITIAL
        direction = 1 if accept(step, 1) > self.target else -1
        for _ in range(STEP_SEARCH_ITERATIONS):
            rate = accept(step, direction)
            if direction > 0:
                if rate <= self.target or step > STEP_SEARCH_MAX:
                    self.dual.restart_at(step)
                    return step
                step *= 2.0
            else:
                if rate >= self.target or step < STEP_SEARCH_MIN:
                    self.dual.restart_at(step)
                    return step
                step /= 2.0
        return STEP_INITIAL

    def jittered(self, step: float) -> float:
        if self.step_jitter == 0.0:
            return step
        return step * (1.0 - self.step_jitter + 2.0 * self.step_jitter * self.rng.uniform())

    def update_scale(self) -> bool:
        if self.draws.count < SCALE_MIN_SAMPLES:
            return False
        for i in range(self.n):
            if self.scale_from == "draws":
                value = self.draws.squares[i] / self.draws.count
            else:
                value = math.sqrt(self.draws.squares[i] / self.grads.squares[i]) if self.grads.squares[i] > 0.0 else math.inf
            if math.isfinite(value) and value != 0.0:
                self.scale[i] = math.sqrt(min(max(value, SCALE_LOWER), SCALE_UPPER))
        return True

    def adapt(self, accept: float, accept_sym: float, moved: bool) -> None:
        draw = self.draw_index
        if draw >= self.warmup:
            self.step = self.jittered(math.exp(self.dual.log_step_adapted))
            return
        if draw >= self.step_window_start:
            self.dual.advance(accept_sym, self.target)
            last = draw == self.warmup - 1
            self.step = self.jittered(math.exp(self.dual.log_step_adapted if last else self.dual.log_step))
            return

        early = draw < self.early_end
        if draw == self.early_end:
            self.window = max(self.window, self.draws_next.count)
        switch_at = WINDOW_EARLY if early else self.window
        if moved:
            for estimator in (self.draws, self.draws_next):
                estimator.add(self.x)
            for estimator in (self.grads, self.grads_next):
                estimator.add(self.grad)
        next_window = WINDOW_EARLY if early else max(self.window + 1, round(self.window * WINDOW_GROWTH))
        late = next_window + draw > self.step_window_start
        if self.draws_next.count >= switch_at and not late:
            self.draws, self.grads = self.draws_next, self.grads_next
            self.draws_next, self.grads_next = RunningVariance(self.n), RunningVariance(self.n)
            self.events.append((draw, "switch"))
            if not early:
                self.window = next_window
        changed = self.update_scale()
        self.dual.advance(accept_sym if late else accept, self.target)
        if late and (not self.events or self.events[-1][1] != "late"):
            self.events.append((draw, "late"))
        if changed and self.scale_is_initial:
            self.scale_is_initial = False
            self.events.append((draw, "step_search"))
            self.step = self.find_step()
        else:
            self.step = self.jittered(math.exp(self.dual.log_step))


def chain_start(mode: np.ndarray, rng: Rng) -> np.ndarray:
    """The mode moved by a uniform number in [-SAMPLER_START_JITTER, SAMPLER_START_JITTER) in
    every unconstrained coordinate."""
    return np.array([m + SAMPLER_START_JITTER * (2.0 * rng.uniform() - 1.0) for m in mode])


def sample_chain(
    data: ModelData,
    mode: np.ndarray,
    seed: int,
    chain: int,
    warmup: int = SAMPLER_WARMUP,
    draws: int = SAMPLER_DRAWS,
    **settings,
) -> tuple[list[dict], Chain]:
    """Every transition of chain `chain`, warm-up included, and the chain as it ended."""
    rng = Rng(seed, chain)
    sampler = Chain(data, rng, chain_start(mode, rng), warmup=warmup, **settings)
    return [sampler.transition() for _ in range(warmup + draws)], sampler


# --- Sampler diagnostics -------------------------------------------------------------------------
#
# Rank-normalised split R-hat and bulk effective sample size of Vehtari, Gelman, Simpson,
# Carpenter and Buerkner (2021), computed the way Stan and ArviZ compute them; test_reference.py
# compares both with ArviZ. Inputs are chains x draws.

_PPF_A = (-3.969683028665376e01, 2.209460984245205e02, -2.759285104469687e02,
          1.383577518672690e02, -3.066479806614716e01, 2.506628277459239e00)
_PPF_B = (-5.447609879822406e01, 1.615858368580409e02, -1.556989798598866e02,
          6.680131188771972e01, -1.328068155288572e01, 1.0)
_PPF_C = (-7.784894002430293e-03, -3.223964580411365e-01, -2.400758277161838e00,
          -2.549732539343734e00, 4.374664141464968e00, 2.938163982698783e00)
_PPF_D = (7.784695709041462e-03, 3.224671290700398e-01, 2.445134137142996e00, 3.754408661907416e00, 1.0)
_PPF_LOW = 0.02425


def _horner(coef: tuple, x: float) -> float:
    acc = 0.0
    for c in coef:
        acc = acc * x + c
    return acc


def norm_ppf(p: float) -> float:
    """Inverse of the standard normal CDF by P. J. Acklam's rational approximation.

    Relative error below 1.2e-9, which is ample for the rank normalisation it serves.
    """
    if p < _PPF_LOW:
        q = math.sqrt(-2.0 * math.log(p))
        return _horner(_PPF_C, q) / _horner(_PPF_D, q)
    if p > 1.0 - _PPF_LOW:
        q = math.sqrt(-2.0 * math.log(1.0 - p))
        return -_horner(_PPF_C, q) / _horner(_PPF_D, q)
    q = p - 0.5
    r = q * q
    return _horner(_PPF_A, r) * q / _horner(_PPF_B, r)


def _split(chains: np.ndarray) -> np.ndarray:
    """Each chain cut into its first and last half (the middle draw of an odd count is dropped)."""
    half = chains.shape[1] // 2
    return np.concatenate([chains[:, :half], chains[:, chains.shape[1] - half :]], axis=0)


def _rank_normalize(chains: np.ndarray) -> np.ndarray:
    """Replaces every draw by the normal score of its rank over all chains; ties share a rank."""
    flat = chains.reshape(-1)
    order = np.argsort(flat, kind="stable")
    ranks = np.empty(flat.size)
    i = 0
    while i < flat.size:
        j = i
        while j + 1 < flat.size and flat[order[j + 1]] == flat[order[i]]:
            j += 1
        ranks[order[i : j + 1]] = 0.5 * (i + j) + 1.0
        i = j + 1
    z = np.array([norm_ppf((r - 0.375) / (flat.size + 0.25)) for r in ranks])
    return z.reshape(chains.shape)


def _rhat_plain(chains: np.ndarray) -> float:
    n = chains.shape[1]
    within = float(chains.var(axis=1, ddof=1).mean())
    between = n * float(chains.mean(axis=1).var(ddof=1))
    return math.sqrt(((n - 1.0) / n * within + between / n) / within)


def rhat(chains: np.ndarray) -> float:
    """Rank-normalised split R-hat: the larger of the bulk and the folded (tail) value."""
    split = _split(np.asarray(chains, dtype=np.float64))
    folded = np.abs(split - np.median(split))
    return max(_rhat_plain(_rank_normalize(split)), _rhat_plain(_rank_normalize(folded)))


def _autocovariance(x: np.ndarray) -> np.ndarray:
    """Biased autocovariance of one chain at lags 0..n-1 (sums divided by n)."""
    n = x.size
    d = x - x.mean()
    return np.array([float(d[: n - lag] @ d[lag:]) / n for lag in range(n)])


def _ess(chains: np.ndarray) -> float:
    m, n = chains.shape
    acov = np.array([_autocovariance(chain) for chain in chains]).mean(axis=0)
    mean_var = acov[0] * n / (n - 1.0)
    var_plus = acov[0]
    if m > 1:
        var_plus += float(chains.mean(axis=1).var(ddof=1))
    rho = np.zeros(n)
    rho_even = 1.0
    rho[0] = rho_even
    rho_odd = 1.0 - (mean_var - acov[1]) / var_plus
    rho[1] = rho_odd
    t = 1
    while t < n - 3 and rho_even + rho_odd > 0.0:
        rho_even = 1.0 - (mean_var - acov[t + 1]) / var_plus
        rho_odd = 1.0 - (mean_var - acov[t + 2]) / var_plus
        if rho_even + rho_odd >= 0.0:
            rho[t + 1] = rho_even
            rho[t + 2] = rho_odd
        t += 2
    max_t = t - 2
    if rho_even > 0.0:
        rho[max_t + 1] = rho_even
    t = 1
    while t <= max_t - 2:
        if rho[t + 1] + rho[t + 2] > rho[t - 1] + rho[t]:
            rho[t + 1] = 0.5 * (rho[t - 1] + rho[t])
            rho[t + 2] = rho[t + 1]
        t += 2
    total = m * n
    tau = -1.0 + 2.0 * float(rho[: max_t + 1].sum()) + float(rho[max_t + 1 : max_t + 2].sum())
    return total / max(tau, 1.0 / math.log10(total))


def ess_bulk(chains: np.ndarray) -> float:
    """Bulk effective sample size: the ESS of the rank-normalised split chains."""
    return _ess(_rank_normalize(_split(np.asarray(chains, dtype=np.float64))))


# --- Reliability labels ------------------------------------------------------------------------


def calendar_share(x, periods_per_year: float) -> float:
    """How much of `x` repeats with the calendar, net of what noise gives (MODEL.md "Reliability
    labels"): with P = floor(periods_per_year) bins, t mod P, 1 - (SSR / (T - P)) / (SST / (T - 1)).
    Not a number below two years of data or for a constant series. Sums run from the first period."""
    values = [float(v) for v in x]
    t = len(values)
    p = int(math.floor(periods_per_year))
    if p < 1 or t < 2 * p:
        return math.nan
    mean = sum_from_first(values) / t
    profile = [sum_from_first(values[b::p]) / len(values[b::p]) for b in range(p)]
    ssr = sum_from_first([(v - profile[i % p]) ** 2 for i, v in enumerate(values)])
    sst = sum_from_first([(v - mean) ** 2 for v in values])
    if not sst > 0.0:
        return math.nan
    return 1.0 - (ssr / (t - p)) / (sst / (t - 1))


def data_flags(variable: np.ndarray, n_base: int, kpi, periods_per_year: float) -> dict:
    """Flags that depend on the inputs alone (MODEL.md "Reliability labels"). `variable` (T x C)
    holds each channel's variable as the data has it: its spend, its impressions or other
    volume, its reach for a reach-and-frequency channel, its activity for one without spend.
    `kpi` and `periods_per_year` give the calendar shares of `seasonal_overlap` and
    `season_unchecked`."""
    spend = np.asarray(variable, dtype=np.float64)
    t, c = spend.shape
    kpi_share = calendar_share(kpi, periods_per_year)
    unchecked = t < 2 * int(math.floor(periods_per_year))
    ratio = t / (c + n_base)
    level = "low" if ratio < RATIO_LOW else ("medium" if ratio < RATIO_HIGH else "high")
    corr = np.corrcoef(spend, rowvar=False) if c > 1 else np.ones((1, 1))
    channels = []
    for i in range(c):
        x = spend[:, i]
        active = int((x > 0.0).sum())
        variation = float(x.std() / x.mean())
        partner = -1
        strongest = 0.0
        for j in range(c):
            if j != i and abs(corr[i, j]) > strongest:
                strongest = float(abs(corr[i, j]))
                partner = j
        flags = []
        if active < MIN_ACTIVE_PERIODS:
            flags.append("few_active_periods")
        if variation < MIN_VARIATION:
            flags.append("low_variation")
        if strongest > MAX_CORRELATION:
            flags.append("collinear")
        share = calendar_share(x, periods_per_year)
        if share >= SEASON_OVERLAP and kpi_share >= SEASON_OVERLAP:
            flags.append("seasonal_overlap")
        if unchecked:
            flags.append("season_unchecked")
        channels.append(
            {
                "flags": flags,
                "active_periods": active,
                "variation": variation,
                "max_correlation": strongest,
                "max_correlation_with": partner,
                "calendar_share": share,
            }
        )
    return {
        "points_per_effect": ratio,
        "data_level": level,
        "kpi_calendar_share": kpi_share,
        "channels": channels,
    }


def control_correlations(kpi, controls) -> list[float]:
    """The correlation of each control with the KPI, both as the model reads them (over the periods
    fitted, before they are centred and scaled), as NumPy's corrcoef gives it: not a number when
    either is constant."""
    y = np.asarray(kpi, dtype=np.float64)
    out = []
    for x in controls:
        with np.errstate(invalid="ignore", divide="ignore"):
            out.append(float(np.corrcoef(np.asarray(x, dtype=np.float64), y)[0, 1]))
    return out


def kpi_like_controls(kpi, controls) -> list[int]:
    """The controls whose correlation with the KPI is at least KPI_LIKE_CORRELATION, by their index
    (MODEL.md "Reliability labels"). A correlation that is not a number raises nothing."""
    return [k for k, r in enumerate(control_correlations(kpi, controls)) if r >= KPI_LIKE_CORRELATION]


def control_flags(kpi, controls) -> list[str]:
    """`kpi_like_control`, which every channel takes, when any control is KPI-like."""
    return ["kpi_like_control"] if kpi_like_controls(kpi, controls) else []


def effect_prior_variance(data: ModelData) -> np.ndarray:
    """The prior variance of each channel's effect coordinate: roi_sd^2 for log ROI, and for the
    logit of a share with a Beta(share_a, share_b) prior trigamma(share_a) + trigamma(share_b)."""
    return np.array(
        [
            trigamma(float(a)) + trigamma(float(b)) if share else float(sd) ** 2
            for share, sd, a, b in zip(data.is_share, data.roi_sd, data.share_a, data.share_b)
        ]
    )


def posterior_flags(effect: np.ndarray, data: ModelData) -> list[dict]:
    """Flags read off the draws of each channel's effect coordinate (chains x draws x C): its log
    ROI, or the logit of its share for a share channel.

    `contraction` compares the variance of the draws with the channel's own prior variance
    (`effect_prior_variance`). `interval_ratio` is the 95% quantile of the channel's effect over
    its 5% quantile: of the ROI, or of the share. A rhat or ess_bulk that is not a number (a
    chain that never moved) counts as not converged."""
    effect = np.asarray(effect, dtype=np.float64)
    prior_variance = effect_prior_variance(data)
    out = []
    for i in range(effect.shape[2]):
        chains = effect[:, :, i]
        flat = chains.reshape(-1)
        contraction = 1.0 - float(flat.var()) / prior_variance[i]
        lo, hi = np.quantile(flat, [0.05, 0.95])
        if data.is_share[i]:
            interval_ratio = float(_sigmoid(np.array(hi)) / _sigmoid(np.array(lo)))
        else:
            interval_ratio = float(math.exp(hi - lo))
        try:
            r = rhat(chains)
        except ZeroDivisionError:
            # Draws that are all equal: the engine's rhat is NaN (MODEL.md "Diagnostics").
            r = math.nan
        ess = ess_bulk(chains)
        flags = []
        if contraction < MIN_CONTRACTION:
            flags.append("prior_dominated")
        if interval_ratio > INTERVAL_LOW:
            flags.append("wide_interval")
        elif interval_ratio > INTERVAL_MEDIUM:
            flags.append("moderate_interval")
        if not r <= MAX_RHAT or not ess >= MIN_ESS:
            flags.append("not_converged")
        out.append(
            {"flags": flags, "contraction": contraction, "interval_ratio": interval_ratio, "rhat": r, "ess_bulk": ess}
        )
    return out


def running_median(y, h: int) -> list[float]:
    """The median of y over the periods t - h to t + h that exist, at every t (NumPy's median:
    the mean of the middle two of an even number)."""
    values = [float(v) for v in y]
    n = len(values)
    return [float(np.median(values[max(0, t - h) : min(n, t + h + 1)])) for t in range(n)]


def recurring_peaks(kpi, periods_per_year: float) -> list[tuple[int, int]]:
    """Periods of the year in which the KPI stands above its running median by more than
    PEAK_RISE robust spreads in every year (MODEL.md "Recurring peaks of the KPI"): runs of
    consecutive bins (t mod P) as (first bin, number of bins), a run across the turn of the year
    joined, in the order of their first bins. None below two years of data."""
    y = [float(v) for v in kpi]
    t = len(y)
    p = int(math.floor(periods_per_year))
    if p < 1 or t < 2 * p:
        return []
    w = max(3, (p // 4) | 1)
    m = running_median(y, w // 2)
    rise = [a - b for a, b in zip(y, m)]
    centre = float(np.median(rise))
    spread = MAD_SCALE * float(np.median([abs(r - centre) for r in rise]))
    if not spread > 0.0:
        return []
    peak = [all(rise[i] > PEAK_RISE * spread for i in range(b, t, p)) for b in range(p)]
    runs = []
    b = 0
    while b < p:
        if peak[b]:
            first = b
            while b < p and peak[b]:
                b += 1
            runs.append([first, b - first])
        else:
            b += 1
    if len(runs) > 1 and runs[0][0] == 0 and runs[-1][0] + runs[-1][1] == p:
        last = runs.pop()
        runs[0] = [last[0], last[1] + runs[0][1]]
        runs.sort()
    return [(a, n) for a, n in runs]


def effect_flags(share_median: float) -> list[str]:
    """`small_effect` when the median over the draws of the channel's contribution share is below
    MIN_EFFECT_SHARE. A median that is not a number raises no flag."""
    return ["small_effect"] if share_median < MIN_EFFECT_SHARE else []


def run_flags(divergent: int, draws: int) -> list[str]:
    """The flags every channel takes from the run: `divergent_transitions` when any transition
    after the warm-up diverged, `many_divergent_transitions` when they are at least
    MAX_DIVERGENT_SHARE of the `draws` kept (all chains)."""
    if divergent <= 0:
        return []
    if divergent >= MAX_DIVERGENT_SHARE * draws:
        return ["divergent_transitions", "many_divergent_transitions"]
    return ["divergent_transitions"]


def baseline_flags(share_median: float) -> list[str]:
    """`negative_baseline` when the median over the draws of the baseline share is below 0
    (MODEL.md "Reliability labels"). A median that is not a number raises no flag."""
    return ["negative_baseline"] if share_median < 0.0 else []


def label(data_level: str, flags: list[str]) -> str:
    """One label per channel from the data level and the union of its flags: from the data, from
    its preparation (`reported_outcome`, `no_search_volume`, `demand_harvesting`, `reported_kpi`),
    from its posterior, from its effect and from the run (the baseline's included)."""
    if data_level == "low" or any(f in LOW_FLAGS for f in flags):
        return "low"
    return "medium" if flags else "high"


# --- Data preparation ----------------------------------------------------------------------------


def resample_weekly(dates: list[str], values: np.ndarray) -> tuple[list[str], np.ndarray, int]:
    """Sums daily rows into weeks that start on Monday; weeks without all 7 days are dropped.

    `dates` are ISO dates in ascending order without gaps. Returns the Monday of each kept
    week, the weekly sums (one row per week), and the number of daily rows dropped.
    """
    values = np.asarray(values, dtype=np.float64)
    days = [dt.date.fromisoformat(d) for d in dates]
    for prev, cur in zip(days, days[1:]):
        if (cur - prev).days != 1:
            raise ValueError(f"dates must be consecutive days: {prev} then {cur}")
    starts: list[str] = []
    rows = []
    dropped = 0
    i = 0
    while i < len(days):
        monday = days[i] - dt.timedelta(days=days[i].weekday())
        j = i
        while j < len(days) and days[j] - dt.timedelta(days=days[j].weekday()) == monday:
            j += 1
        if j - i == 7:
            starts.append(monday.isoformat())
            rows.append(values[i:j].sum(axis=0))
        else:
            dropped += j - i
        i = j
    return starts, np.array(rows), dropped
