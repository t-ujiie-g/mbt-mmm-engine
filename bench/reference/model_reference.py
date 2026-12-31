"""Reference of the package `model` (MODEL.md, from "Channels" to "Sampler"): the priors, the
model's data, the log density and its gradient, and the quick estimate. pymc_model.py states the
same model in PyMC as an independent check."""

from __future__ import annotations

import math
from dataclasses import dataclass

import numpy as np

from num_reference import log_beta, norm_cdf, sigmoid
from transform_reference import NO_WEEKDAY, adstock, adstock_dalpha, frequency_hill, scale_kpi, scale_media


MAX_LAG = 8
# The defaults of the seasonal prior and of the correlation of groups (MODEL.md "Defaults").
SEASON_ORDER = 8
SEASON_SD = 1.0
SEASON_POWER = 1.0
GROUP_RHO = 0.5

# The priors (MODEL.md "Priors").
ROI_MU, ROI_SD = 0.2, 0.9
SHARE_A, SHARE_B = 1.0, 99.0
# The share_b of a linear channel, a mediator (MODEL.md "Priors of a full funnel").
MEDIATOR_SHARE_B = 9.0
PAID_SHARE_MEAN, PAID_SHARE_SD = 0.4, 0.2
ALPHA_A, ALPHA_B = 1.0, 1.0
EC_MU, EC_SD, EC_LO, EC_HI = 0.8, 0.8, 0.1, 10.0
# Log of the mass of Normal(EC_MU, EC_SD) within [EC_LO, EC_HI], which the engine holds as a
# constant for a channel under the default prior of ec.
EC_LOG_NORM = -0.21169305030457777
RF_EC_MU, RF_EC_SD, RF_EC_SHIFT = 0.7, 0.4, 0.1
RF_SLOPE_MU, RF_SLOPE_SD = 0.7, 0.4
COEF_SD = 5.0
SIGMA_SD = 5.0
LOG_2PI = math.log(2.0 * math.pi)

# The quick estimate (MODEL.md "Sampler").
QUICK_MEMORY = 8
QUICK_MAX_ITERATIONS = 2000
QUICK_MAX_HALVINGS = 40
QUICK_GRADIENT_TOLERANCE = 1e-6
QUICK_IMPROVEMENT_TOLERANCE = 1e-12
QUICK_ARMIJO = 1e-4
QUICK_CURVATURE = 1e-10
# It starts ec at ec_mu, kept this share of [EC_LO, EC_HI] inside its ends.
EC_START_INSET = 0.01


def default_config(n_times: int, periods_per_year: float) -> dict:
    """Baseline settings chosen from the length of the data alone (MODEL.md "Defaults")."""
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


