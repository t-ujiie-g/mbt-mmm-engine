"""Three ways to say, before a test is run, how much each channel's ROI interval would narrow if
the next periods followed a plan, as bench/decisions/next_move_methods.py measured them. The one
chosen, importance weighting, is `next_move` in post_reference.py (MODEL.md "Next move").
"""

from __future__ import annotations

import math

import numpy as np

import model_reference as model
import post_reference as post

LOW, HIGH = 0.05, 0.95


def log_width(values: np.ndarray, weights: np.ndarray | None = None) -> float:
    """log(q95 / q05) of positive `values`, the quantiles weighted by `weights` (equal if None):
    the inverse of the cumulative weight at the midpoints of the sorted values, linearly."""
    order = np.argsort(values)
    x = np.log(np.asarray(values, dtype=np.float64)[order])
    w = np.full(x.size, 1.0 / x.size) if weights is None else np.asarray(weights, dtype=np.float64)[order]
    w = w / w.sum()
    mid = np.cumsum(w) - 0.5 * w
    return float(np.interp(HIGH, mid, x) - np.interp(LOW, mid, x))


def plan_means(draws: np.ndarray, data: model.ModelData, future_base: np.ndarray, media: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    """The expected KPI over a plan's periods under each draw (draws x H) and each draw's noise
    standard deviation (draws), in KPI units."""
    scaled = np.asarray(media, dtype=np.float64) / data.media_median
    means, sds = [], []
    for theta in draws:
        p = model.constrain(theta, data)
        baseline, contrib = post.plan_parts(p, data, future_base, scaled, None)
        means.append(baseline + contrib.sum(axis=1))
        sds.append(float(p["sigma"][0]) * data.y_std)
    return np.array(means), np.array(sds)


def roi_draws(draws: np.ndarray, data: model.ModelData) -> np.ndarray:
    """Each channel's ROI under each draw (draws x C): the exponential of its log ROI."""
    return np.exp(np.asarray(draws)[:, : data.n_channels])


def importance_shrink(
    draws: np.ndarray, data: model.ModelData, future_base: np.ndarray, media: np.ndarray, replications: int, seed: int
) -> dict:
    """The ratio of each channel's log interval width after the plan to before, by importance
    weighting of the draws over `replications` simulated KPIs (MODEL.md "Next move"), and the
    median effective number of draws."""
    means, sds = plan_means(draws, data, future_base, media)
    roi = roi_draws(draws, data)
    before = np.array([log_width(roi[:, c]) for c in range(data.n_channels)])
    rng = np.random.default_rng(seed)
    n = draws.shape[0]
    ratios, ess = [], []
    for _ in range(replications):
        pick = int(rng.integers(n))
        y = means[pick] + sds[pick] * rng.standard_normal(means.shape[1])
        logw = -0.5 * np.sum(((y - means) / sds[:, None]) ** 2, axis=1) - means.shape[1] * np.log(sds)
        w = np.exp(logw - logw.max())
        w = np.minimum(w, w.mean() * math.sqrt(n))
        ess.append(float(w.sum() ** 2 / (w * w).sum()))
        ratios.append([log_width(roi[:, c], w) / before[c] for c in range(data.n_channels)])
    return {"ratio": np.mean(ratios, axis=0).tolist(), "ess": float(np.median(ess))}


def fisher_shrink(
    draws: np.ndarray, data: model.ModelData, future_base: np.ndarray, media: np.ndarray, points: int, seed: int, step: float = 1e-5
) -> dict:
    """The ratio of each channel's sd of log ROI after the plan to before: covariance of the draws
    `S` against `(S^-1 + F)^-1`, `F` the plan's Fisher information (`plan_fisher`) averaged over
    `points` draws picked at random."""
    cov = np.cov(np.asarray(draws).T)
    rng = np.random.default_rng(seed)
    picks = rng.choice(draws.shape[0], size=points, replace=False)
    fisher = sum(plan_fisher(draws[s], data, future_base, media, step) for s in picks) / points
    after = np.linalg.inv(np.linalg.inv(cov) + fisher)
    c = data.n_channels
    return {"ratio": np.sqrt(np.diag(after)[:c] / np.diag(cov)[:c]).tolist()}


def plan_fisher(theta: np.ndarray, data: model.ModelData, future_base: np.ndarray, media: np.ndarray, step: float) -> np.ndarray:
    """The Fisher information of a plan's periods at `theta`: J^T J / sigma^2, J the Jacobian of
    their standardised mean by central differences."""
    jac = np.empty((future_base.shape[0], theta.size))
    for i in range(theta.size):
        up, down = theta.copy(), theta.copy()
        up[i] += step
        down[i] -= step
        m_up, _ = plan_means(up[None, :], data, future_base, media)
        m_down, _ = plan_means(down[None, :], data, future_base, media)
        jac[:, i] = (m_up[0] - m_down[0]) / (2.0 * step * data.y_std)
    sigma = math.exp(float(theta[-1]))
    return jac.T @ jac / (sigma * sigma)


def laplace_shrink(data: model.ModelData, future_base: np.ndarray, media: np.ndarray, step: float = 1e-5) -> dict:
    """The ratio of each channel's standard deviation of log ROI after the plan to before under the
    Laplace approximation at the quick estimate: (H + F)^-1 against H^-1, H the negative Hessian of
    the log density by central differences of its gradient."""
    mode = model.quick_estimate(data)["theta"]
    n = mode.size
    hessian = np.empty((n, n))
    for i in range(n):
        up, down = mode.copy(), mode.copy()
        up[i] += step
        down[i] -= step
        hessian[:, i] = -(model.logp_and_grad(up, data)[1] - model.logp_and_grad(down, data)[1]) / (2.0 * step)
    hessian = 0.5 * (hessian + hessian.T)
    before = np.linalg.inv(hessian)
    after = np.linalg.inv(hessian + plan_fisher(mode, data, future_base, media, step))
    c = data.n_channels
    return {"ratio": np.sqrt(np.diag(after)[:c] / np.diag(before)[:c]).tolist()}
