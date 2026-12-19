///|
/// The draws of a chain, or 0 when there is no chain or the chains differ in
/// length, which the diagnostics answer with NaN.
fn n_draws(chains : Array[FixedArray[Double]]) -> Int32 {
  if chains.is_empty() {
    return 0
  }
  let n = chains[0].length()
  for chain in chains {
    if chain.length() != n {
      return 0
    }
  }
  n
}

///|
/// Each chain cut into its first and last half: the first halves of every
/// chain, then the last halves. The middle draw of an odd count is dropped.
fn split(chains : Array[FixedArray[Double]]) -> Array[FixedArray[Double]] {
  let n = n_draws(chains)
  let half = n / 2
  let out = []
  for chain in chains {
    out.push(FixedArray::makei(half, i => chain[i]))
  }
  for chain in chains {
    out.push(FixedArray::makei(half, i => chain[n - half + i]))
  }
  out
}

///|
fn flatten(chains : Array[FixedArray[Double]]) -> FixedArray[Double] {
  let n = n_draws(chains)
  FixedArray::makei(chains.length() * n, k => chains[k / n][k % n])
}

///|
/// The indices of `flat` in increasing order of value, as a stable sort gives
/// them: equal values keep their order and NaN comes last.
fn sorted_order(flat : FixedArray[Double]) -> Array[Int32] {
  let order = Array::makei(flat.length(), k => k)
  order.sort_by((a, b) => {
    let x = flat[a]
    let y = flat[b]
    if x < y {
      -1
    } else if x > y {
      1
    } else if x == y || x.is_nan() == y.is_nan() {
      a.compare(b)
    } else if x.is_nan() {
      1
    } else {
      -1
    }
  })
  order
}

///|
/// Every draw replaced by the normal score of its rank over all chains; ties
/// share their average rank (MODEL.md "Diagnostics").
fn rank_normalize(
  chains : Array[FixedArray[Double]],
) -> Array[FixedArray[Double]] {
  let n = n_draws(chains)
  let flat = flatten(chains)
  let size = flat.length()
  let order = sorted_order(flat)
  let z = FixedArray::make(size, 0.0)
  let mut i = 0
  while i < size {
    let mut j = i
    while j + 1 < size && flat[order[j + 1]] == flat[order[i]] {
      j += 1
    }
    let rank = 0.5 * (i + j).to_double() + 1.0
    let score = @num.norm_ppf((rank - 0.375) / (size.to_double() + 0.25))
    for k in i..<(j + 1) {
      z[order[k]] = score
    }
    i = j + 1
  }
  Array::makei(chains.length(), c => FixedArray::makei(n, d => z[c * n + d]))
}

///|
/// The variance with `n - 1` in the denominator.
fn sample_variance(xs : FixedArray[Double]) -> Double {
  let center = @num.mean(xs)
  let mut total = 0.0
  for x in xs {
    total += (x - center) * (x - center)
  }
  total / (xs.length().to_double() - 1.0)
}

///|
fn chain_means(chains : Array[FixedArray[Double]]) -> FixedArray[Double] {
  FixedArray::makei(chains.length(), c => @num.mean(chains[c]))
}

///|
fn rhat_plain(chains : Array[FixedArray[Double]]) -> Double {
  let n = n_draws(chains).to_double()
  let variances = FixedArray::makei(chains.length(), c => {
    sample_variance(chains[c])
  })
  let within = @num.mean(variances)
  let between = n * sample_variance(chain_means(chains))
  (((n - 1.0) / n * within + between / n) / within).sqrt()
}