@dataclass
class ModelData:
    """Scaled inputs of one model (MODEL.md "Inputs and scaling"). `media` ((history + T) x C) holds
    the channels' variables, the reach for reach and frequency, from `history` periods before the
    KPI. The fields after `max_lag` default to a model of spend alone, every period `recorded`."""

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
    is_linear: np.ndarray | None = None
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
    history: int = 0
    recorded: np.ndarray | None = None

    def __post_init__(self) -> None:
        c = self.media.shape[1]
        if self.recorded is None:
            self.recorded = np.ones(self.n_times, dtype=bool)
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
        if self.is_linear is None:
            self.is_linear = np.zeros(c, dtype=bool)
        defaults = {
            "roi_mu": ROI_MU,
            "roi_sd": ROI_SD,
            "share_a": SHARE_A,
            "share_b": np.where(self.is_linear, MEDIATOR_SHARE_B, SHARE_B),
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
    def n_recorded(self) -> int:
        return int(self.recorded.sum())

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
    def n_ec(self) -> int:
        """The channels with an `ec`: all but the linear ones."""
        return int((~self.is_linear).sum())

    @property
    def is_straight(self) -> np.ndarray:
        """The channels whose shape is proportional to their variable: their curve is a line."""
        return self.is_rf | self.is_linear

    @property
    def n_params(self) -> int:
        return 2 * self.n_channels + self.n_ec + self.n_rf + self.n_base + 1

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
                math.log(norm_cdf((EC_HI - mu) / sd) - norm_cdf((EC_LO - mu) / sd))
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
    history: int = 0,
    recorded: np.ndarray | None = None,
) -> ModelData:
    """Scales raw inputs onto the built `base` (MODEL.md "Channels", "Priors"). `channels`:
    `variable`, `effect` and any of PRIOR_KEYS (default: spend with an ROI). `media` (default: the
    spend) and `frequency` start `history` periods early; the KPI is read where `recorded`."""
    kpi = np.asarray(kpi, dtype=np.float64)
    recorded = check_recorded(recorded, kpi.size)
    spend = np.asarray(spend, dtype=np.float64)
    base = np.asarray(base, dtype=np.float64)
    media = spend if media is None else np.asarray(media, dtype=np.float64)
    used = used_history(history, max_lag)
    media = media[history - used :]
    frequency = None if frequency is None else np.asarray(frequency, dtype=np.float64)[history - used :]
    known = kpi[recorded]
    _check_inputs(kpi, known, spend, base, max_lag, media, kpi_value, used)
    coef_sd, group = check_settings(coef_sd, base.shape[1], group, spend.shape[1], group_rho)
    y = np.zeros(kpi.size)
    y[recorded], y_mean, y_std = scale_kpi(known)
    scaled, medians = scale_media(media, used)
    data = ModelData(
        y=y,
        media=scaled,
        media_median=medians,
        base=base,
        spend_total=spend.sum(axis=0),
        y_mean=y_mean,
        y_std=y_std,
        max_lag=max_lag,
        kpi_total=kpi.size / known.size * float(known.sum()),
        kpi_value=kpi_value,
        coef_sd=coef_sd,
        group=group,
        group_rho=group_rho,
        history=used,
        recorded=recorded,
    )
    return describe_channels(data, channels, media, frequency)


def check_recorded(recorded: np.ndarray | None, n_times: int) -> np.ndarray:
    """Which periods have a KPI (MODEL.md "Periods without a record"), every one when not given."""
    recorded = np.ones(n_times, dtype=bool) if recorded is None else np.asarray(recorded, dtype=bool)
    if recorded.shape != (n_times,) or (n_times > 0 and not recorded.any()):
        raise ValueError("recorded must say yes or no for each period, and yes for one")
    return recorded


def used_history(history: int, max_lag: int) -> int:
    """How many of the `history` periods before the KPI the model reads: the last `max_lag`, as
    earlier ones cannot reach it (MODEL.md "Media before the KPI")."""
    if history < 0:
        raise ValueError("the periods before the KPI cannot be fewer than none")
    return min(history, max(max_lag, 0))


