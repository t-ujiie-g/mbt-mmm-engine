"""Reference of the package `transform`: scaling, the baseline's design columns and the media
transforms (MODEL.md "Baseline", "Media transforms")."""

from __future__ import annotations

import math

import numpy as np

from num_reference import is_constant


# The weekday columns (MODEL.md "Baseline"): a week's days, and the value of first_weekday for none.
WEEKDAYS = 7
NO_WEEKDAY = -1


def first_weekday(config: dict) -> int:
    """The day of the week of the first period (Monday 0), or NO_WEEKDAY for no weekday columns
    (MODEL.md "Baseline"); a config without the key has none ("Defaults")."""
    w = config.get("first_weekday", NO_WEEKDAY)
    if not (isinstance(w, (int, np.integer)) and not isinstance(w, bool) and NO_WEEKDAY <= w < WEEKDAYS):
        raise ValueError("first_weekday must be a whole number from -1 to 6")
    return int(w)


def scale_media(spend: np.ndarray, history: int = 0) -> tuple[np.ndarray, np.ndarray]:
    """Divides each column by the median of its non-zero values. Returns (scaled, medians). The first
    `history` rows are before the KPI: they take part in the median, but activity in them alone is none.
    Values too far apart to be scaled are refused."""
    spend = np.asarray(spend, dtype=np.float64)
    medians = np.empty(spend.shape[1])
    for c in range(spend.shape[1]):
        nonzero = spend[:, c][spend[:, c] > 0.0]
        if not np.any(spend[history:, c] > 0.0):
            raise ValueError(f"channel {c} has no spend")
        medians[c] = float(np.median(nonzero))
    return finite_media(spend / medians), medians


def finite_media(scaled: np.ndarray) -> np.ndarray:
    """The scaled variables, refused when dividing by the median overflowed."""
    if not np.all(np.isfinite(scaled)):
        raise ValueError("a channel's values are too far apart to be scaled")
    return scaled


def scale_kpi(y: np.ndarray) -> tuple[np.ndarray, float, float]:
    """Centres and scales the KPI with the population standard deviation."""
    y = np.asarray(y, dtype=np.float64)
    mean = float(y.mean())
    std = float(y.std())
    if is_constant(y) or std == 0.0:
        raise ValueError("the KPI is constant")
    return (y - mean) / std, mean, std


def knot_design(n_times: int, n_knots: int) -> np.ndarray:
    """Weights of the time-varying intercept, n_times x n_knots (MODEL.md "Baseline"): knot k at
    k * (n_times - 1) / (n_knots - 1), each row interpolated linearly between the two knots around
    it; one knot is a constant intercept."""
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
    return standardize_like(x, x)


def standardize_like(values: np.ndarray, history: np.ndarray) -> np.ndarray:
    """`values` centred and scaled as standardize() does `history`; zeros when that is constant."""
    values = np.asarray(values, dtype=np.float64)
    history = np.asarray(history, dtype=np.float64)
    std = float(history.std())
    return np.zeros_like(values) if is_constant(history) or std == 0.0 else (values - history.mean()) / std


def adstock(x: np.ndarray, alpha: float, max_lag: int, history: int = 0) -> np.ndarray:
    """Geometric adstock with normalised weights; what is before the series is zero. The first `history`
    values are before the KPI: they carry over into the values returned, those of the periods after."""
    x = np.asarray(x, dtype=np.float64)
    num = np.zeros_like(x)
    den = 0.0
    w = 1.0
    for lag in range(max_lag + 1):
        num[lag:] += w * x[: x.size - lag]
        den += w
        w *= alpha
    return num[history:] / den


def adstock_dalpha(x: np.ndarray, alpha: float, max_lag: int, history: int = 0) -> np.ndarray:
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
    return ((dnum * den - num * dden) / (den * den))[history:]


def hill(a: np.ndarray, ec: float) -> np.ndarray:
    """Hill saturation with slope 1: a / (a + ec)."""
    return a / (a + ec)


def frequency_hill(frequency: np.ndarray, ec: float, slope: float) -> np.ndarray:
    """Hill saturation of a frequency: f^slope / (f^slope + ec^slope), 0 where there is none."""
    f = np.asarray(frequency, dtype=np.float64)
    g = np.zeros_like(f)
    seen = f > 0.0
    g[seen] = 1.0 / (1.0 + np.exp(slope * (math.log(ec) - np.log(f[seen]))))
    return g
