///|
/// The quick estimate of the built model, from which every chain starts.
let mode : Ref[FixedArray[Double]?] = Ref(None)

///|
/// The chain this instance runs: its sampler, the transitions it has made of
/// `warmup + draws`, its draws (draw x parameter) and divergent transitions
/// after the warm-up.
priv struct Run {
  chain : @sampler.Chain
  warmup : Int32
  draws : FixedArray[FixedArray[Double]]
  mut done : Int32
  mut divergent : Int32
}

///|
let run : Ref[Run?] = Ref(None)

///|
/// Forgets the quick estimate, the chain and the draws given to `summarise`.
fn forget_runs() -> Unit {
  mode.val = None
  run.val = None
  pooled.clear()
  pooled_divergent.val = 0
  pooled_labels.clear()
}

///|
/// Finds the quick estimate of the built model (MODEL.md "Quick estimate")
/// and writes it, one f64 per parameter. Returns their number, or a negative
/// `ERROR_*` without a model.
#export_name("mmm_quick")
pub fn quick() -> Int32 {
  guard inputs.data is Some(data) else { return ERROR_INPUT }
  let found = @model.quick_estimate(data).theta
  mode.val = Some(found)
  written(found)
}

///|
/// Starts chain `chain` of the run of seed `seed_high * 2^32 + seed_low` from
/// the quick estimate: `warmup` transitions of adaptation, then `draws` kept,
/// at the target acceptance `target_accept` (MODEL.md "Sampler"). Returns 0,
/// or `ERROR_INPUT`.
#export_name("mmm_chain_start")
pub fn chain_start(
  seed_high : Int32,
  seed_low : Int32,
  chain : Int32,
  warmup : Int32,
  draws : Int32,
  target_accept : Double,
) -> Int32 {
  guard inputs.data is Some(data) &&
    chain >= 0 &&
    warmup >= 0 &&
    draws >= 1 &&
    target_accept > 0.0 &&
    target_accept < 1.0 else {
    return ERROR_INPUT
  }
  let start = match mode.val {
    Some(theta) => theta
    None => {
      let theta = @model.quick_estimate(data).theta
      mode.val = Some(theta)
      theta
    }
  }
  let seed = (seed_high.reinterpret_as_uint().to_uint64() << 32) |
    seed_low.reinterpret_as_uint().to_uint64()
  let settings = { ..@sampler.Settings::default(), warmup, target_accept, }
  let sampler = @sampler.Chain::new(data, start, seed, chain, settings~) catch {
    _ => return ERROR_INPUT
  }
  let n = data.n_params()
  // The draws must fit the output that `mmm_chain_draws` writes them to.
  guard draws.to_int64() * n.to_int64() <=
    (@wasmio.MAX_OUTPUT_BYTES / 8).to_int64() else {
    return ERROR_INPUT
  }
  run.val = Some({
    chain: sampler,
    warmup,
    draws: FixedArray::makei(draws, _ => FixedArray::make(n, 0.0)),
    done: 0,
    divergent: 0,
  })
  0
}

///|
/// Makes up to `transitions` more transitions of the started chain. Returns
/// how many of all its transitions remain, or `ERROR_INPUT` without a chain.
/// The host calls it in small steps so that it can report progress and stop.
#export_name("mmm_chain_advance")
pub fn chain_advance(transitions : Int32) -> Int32 {
  guard run.val is Some(r) else { return ERROR_INPUT }
  let total = r.warmup + r.draws.length()
  for _ in 0..<transitions {
    guard r.done < total else { break }
    r.chain.transition()
    if r.done >= r.warmup {
      let d = r.done - r.warmup
      r.chain.write_position(r.draws[d])
      if r.chain.stats().diverging {
        r.divergent += 1
      }
    }
    r.done += 1
  }
  total - r.done
}

///|
/// The divergent transitions of the started chain after its warm-up, or
/// `ERROR_INPUT` without a chain.
#export_name("mmm_chain_divergent")
pub fn chain_divergent() -> Int32 {
  guard run.val is Some(r) else { return ERROR_INPUT }
  r.divergent
}

///|
/// The step size the started chain has adapted, or NaN without a chain.
#export_name("mmm_chain_step")
pub fn chain_step() -> Double {
  guard run.val is Some(r) else { return @double.not_a_number }
  r.chain.step()
}

///|
/// Writes the draws of the finished chain, draw by draw, each its parameters
/// unconstrained. Returns the number of f64s, or a negative `ERROR_*` when no
/// chain has finished.
#export_name("mmm_chain_draws")
pub fn chain_draws() -> Int32 {
  guard run.val is Some(r) && r.done == r.warmup + r.draws.length() else {
    return ERROR_INPUT
  }
  let n = r.draws.length()
  let p = r.draws[0].length()
  written(FixedArray::makei(n * p, k => r.draws[k / p][k % p]))
}

///|
/// Writes `values` as the output: their number, or `ERROR_OUTPUT`.
fn written(values : FixedArray[Double]) -> Int32 {
  let n = @wasmio.write_f64s(values)
  if n < 0 {
    ERROR_OUTPUT
  } else {
    n
  }
}