def describe_channels(data: ModelData, channels: list[dict] | None, media: np.ndarray, frequency: np.ndarray | None) -> ModelData:
    """Sets each channel's variable, effect and priors on `data` from `channels` and checks them
    (MODEL.md "Channels", "Priors"). `media` holds the variables before scaling, one row per
    observation, and `frequency` the frequencies in the same rows."""
    if not np.all(np.isfinite(data.spend_total)):
        raise ValueError("a channel's spend is too large to add up")
    if channels is None:
        return data
    if len(channels) != data.n_channels:
        raise ValueError("channels must describe every column")
    data.is_rf = np.array([ch.get("variable", "media") == "reach_frequency" for ch in channels], dtype=bool)
    data.is_linear = np.array([ch.get("variable", "media") == "linear" for ch in channels], dtype=bool)
    data.is_share = np.array([ch.get("effect", "roi") == "share" for ch in channels], dtype=bool)
    data.share_b = np.where(data.is_linear, MEDIATOR_SHARE_B, SHARE_B)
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
        if not data.is_straight[i]:
            mass = norm_cdf((EC_HI - values["ec_mu"]) / values["ec_sd"]) - norm_cdf((EC_LO - values["ec_mu"]) / values["ec_sd"])
            if mass < EC_MASS_MIN:
                raise ValueError(f"channel {i} has a prior of ec outside its range")
        try:
            constants = [
                log_beta(values["share_a"], values["share_b"]),
                log_beta(values["alpha_a"], values["alpha_b"]),
                1.0 / (values["roi_sd"] * values["roi_sd"]),
                1.0 / (values["ec_sd"] * values["ec_sd"]),
                1.0 / (values["slope_sd"] * values["slope_sd"]),
                *(math.exp(values[key]) for key in ("roi_mu", "slope_mu")),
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
            if f.shape != media.shape[:1] or not np.all(np.isfinite(f)) or bool(np.any(f < 0.0)):
                raise ValueError(f"the frequency of channel {i} is not a series of numbers that are not negative")
            if bool(np.any((f > 0.0) != (media[:, i] > 0.0))):
                raise ValueError(f"the frequency of channel {i} must be 0 exactly where its reach is 0")
    if bool(data.is_share.any()) and data.kpi_total <= 0.0:
        raise ValueError("a share needs a KPI total above 0")
    roi_without_spend = ~data.is_share & (data.spend_total <= 0.0)
    if bool(roi_without_spend.any()):
        raise ValueError("a channel without spend cannot have an ROI")
    return data


def check_settings(
    coef_sd: np.ndarray | None, n_base: int, group: list[int] | None, n_channels: int, group_rho: float
) -> tuple[np.ndarray | None, np.ndarray | None]:
    """`coef_sd` and `group` as arrays, having checked them and `group_rho` ("Priors")."""
    if coef_sd is not None:
        coef_sd = np.asarray(coef_sd, dtype=np.float64)
        if coef_sd.shape != (n_base,) or not all(math.isfinite(sd) and sd > 0.0 and sd * sd > 0.0 and math.isfinite(1.0 / (sd * sd)) for sd in coef_sd.tolist()):
            raise ValueError("coef_sd must hold one positive, finite width for each base column")
    if not (math.isfinite(group_rho) and 0.0 <= group_rho < 1.0):
        raise ValueError("group_rho must be in [0, 1)")
    if group is not None:
        if len(group) != n_channels or any(not isinstance(g, (int, np.integer)) or g < -1 for g in group):
            raise ValueError("group must hold one whole number from -1 for each channel")
        group = np.asarray(group, dtype=np.int64)
    return coef_sd, group


def _check_inputs(kpi: np.ndarray, known: np.ndarray, spend: np.ndarray, base: np.ndarray, max_lag: int, media: np.ndarray, kpi_value: float, history: int) -> None:
    """The inputs no model can be built from (MODEL.md "Input errors"); `known` is the KPI recorded."""
    n = kpi.shape[0]
    if kpi.ndim != 1 or n == 0 or not np.all(np.isfinite(known)):
        raise ValueError("the KPI must be a series of finite numbers")
    for name, series, length in (("spend", spend, n), ("media", media, history + n)):
        if series.ndim != 2 or series.shape[0] != length or not np.all(np.isfinite(series)) or bool(np.any(series < 0.0)):
            raise ValueError(f"{name} must hold one series a channel, as long as the KPI (media: with its history), of numbers that are not negative")
    if media.shape[1] != spend.shape[1]:
        raise ValueError("spend and media must hold the same channels")
    if base.ndim != 2 or base.shape[0] != n or not np.all(np.isfinite(base)):
        raise ValueError("the base columns must be as long as the KPI and finite")
    if not (0 <= max_lag <= n):
        raise ValueError("max_lag must be between 0 and the number of periods")
    if not (math.isfinite(kpi_value) and kpi_value > 0.0):
        raise ValueError("the value of a unit of KPI must be positive")


def paid_total_prior(kpi_total: float, spend_total: np.ndarray) -> tuple[float, float]:
    """(roi_mu, roi_sd) of the common ROI prior of the channels with spend, given their totals, for
    a count KPI without a value per unit (MODEL.md "Channels")."""
    spend_total = np.asarray(spend_total, dtype=np.float64)
    if not (math.isfinite(kpi_total) and kpi_total > 0.0 and spend_total.size > 0 and np.all(np.isfinite(spend_total)) and bool(np.all(spend_total > 0.0))):
        raise ValueError("the prior of the paid total needs a KPI total and spend totals above 0")
    mean = PAID_SHARE_MEAN * kpi_total / float(spend_total.sum())
    sd = PAID_SHARE_SD * kpi_total / math.sqrt(float(np.sum(spend_total**2)))
    if not (mean * mean > 0.0 and math.isfinite(sd * sd / (mean * mean))):
        raise ValueError("the totals are too large for a prior")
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
    return norm_cdf((roi_mu - math.log(value)) / roi_sd)


def ieee_exp(v: float) -> float:
    """`math.exp`, infinite where it overflows instead of raising: the engine's arithmetic."""
    try:
        return math.exp(v)
    except OverflowError:
        return math.inf


def ieee_divide(a: float, b: float) -> float:
    """`a / b` as IEEE arithmetic gives it, infinite or NaN where `b` is 0 and Python raises: the
    engine's, so that a point where `sigma` underflows has a log density that is not finite."""
    if b != 0.0:
        return a / b
    with np.errstate(divide="ignore", invalid="ignore"):
        return float(np.float64(a) / np.float64(b))


def _log_sigmoid(v: np.ndarray) -> np.ndarray:
    return -np.logaddexp(0.0, -v)


def unpack(theta: np.ndarray, data: ModelData) -> dict[str, np.ndarray]:
    """Splits the unconstrained vector of a model of `data` (MODEL.md "Priors") into blocks named
    as for spend alone: `log_roi` holds every effect coordinate, `ec_raw` every ec coordinate."""
    c, n_ec, n_rf, n_base = data.n_channels, data.n_ec, data.n_rf, data.n_base
    before_b = 2 * c + n_ec + n_rf
    theta = np.asarray(theta, dtype=np.float64)
    if theta.size != before_b + n_base + 1:
        raise ValueError("theta has the wrong length")
    return {
        "log_roi": theta[:c],
        "logit_alpha": theta[c : 2 * c],
        "ec_raw": theta[2 * c : 2 * c + n_ec],
        "log_slope": theta[2 * c + n_ec : before_b],
        "b": theta[before_b : before_b + n_base],
        "log_sigma": theta[before_b + n_base :],
    }


def per_channel_ec(ec_raw: np.ndarray, data: ModelData) -> np.ndarray:
    """The `ec` coordinates as one per channel, NaN for a linear channel, which has none."""
    out = np.full(data.n_channels, np.nan)
    out[~data.is_linear] = ec_raw
    return out


def constrain(theta: np.ndarray, data: ModelData) -> dict[str, np.ndarray]:
    """Unconstrained vector to the parameters of a model of `data`: `effect` is each channel's ROI
    or share, which `roi` (NaN without spend) and `share` restate; `slope` is 1 outside reach and
    frequency, `ec` NaN for a linear channel."""
    return named_parameters(unpack(theta, data), data)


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
            ec_raw[~data.is_linear],
            slope_raw,
            np.asarray(b, dtype=np.float64),
            [math.log(sigma)],
        ]
    )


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


