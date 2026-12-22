// The statistics the measurements summarise their runs with.

export const sum = (xs) => xs.reduce((a, b) => a + b, 0);

export const round1 = (x) => Math.round(x * 10) / 10;

export const round3 = (x) => Math.round(1000 * x) / 1000;

// `x` to five significant digits.
export const short = (x) => Number(x.toPrecision(5));

// `part / whole` to three decimals, null of nothing.
export const share = (part, whole) => (whole === 0 ? null : Math.round((1000 * part) / whole) / 1000);

// NumPy's default quantile: linear interpolation at position q (n - 1) of the sorted values.
export function quantile(sorted, q) {
  const at = q * (sorted.length - 1);
  const lo = Math.floor(at);
  const hi = Math.min(lo + 1, sorted.length - 1);
  return sorted[lo] + (at - lo) * (sorted[hi] - sorted[lo]);
}

export const median = (values) => quantile([...values].sort((a, b) => a - b), 0.5);

// The value at rank floor(q n) of the sorted values, without interpolation.
export const nearestRank = (sorted, q) => sorted[Math.min(sorted.length - 1, Math.floor(q * sorted.length))];

// The median of `values` and their 90% point, by nearestRank, to three decimals.
export function medianAndQ90(values) {
  const sorted = [...values].sort((a, b) => a - b);
  return { median: round3(nearestRank(sorted, 0.5)), q90: round3(nearestRank(sorted, 0.9)) };
}
