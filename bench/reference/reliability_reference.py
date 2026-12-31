"""Reference of the package `reliability`: the flags and labels of MODEL.md "Reliability labels",
the layers' trade-offs ("Layers") and the recurring peaks of the KPI."""

from __future__ import annotations

import math

import numpy as np

from diagnostics_reference import ess_bulk, rhat
from geo_reference import GeoData
from model_reference import ModelData
from num_reference import is_constant, sigmoid, sum_from_first, trigamma


# The thresholds of MODEL.md "Reliability labels", provisional until tuned on real data.
RATIO_LOW, RATIO_HIGH = 5.0, 15.0
MIN_ACTIVE_PERIODS = 8
MIN_VARIATION = 0.2
MAX_CORRELATION = 0.8
MIN_CONTRACTION = 0.2
INTERVAL_MEDIUM, INTERVAL_LOW = 3.0, 6.0
MAX_RHAT = 1.01
MIN_ESS = 400.0
# A channel of a geo model whose `local_share` is below this has `no_geo_variation`.
MIN_LOCAL_SHARE = 0.05
# From this `local_share` on, a channel of a geo model has no `low_variation`.
LOCAL_VARIATION_SHARE = 0.5
# Divergent transitions after the warm-up, as a share of the draws kept, from which every channel
# is labelled low; any divergent transition keeps every channel from high.
MAX_DIVERGENT_SHARE = 0.01
# `seasonal_overlap`: the calendar shares of the KPI and of a channel's variable that raise it
# together, and the season correlation that raises it alone.
KPI_SEASON_SHARE = 0.4
CHANNEL_SEASON_SHARE = 0.6
SEASON_CORRELATION = 0.4
# The median contribution share below which an effect is too small to read.
MIN_EFFECT_SHARE = 0.02
# A model with more periods in a year than this is finer than weeks.
MAX_WEEKS_IN_YEAR = 53.0
# Correlation with the KPI from which a control is mostly the KPI again.
KPI_LIKE_CORRELATION = 0.95
# Correlation of the effect draws of two media of a group below which they trade off (MODEL.md
# "Layers").
TRADE_OFF_CORRELATION = -0.5
# Recurring peaks of the KPI (MODEL.md "Recurring peaks of the KPI").
PEAK_RISE = 3.0
MAD_SCALE = 1.4826
# The flags that make a channel's label low.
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
    "kpi_like_mediator",
    "negative_own",
    "daily_carryover",
)
# What the total effect of a full funnel does not take from the direct part, and what it takes from
# the paths through the mediators (MODEL.md "Reliability labels of a full funnel").
OF_THE_DIRECT_PART = ("prior_dominated", "wide_interval", "moderate_interval", "small_effect")
OF_A_RUN = ("not_converged", "divergent_transitions", "many_divergent_transitions")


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
    if is_constant(a) or is_constant(b) or not (aa > 0.0 and bb > 0.0):
        return math.nan
    return ab / math.sqrt(aa * bb)


def trade_offs(effect: np.ndarray, group_of) -> list[dict]:
    """Per channel the lowest correlation of its effect draws (chains x draws x C) with another
    channel of its group, that channel, and whether it trades off (MODEL.md "Layers", "Trade-off
    between media")."""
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


def geo_label(channel_label: str, activity: dict) -> str:
    """The label of a channel in one geo from the summary of what its activity there brought over the
    data (MODEL.md "Results per geo")."""
    narrow = 0.0 < activity["q95"] <= INTERVAL_LOW * activity["q05"]
    return lower_label(channel_label, "medium" if narrow else "low")


# The label of an evaluated event: the band of the check windows, how many outside it make it low,
# and the width one of them must be within.
EVENT_CHECK_BAND = 0.1
EVENT_CHECKS_LOW = 2
EVENT_CHECK_WIDTH = 1.25
# How much the multiplier changes, with a control at its usual level, for it to have moved with the event.
EVENT_USUAL_CHANGE = 0.05


def moved_with_event(multiplier: float, usual: float) -> bool:
    """Whether a control moved with the event, from the medians of the event's multiplier with the
    control as planned and at its usual level (MODEL.md "Evaluation of an event")."""
    if not (math.isfinite(multiplier) and math.isfinite(usual) and multiplier > 0.0 and usual > 0.0):
        return False
    return max(usual / multiplier, multiplier / usual) >= 1.0 + EVENT_USUAL_CHANGE


def event_label(
    n_times: int, periods_per_year: float, checks: list[tuple[float, float]], kpi_like: bool = False
) -> tuple[str, list[str], int]:
    """The label of an evaluated event fitted on `n_times` days, its flags and the check windows off,
    from the 5% and 95% points of each check window's multiplier and `kpi_like` (MODEL.md
    "Reliability labels", label of an evaluated event)."""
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


