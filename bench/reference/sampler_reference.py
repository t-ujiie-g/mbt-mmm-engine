"""Reference of the package `sampler` (MODEL.md "Sampler"): nuts-rs 0.19.0 (Adrian Seyboldt and the
PyMC developers, MIT, https://github.com/pymc-devs/nuts-rs) reduced to a diagonal mass matrix. The state
moves in `z = x / scale` with unit kinetic energy, `scale` the root of the inverse mass matrix's diagonal."""

from __future__ import annotations

import math
from dataclasses import dataclass

import numpy as np

from model_reference import ModelData, logp_and_grad
from num_reference import Rng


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