///|
/// Rank-normalised split R-hat of one parameter, the larger of the bulk and the
/// folded (tail) value (MODEL.md "Diagnostics"). `chains` holds one array of
/// draws per chain, all of the same length.
///
/// NaN when there is nothing to compare: no chain, fewer than 4 draws a chain,
/// chains of different lengths, or every draw equal.
pub fn rhat(chains : Array[FixedArray[Double]]) -> Double {
  if n_draws(chains) < 4 {
    return @double.not_a_number
  }
  let halves = split(chains)
  let center = @num.median(flatten(halves))
  let folded = halves.map(chain => {
    FixedArray::makei(chain.length(), i => (chain[i] - center).abs())
  })
  let bulk = rhat_plain(rank_normalize(halves))
  let tail = rhat_plain(rank_normalize(folded))
  if tail > bulk {
    tail
  } else {
    bulk
  }
}

///|
/// Biased autocovariance of one chain at lags `0..n-1`: sums divided by `n`.
fn autocovariance(x : FixedArray[Double]) -> FixedArray[Double] {
  let n = x.length()
  let center = @num.mean(x)
  let d = FixedArray::makei(n, i => x[i] - center)
  FixedArray::makei(n, lag => {
    let mut total = 0.0
    for i in 0..<(n - lag) {
      total += d[i] * d[i + lag]
    }
    total / n.to_double()
  })
}

///|
/// The effective sample size with Geyer's initial monotone sequence on the
/// autocorrelations, as Stan and ArviZ compute it (Vehtari et al. 2021). Needs
/// at least 2 draws a chain.
fn ess(chains : Array[FixedArray[Double]]) -> Double {
  let m = chains.length()
  let n = n_draws(chains)
  let acov = FixedArray::make(n, 0.0)
  for chain in chains {
    let one = autocovariance(chain)
    for lag in 0..<n {
      acov[lag] += one[lag]
    }
  }
  for lag in 0..<n {
    acov[lag] /= m.to_double()
  }
  let mean_var = acov[0] * n.to_double() / (n.to_double() - 1.0)
  let mut var_plus = acov[0]
  if m > 1 {
    var_plus += sample_variance(chain_means(chains))
  }
  let rho = FixedArray::make(n, 0.0)
  let mut rho_even = 1.0
  rho[0] = rho_even
  let mut rho_odd = 1.0 - (mean_var - acov[1]) / var_plus
  rho[1] = rho_odd
  let mut t = 1
  while t < n - 3 && rho_even + rho_odd > 0.0 {
    rho_even = 1.0 - (mean_var - acov[t + 1]) / var_plus
    rho_odd = 1.0 - (mean_var - acov[t + 2]) / var_plus
    if rho_even + rho_odd >= 0.0 {
      rho[t + 1] = rho_even
      rho[t + 2] = rho_odd
    }
    t += 2
  }
  let max_t = t - 2
  if rho_even > 0.0 {
    rho[max_t + 1] = rho_even
  }
  t = 1
  while t <= max_t - 2 {
    if rho[t + 1] + rho[t + 2] > rho[t - 1] + rho[t] {
      rho[t + 1] = 0.5 * (rho[t - 1] + rho[t])
      rho[t + 2] = rho[t + 1]
    }
    t += 2
  }
  let total = (m * n).to_double()
  let mut head = 0.0
  for i in 0..<(max_t + 1) {
    head += rho[i]
  }
  let tau = -1.0 + 2.0 * head + rho[max_t + 1]
  let floor = 1.0 / @num.log10(total)
  total / (if floor > tau { floor } else { tau })
}

///|
/// Bulk effective sample size of one parameter: that of the rank-normalised
/// split chains (MODEL.md "Diagnostics"). `chains` holds one array of draws per
/// chain, all of the same length.
///
/// NaN with no chain, fewer than 4 draws a chain or chains of different
/// lengths. It is at most `n log10(n)` for `n` draws in all, which is also what chains of equal draws
/// give: their autocorrelation is undefined, and `rhat` is what reports them.
pub fn ess_bulk(chains : Array[FixedArray[Double]]) -> Double {
  if n_draws(chains) < 4 {
    return @double.not_a_number
  }
  ess(rank_normalize(split(chains)))
}
