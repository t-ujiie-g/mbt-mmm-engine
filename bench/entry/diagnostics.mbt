///|
/// `rhat` and `ess_bulk` of `params` parameters, each of `chains` chains of
/// `draws` draws of an AR(1) process of coefficient 0.5 from `seed`. Returns
/// their sum, so that the work is not dropped.
#export_name("bench_diagnostics")
pub fn run_diagnostics(
  params : Int32,
  chains : Int32,
  draws : Int32,
  seed : Int32,
) -> Double {
  let state = Ref(seed.to_uint64())
  ignore(lcg_step(state))
  let uniform = () => (lcg_step(state) >> 11).to_double() / 9007199254740992.0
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

///|
/// Advances a linear congruential sequence (Knuth's MMIX constants) and
/// returns its new state.
fn lcg_step(state : Ref[UInt64]) -> UInt64 {
  state.val = state.val * 6364136223846793005UL + 1442695040888963407UL
  state.val
}