def parameter_values(p: dict[str, np.ndarray], data: ModelData) -> dict[str, np.ndarray]:
    """The channels' parameters at the unconstrained blocks `p` of unpack(), and `gain`, each
    channel's total contribution on the scale of the scaled KPI."""
    share, rf = data.is_share, data.is_rf
    with np.errstate(over="ignore"):
        effect = np.where(share, sigmoid(p["log_roi"]), np.exp(p["log_roi"]))
        alpha = sigmoid(p["logit_alpha"])
        ec_raw = per_channel_ec(p["ec_raw"], data)
        ec_frac = sigmoid(ec_raw)
        ec = np.where(rf, RF_EC_SHIFT + np.exp(ec_raw), EC_LO + (EC_HI - EC_LO) * ec_frac)
    return {
        "effect": effect,
        "alpha": alpha,
        "ec_frac": ec_frac,
        "ec": ec,
        "slope": np.exp(p["log_slope"]),
        "gain": effect * data.effect_scale / data.y_std,
    }


def named_parameters(p: dict[str, np.ndarray], data: ModelData) -> dict[str, np.ndarray]:
    """What constrain() returns, from the unconstrained blocks `p` of unpack()."""
    v = parameter_values(p, data)
    slope = np.ones(data.n_channels)
    slope[data.is_rf] = v["slope"]
    total = v["effect"] * data.effect_scale
    with np.errstate(divide="ignore", invalid="ignore"):
        roi = np.where(data.spend_total > 0.0, total * data.kpi_value / data.spend_total, np.nan)
    return {
        "effect": v["effect"],
        "roi": roi,
        "share": total / data.kpi_total,
        "alpha": v["alpha"],
        "ec": v["ec"],
        "slope": slope,
        "b": p["b"].copy(),
        "sigma": np.exp(p["log_sigma"]),
    }