# The share of the draws below which the effective draws of a next move lower its label.
NEXT_MOVE_ESS_SHARE = 0.4
# The same for a full funnel (MODEL.md "Next move of a full funnel").
FUNNEL_NEXT_MOVE_ESS_SHARE = 0.01


def next_move_flags(effective_draws: float, draws: int, n_times: int, horizon: int, periods_per_year: float, full_funnel: bool = False, several_geos: bool = False) -> list[str]:
    """The flags of a next move (MODEL.md "Reliability labels"): `few_effective_draws` below
    NEXT_MOVE_ESS_SHARE of the draws, or FUNNEL_NEXT_MOVE_ESS_SHARE for a `full_funnel`;
    `form_changes` when data under one year reaches it; `several_geos`, which has no effective draws,
    in place of the first."""
    least = FUNNEL_NEXT_MOVE_ESS_SHARE if full_funnel else NEXT_MOVE_ESS_SHARE
    flags = []
    if not several_geos and not effective_draws >= least * draws:
        flags.append("few_effective_draws")
    whole = int(math.floor(periods_per_year))
    if n_times < whole <= n_times + horizon:
        flags.append("form_changes")
    if several_geos:
        flags.append("several_geos")
    return flags


def next_move_label(channel_label: str, flags: list[str]) -> str:
    """The channel's label lowered by the flags of a next move (MODEL.md "Reliability labels")."""
    out = channel_label
    if "few_effective_draws" in flags or "several_geos" in flags:
        out = lower_label(out, "medium")
    if "form_changes" in flags:
        out = "low"
    return out


def recorded_periods(recorded, n_times: int) -> list[int]:
    """The periods with a KPI (MODEL.md "Periods without a record"), all of them for None."""
    return [t for t in range(n_times) if recorded is None or recorded[t]]


def season_readable(recorded, n_times: int, periods_per_year: float) -> bool:
    """Whether two years of data are there, and as many recorded periods as two in each of the P_R bins
    of the year that hold one."""
    p = int(math.floor(periods_per_year))
    known = recorded_periods(recorded, n_times)
    return p >= 1 and n_times >= 2 * p and len(known) >= 2 * len({t % p for t in known})


def calendar_share(x, periods_per_year: float, recorded=None) -> float:
    """How much of `x` repeats with the calendar, net of what noise gives (MODEL.md "Reliability
    labels"): over the T_R recorded periods in P_R bins, t mod floor(periods_per_year), 1 - (SSR /
    (T_R - P_R)) / (SST / (T_R - 1)). Not a number unless season_readable(), or for a constant series."""
    if not season_readable(recorded, len(x), periods_per_year):
        return math.nan
    p = int(math.floor(periods_per_year))
    known = recorded_periods(recorded, len(x))
    values = [float(x[t]) for t in known]
    bins = {b: [float(x[t]) for t in known if t % p == b] for b in {t % p for t in known}}
    mean = sum_from_first(values) / len(values)
    profile = {b: sum_from_first(of_bin) / len(of_bin) for b, of_bin in bins.items()}
    ssr = sum_from_first([(v - profile[t % p]) ** 2 for t, v in zip(known, values)])
    sst = sum_from_first([(v - mean) ** 2 for v in values])
    if is_constant(values) or not sst > 0.0:
        return math.nan
    return 1.0 - (ssr / (len(values) - len(bins))) / (sst / (len(values) - 1))


def season_correlation(x, kpi, periods_per_year: float, recorded=None) -> float:
    """How far `x` follows the season of `kpi` (MODEL.md "Reliability labels"). Not a
    number below two years, when either series is constant or when no pair of years has two periods
    recorded in both."""
    t = len(x)
    p = int(math.floor(periods_per_year))
    known = recorded_periods(recorded, t)
    if p < 1 or t < 2 * p or is_constant([x[i] for i in known]) or is_constant([kpi[i] for i in known]):
        return math.nan
    years = t // p
    is_known = set(known)
    total = 0.0
    pairs = 0
    for a in range(years):
        for b in range(years):
            both = [i for i in range(p) if a * p + i in is_known and b * p + i in is_known]
            if a != b and len(both) >= 2:
                r = correlation([x[a * p + i] for i in both], [kpi[b * p + i] for i in both])
                total += 0.0 if math.isnan(r) else r
                pairs += 1
    return total / pairs if pairs else math.nan


def season_overlaps(kpi, variables, periods_per_year: float, recorded=None) -> list[dict]:
    """Per variable its calendar share, its season correlation with the KPI, and whether they raise
    `seasonal_overlap`."""
    kpi_share = calendar_share(kpi, periods_per_year, recorded)
    out = []
    for x in variables:
        share = calendar_share(x, periods_per_year, recorded)
        r = season_correlation(x, kpi, periods_per_year, recorded)
        overlaps = (share >= CHANNEL_SEASON_SHARE and kpi_share >= KPI_SEASON_SHARE) or r >= SEASON_CORRELATION
        out.append({"calendar_share": share, "season_correlation": r, "overlaps": bool(overlaps)})
    return out


