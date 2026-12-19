///|
/// `rhat` and `ess_bulk` of `params` parameters, each of `chains` chains of
/// `draws` draws from an AR(1) process with coefficient 0.5 (a deterministic
/// generator from `seed`): the diagnostics a summary computes, timed by the
/// host. Returns the sum of the values, so that the work is not dropped.
#export_name("bench_diagnostics")
pub fn run_diagnostics(
  params : Int32,
  chains : Int32,
  draws : Int32,
  seed : Int32,
) -> Double {
  let mut state = seed.to_uint64() * 6364136223846793005UL +
    1442695040888963407UL
  let uniform = () => {
    state = state * 6364136223846793005UL + 1442695040888963407UL
    (state >> 11).to_double() / 9007199254740992.0
  }
  let mut total = 0.0
  for _ in 0..<params {
    let series = Array::makei(chains, _ => {
      let x = FixedArray::make(draws, 0.0)
      let mut previous = 0.0
      for d in 0..<draws {
        previous = 0.5 * previous + uniform() - 0.5
        x[d] = previous
      }
      x
    })
    total += @diagnostics.rhat(series) + @diagnostics.ess_bulk(series)
  }
  total
}