def channel_shape(
    x: np.ndarray, frequency: np.ndarray | None, alpha: float, ec: float | None, slope: float, max_lag: int, history: int
) -> tuple[np.ndarray, np.ndarray, np.ndarray | None, np.ndarray | None]:
    """A channel's shape `h` on its scaled series `x` (MODEL.md "Media transforms") and its
    derivatives by alpha, by ec (none for a linear channel, whose `ec` is None) and, for reach and
    frequency (a `frequency` given), by the slope: one value a period after the first `history`."""
    if frequency is None:
        a = adstock(x, alpha, max_lag, history)
        da = adstock_dalpha(x, alpha, max_lag, history)
        if ec is None:
            return a, da, None, None
        den = a + ec
        return a / den, ec / (den * den) * da, -a / (den * den), None
    seen = frequency > 0.0
    log_ratio = np.zeros(x.size)
    log_ratio[seen] = np.log(frequency[seen]) - math.log(ec)
    g = frequency_hill(frequency, ec, slope)
    curve = g * (1.0 - g)
    h = adstock(x * g, alpha, max_lag, history)
    dh_dalpha = adstock_dalpha(x * g, alpha, max_lag, history)
    dh_dec = adstock(x * (-slope / ec * curve), alpha, max_lag, history)
    dh_dslope = adstock(x * (curve * log_ratio), alpha, max_lag, history)
    return h, dh_dalpha, dh_dec, dh_dslope


def logp_and_grad(theta: np.ndarray, data: ModelData) -> tuple[float, np.ndarray]:
    """Log posterior density on the unconstrained scale, with all constants, and its gradient."""
    c, t = data.n_channels, data.n_times
    p = unpack(theta, data)
    v = parameter_values(p, data)
    alpha, ec, slope, gain = v["alpha"], v["ec"], v["slope"], v["gain"]
    sigma = ieee_exp(float(p["log_sigma"][0]))

    mean = data.base @ p["b"]
    q = np.empty((t, c))
    dq_dalpha = np.empty((t, c))
    dq_dec = np.zeros((t, c))
    dq_dslope = np.empty((t, data.n_rf))
    j = 0
    for i in range(c):
        f = data.frequency[:, i] if data.is_rf[i] else None
        h, dh_dalpha, dh_dec, dh_dslope = channel_shape(data.media[:, i], f, alpha[i], None if data.is_linear[i] else ec[i], slope[j] if data.is_rf[i] else 1.0, data.max_lag, data.history)
        total = h.sum()
        q[:, i] = h / total
        dq_dalpha[:, i] = dh_dalpha / total - h * dh_dalpha.sum() / (total * total)
        if dh_dec is not None:
            dq_dec[:, i] = dh_dec / total - h * dh_dec.sum() / (total * total)
        if data.is_rf[i]:
            dq_dslope[:, j] = dh_dslope / total - h * dh_dslope.sum() / (total * total)
            j += 1
        mean = mean + gain[i] * q[:, i]

    resid = np.where(data.recorded, data.y - mean, 0.0)
    ss = float(resid @ resid)
    r = resid / (sigma * sigma)
    pulls = {
        "effect": gain * (r @ q),
        "alpha": gain * (r @ dq_dalpha),
        "ec": gain * (r @ dq_dec),
        "slope": gain[data.is_rf] * (r @ dq_dslope),
        "base": data.base.T @ r,
    }
    return assemble(p, v, data, pulls, [ss], [data.n_recorded])