def level_of_points(points: float) -> str:
    """The data level the data points per effect give."""
    return "low" if points < RATIO_LOW else ("medium" if points < RATIO_HIGH else "high")


def correlations(columns: np.ndarray) -> np.ndarray:
    """NumPy's corrcoef of the columns, not a number where a column is constant."""
    c = columns.shape[1]
    with np.errstate(invalid="ignore", divide="ignore"):
        out = np.corrcoef(columns, rowvar=False).reshape(c, c)
    constant = [i for i in range(c) if is_constant(columns[:, i])]
    out[constant, :] = out[:, constant] = math.nan
    return out


def data_flags(variable: np.ndarray, n_base: int, kpi, periods_per_year: float, recorded=None) -> dict:
    """Flags that depend on the inputs alone (MODEL.md "Reliability labels"), from each channel's
    variable (T x C) as the data has it; `kpi` and `periods_per_year` give the season. All of them
    read the `recorded` periods."""
    spend = np.asarray(variable, dtype=np.float64)
    t, c = spend.shape
    kpi_share = calendar_share(kpi, periods_per_year, recorded)
    unchecked = not season_readable(recorded, t, periods_per_year)
    seasons = season_overlaps(kpi, spend.T, periods_per_year, recorded)
    spend = spend[recorded_periods(recorded, t)]
    ratio = len(spend) / (c + n_base)
    corr = correlations(spend)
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
        if seasons[i]["overlaps"]:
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
                "calendar_share": seasons[i]["calendar_share"],
                "season_correlation": seasons[i]["season_correlation"],
            }
        )
    return {
        "points_per_effect": ratio,
        "data_level": level_of_points(ratio),
        "kpi_calendar_share": kpi_share,
        "channels": channels,
    }


def local_share(x: np.ndarray) -> float:
    """How much of the variation over time within the geos of `x` (G x T, per capita) the geos do not
    share: 0 when they all move alike, and when nothing varies."""
    since_first = x - x[:, :1]  # so that a constant series varies by exactly 0
    within = since_first - since_first.mean(axis=1, keepdims=True)
    apart = within - within.mean(axis=0, keepdims=True)
    varies = float((within**2).sum())
    return float((apart**2).sum()) / varies if varies > 0.0 else 0.0


def geo_data_flags(flags: dict, data: GeoData) -> dict:
    """`data_flags` of the country's series made those of a geo model (MODEL.md "Reliability labels
    of a geo model"): each channel gets `local_share`, `points_per_effect` and `data_level`, and the
    run takes the points of the channel that has the most."""
    pop = data.population
    effective = float(pop.sum()) ** 2 / float((pop**2).sum())
    channels = []
    for i, channel in enumerate(flags["channels"]):
        share = 0.0 if data.national[i] else local_share(data.by_geo(data.media[:, i])[:, data.history :][:, data.recorded])
        points = flags["points_per_effect"] * (1.0 + (effective - 1.0) * share)
        raised = channel["flags"]
        if share >= LOCAL_VARIATION_SHARE:
            raised = [flag for flag in raised if flag != "low_variation"]
        flat = ["no_geo_variation"] if share < MIN_LOCAL_SHARE else []
        channels.append(
            {**channel, "flags": raised + flat, "local_share": share, "points_per_effect": points, "data_level": level_of_points(points)}
        )
    most = max((c["points_per_effect"] for c in channels), default=flags["points_per_effect"])
    return {**flags, "points_per_effect": most, "data_level": level_of_points(most), "channels": channels}


def control_correlations(kpi, controls) -> list[float]:
    """The correlation of each control with the KPI, both as the model reads them (over the periods
    recorded, before they are centred and scaled), as NumPy's corrcoef gives it: not a number when
    either is constant."""
    y = np.asarray(kpi, dtype=np.float64)
    out = []
    for x in controls:
        out.append(float(correlations(np.column_stack([np.asarray(x, dtype=np.float64), y]))[0, 1]))
    return out


def kpi_like_controls(kpi, controls) -> list[int]:
    """The controls whose correlation with the KPI is at least KPI_LIKE_CORRELATION, by their index
    (MODEL.md "Reliability labels"). A correlation that is not a number raises nothing."""
    return [k for k, r in enumerate(control_correlations(kpi, controls)) if r >= KPI_LIKE_CORRELATION]


def control_flags(kpi, controls) -> list[str]:
    """`kpi_like_control`, which every channel takes, when any control is KPI-like."""
    return ["kpi_like_control"] if kpi_like_controls(kpi, controls) else []


