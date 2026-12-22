// rhat and ess_bulk of one parameter from its chains (MODEL.md "Diagnostics"), for the measurements
// that hold the draws of a geo run. Ported from bench/reference/diagnostics_reference.py;
// checkDiagnostics() compares it with that reference's golden.
import { readGolden } from "./harness.mjs";
import { quantile, sum } from "./stats.mjs";

const PPF_A = [-3.969683028665376e1, 2.209460984245205e2, -2.759285104469687e2, 1.38357751867269e2, -3.066479806614716e1, 2.506628277459239];
const PPF_B = [-5.447609879822406e1, 1.615858368580409e2, -1.556989798598866e2, 6.680131188771972e1, -1.328068155288572e1, 1];
const PPF_C = [-7.784894002430293e-3, -3.223964580411365e-1, -2.400758277161838, -2.549732539343734, 4.374664141464968, 2.938163982698783];
const PPF_D = [7.784695709041462e-3, 3.224671290700398e-1, 2.445134137142996, 3.754408661907416, 1];
const PPF_LOW = 0.02425;
const horner = (coef, x) => coef.reduce((acc, c) => acc * x + c, 0);

function normPpf(p) {
  if (p < PPF_LOW || p > 1 - PPF_LOW) {
    const q = Math.sqrt(-2 * Math.log(Math.min(p, 1 - p)));
    return ((p < 0.5 ? 1 : -1) * horner(PPF_C, q)) / horner(PPF_D, q);
  }
  const q = p - 0.5;
  return (horner(PPF_A, q * q) * q) / horner(PPF_B, q * q);
}

// Each chain cut into its first and last half; the middle draw of an odd count is dropped.
function split(chains) {
  const half = Math.floor(chains[0].length / 2);
  return [...chains.map((c) => c.slice(0, half)), ...chains.map((c) => c.slice(c.length - half))];
}

// Every draw replaced by the normal score of its rank over all chains, ties sharing a rank.
function rankNormalized(chains) {
  const n = chains[0].length;
  const flat = Float64Array.from(chains.flatMap((c) => Array.from(c)));
  const order = Array.from(flat, (_, i) => i).sort((a, b) => flat[a] - flat[b]);
  const z = new Float64Array(flat.length);
  for (let i = 0; i < order.length; ) {
    let j = i;
    while (j + 1 < order.length && flat[order[j + 1]] === flat[order[i]]) j++;
    const score = normPpf((0.5 * (i + j) + 1 - 0.375) / (flat.length + 0.25));
    for (; i <= j; i++) z[order[i]] = score;
  }
  return chains.map((_, c) => z.subarray(c * n, (c + 1) * n));
}

const mean = (xs) => xs.reduce((a, b) => a + b, 0) / xs.length;
const variance = (xs, ddof) => {
  const m = mean(xs);
  return xs.reduce((a, b) => a + (b - m) ** 2, 0) / (xs.length - ddof);
};

function rhatPlain(chains) {
  const n = chains[0].length;
  const within = mean(chains.map((c) => variance(c, 1)));
  const between = n * variance(chains.map(mean), 1);
  return Math.sqrt((((n - 1) / n) * within + between / n) / within);
}

export function rhat(chains) {
  const halves = split(chains);
  const middle = quantile(Float64Array.from(halves.flatMap((c) => Array.from(c))).sort(), 0.5);
  return Math.max(rhatPlain(rankNormalized(halves)), rhatPlain(rankNormalized(halves.map((c) => c.map((v) => Math.abs(v - middle))))));
}

export function essBulk(chains) {
  const z = rankNormalized(split(chains));
  const m = z.length;
  const n = z[0].length;
  const centred = z.map((c) => {
    const at = mean(c);
    return c.map((v) => v - at);
  });
  // The mean over the chains of the biased autocovariance, computed only at the lags read.
  const acov = (lag) => {
    let total = 0;
    for (const d of centred) for (let i = 0; i < n - lag; i++) total += d[i] * d[i + lag];
    return total / n / m;
  };
  const first = acov(0);
  const meanVar = (first * n) / (n - 1);
  const varPlus = first + variance(z.map(mean), 1);
  const correlation = (lag) => 1 - (meanVar - acov(lag)) / varPlus;
  const rho = new Float64Array(n);
  let even = 1;
  let odd = correlation(1);
  rho[0] = even;
  rho[1] = odd;
  let t = 1;
  while (t < n - 3 && even + odd > 0) {
    even = correlation(t + 1);
    odd = correlation(t + 2);
    if (even + odd >= 0) {
      rho[t + 1] = even;
      rho[t + 2] = odd;
    }
    t += 2;
  }
  const last = t - 2;
  if (even > 0) rho[last + 1] = even;
  for (t = 1; t <= last - 2; t += 2) {
    if (rho[t + 1] + rho[t + 2] > rho[t - 1] + rho[t]) rho[t + 1] = rho[t + 2] = 0.5 * (rho[t - 1] + rho[t]);
  }
  const total = m * n;
  const tau = -1 + 2 * sum(rho.subarray(0, last + 1)) + rho[last + 1];
  return total / Math.max(tau, 1 / Math.log10(total));
}

// Throws unless both agree with bench/golden/diagnostics.json to 1e-8.
export function checkDiagnostics() {
  for (const [name, c] of Object.entries(readGolden("diagnostics.json").cases)) {
    const chains = c.chains.map((x) => Float64Array.from(x));
    const off = Math.max(Math.abs(rhat(chains) / c.rhat - 1), Math.abs(essBulk(chains) / c.ess_bulk - 1));
    if (!(off <= 1e-8)) throw new Error(`diagnostics.mjs: ${name} is ${off} from the golden`);
  }
}