def assemble(
    p: dict[str, np.ndarray], v: dict[str, np.ndarray], data: ModelData, pulls: dict[str, np.ndarray], ss: list[float], n_obs: list[int]
) -> tuple[float, np.ndarray]:
    """The log density and gradient of the blocks of unpack() given the likelihood's pull on each
    (MODEL.md "Log density and gradient"; a geo model forms them its own way); `ss[i]` and
    `n_obs[i]` are the residual sum of squares and the count of the observations of `sigma[i]`."""
    c = data.n_channels
    log_roi, logit_alpha, ec_raw, b, log_slope = p["log_roi"], p["logit_alpha"], p["ec_raw"], p["b"], p["log_slope"]
    effect, alpha, slope = v["effect"], v["alpha"], v["slope"]
    share, rf, saturates = data.is_share, data.is_rf, ~data.is_linear
    ec_frac, ec, ec_mu, ec_sd = v["ec_frac"][saturates], v["ec"][saturates], data.ec_mu[saturates], data.ec_sd[saturates]
    ec_rf = rf[saturates]
    log_roi_sd = np.array([math.log(s) for s in data.roi_sd])
    log_ec_sd = np.array([math.log(s) for s in ec_sd])
    share_norm = np.array([log_beta(a, b_) for a, b_ in zip(data.share_a, data.share_b)])
    alpha_norm = np.array([log_beta(a, b_) for a, b_ in zip(data.alpha_a, data.alpha_b)])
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
                ec_rf,
                -0.5 * ((ec_raw - ec_mu) / ec_sd) ** 2 - log_ec_sd - 0.5 * LOG_2PI,
                -0.5 * ((ec - ec_mu) / ec_sd) ** 2
                - log_ec_sd
                - 0.5 * LOG_2PI
                - data.ec_log_norm[saturates]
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
    sigma_grad = []
    for log_sigma, ss_i, n in zip(p["log_sigma"], ss, n_obs):
        log_sigma = float(log_sigma)
        sigma = ieee_exp(log_sigma)
        var = sigma * sigma
        lp += math.log(2.0) - 0.5 * var / SIGMA_SD**2 - math.log(SIGMA_SD) - 0.5 * LOG_2PI + log_sigma
        lp += -0.5 * ieee_divide(ss_i, var) - n * log_sigma - 0.5 * n * LOG_2PI
        sigma_grad.append(-n + ieee_divide(ss_i, var) - var / SIGMA_SD**2 + 1.0)

    dec_draw = (EC_HI - EC_LO) * ec_frac * (1.0 - ec_frac)
    pull, pull_ec = pulls["effect"], pulls["ec"][saturates]
    grad_parts = [
        np.where(
            share,
            pull * (1.0 - effect) + data.share_a - (data.share_a + data.share_b) * effect,
            pull + roi_prior_grad,
        ),
        pulls["alpha"] * alpha * (1.0 - alpha) + (data.alpha_a - (data.alpha_a + data.alpha_b) * alpha),
        np.where(
            ec_rf,
            pull_ec * (ec - RF_EC_SHIFT) - (ec_raw - ec_mu) / ec_sd**2,
            (pull_ec - (ec - ec_mu) / ec_sd**2) * dec_draw + (1.0 - 2.0 * ec_frac),
        ),
    ]
    if data.n_rf > 0:
        grad_parts.append(pulls["slope"] * slope - (log_slope - slope_mu) / slope_sd**2)
    grad_parts += [pulls["base"] - b / data.coef_sd**2, sigma_grad]
    return lp, np.concatenate(grad_parts)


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
            ec_start[~data.is_linear],
            data.slope_mu[data.is_rf],
            np.zeros(data.n_base),
            [0.0],
        ]
    )


def quick_estimate(
    data: ModelData, start: np.ndarray | None = None, max_iterations: int = QUICK_MAX_ITERATIONS
) -> dict:
    """The posterior mode on the unconstrained scale by L-BFGS on -logp (MODEL.md "Sampler"). `start`
    replaces quick_start(), for the tests; `max_iterations` stops it early, which is how its path is
    compared with the engine's."""
    x = quick_start(data) if start is None else np.asarray(start, dtype=np.float64)
    return maximize(lambda theta: logp_and_grad(theta, data), x, max_iterations)


def maximize(density, x: np.ndarray, max_iterations: int = QUICK_MAX_ITERATIONS) -> dict:
    """The L-BFGS of quick_estimate() from `x` on any `density` returning (logp, gradient): a geo
    model's quick estimate runs the same method on its own density."""

    def f(x: np.ndarray) -> tuple[float, np.ndarray]:
        lp, grad = density(x)
        return -lp, -grad

    def result(stop: str) -> dict:
        return {"theta": x, "logp": -fx, "iterations": iterations, "evaluations": evaluations, "stop": stop}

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