def mediator_flags(kpi, mediators) -> list[str]:
    """`kpi_like_mediator`, which every channel of the outcome model takes, when any mediator is
    KPI-like (MODEL.md "Reliability labels of a full funnel")."""
    return ["kpi_like_mediator"] if kpi_like_controls(kpi, mediators) else []


def daily_flags(periods_per_year: float) -> list[str]:
    """`daily_carryover`, which every channel takes, for periods finer than weeks."""
    return ["daily_carryover"] if periods_per_year > MAX_WEEKS_IN_YEAR else []


def own_flags(own_median: float) -> list[str]:
    """`negative_own` when the median over the draws of what a mediator brings by itself is below 0.
    A median that is not a number raises no flag."""
    return ["negative_own"] if own_median < 0.0 else []


def total_flags(direct: list[str], paths: list[list[str]], interval_ratio: float, share_median: float) -> list[str]:
    """The flags of a channel's total effect, from those of its direct part, those of each path (the
    channel's in the mediator's model and the mediator's), and the interval and share of the total."""
    kept = [f for f in direct if f not in OF_THE_DIRECT_PART]
    of_runs = [f for f in OF_A_RUN if f not in kept and any(f in path for path in paths)]
    return [*kept, *interval_flags(interval_ratio), *effect_flags(share_median), *of_runs]


def effect_prior_variance(data: ModelData) -> np.ndarray:
    """The prior variance of each channel's effect coordinate: roi_sd^2 for log ROI, and for the
    logit of a share with a Beta(share_a, share_b) prior trigamma(share_a) + trigamma(share_b)."""
    return np.array(
        [
            trigamma(float(a)) + trigamma(float(b)) if share else float(sd) ** 2
            for share, sd, a, b in zip(data.is_share, data.roi_sd, data.share_a, data.share_b)
        ]
    )


def interval_flags(ratio: float) -> list[str]:
    """The flag of an effect whose 95% point is `ratio` times its 5% point."""
    if ratio > INTERVAL_LOW:
        return ["wide_interval"]
    return ["moderate_interval"] if ratio > INTERVAL_MEDIUM else []


def posterior_flags(effect: np.ndarray, data: ModelData) -> list[dict]:
    """Flags read off the draws of each channel's effect coordinate (chains x draws x C), with
    `contraction` and `interval_ratio`, as MODEL.md "Reliability labels" sets them."""
    effect = np.asarray(effect, dtype=np.float64)
    prior_variance = effect_prior_variance(data)
    out = []
    for i in range(effect.shape[2]):
        chains = effect[:, :, i]
        flat = chains.reshape(-1)
        contraction = 1.0 - float(flat.var()) / prior_variance[i]
        lo, hi = np.quantile(flat, [0.05, 0.95])
        if data.is_share[i]:
            interval_ratio = float(sigmoid(np.array(hi)) / sigmoid(np.array(lo)))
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
        flags += interval_flags(interval_ratio)
        if not r <= MAX_RHAT or not ess >= MIN_ESS:
            flags.append("not_converged")
        out.append(
            {"flags": flags, "contraction": contraction, "interval_ratio": interval_ratio, "rhat": r, "ess_bulk": ess}
        )
    return out


def running_median(y, h: int, recorded=None) -> list[float]:
    """The median of y over the recorded periods among t - h to t + h, at every recorded t (NumPy's
    median: the mean of the middle two of an even number)."""
    known = recorded_periods(recorded, len(y))
    return [float(np.median([float(y[i]) for i in known if abs(i - t) <= h])) for t in known]


def recurring_peaks(kpi, periods_per_year: float, recorded=None) -> list[tuple[int, int]]:
    """Periods of the year in which the KPI rises above its running median every year, as runs of
    bins (first bin, number of bins) (MODEL.md "Recurring peaks of the KPI")."""
    t = len(kpi)
    known = recorded_periods(recorded, t)
    p = int(math.floor(periods_per_year))
    if p < 1 or t < 2 * p:
        return []
    w = max(3, (p // 4) | 1)
    rise = [float(kpi[i]) - m for i, m in zip(known, running_median(kpi, w // 2, recorded))]
    centre = float(np.median(rise))
    spread = MAD_SCALE * float(np.median([abs(r - centre) for r in rise]))
    if not spread > 0.0:
        return []
    of_bin = [[r for i, r in zip(known, rise) if i % p == b] for b in range(p)]
    peak = [len(rises) >= 2 and all(r > PEAK_RISE * spread for r in rises) for rises in of_bin]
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
    """One label per channel from the data level (a geo model's channel has its own) and the union of its flags: from the data, from
    its preparation (`reported_outcome`, `no_search_volume`, `demand_harvesting`, `reported_kpi`),
    from its posterior, from its effect and from the run (the baseline's included)."""
    if data_level == "low" or any(f in LOW_FLAGS for f in flags):
        return "low"
    return "medium" if flags else "high"
