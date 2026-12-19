///|
/// One run of the sampler on the built model: its settings, the chain that is
/// being advanced and the draws of every chain. A model of spend alone keeps
/// them in the scale posterior.json summarises (`log_roi`, `alpha`, `ec`, `b`,
/// `sigma`); a model built from a description of its channels keeps the
/// coordinates the sampler draws, which posterior_channels.json summarises.
priv struct SamplerRun {
  settings : @sampler.Settings
  n_draws : Int32
  mode : FixedArray[Double]
  theta : FixedArray[Double]
  /// draws[parameter][chain][draw]
  draws : Array[Array[FixedArray[Double]]]
  divergent : FixedArray[Int32]
  gradients : FixedArray[Int32]
  warmup_gradients : FixedArray[Int32]
  steps : FixedArray[Double]
  mut chain : @sampler.Chain?
  mut chain_index : Int32
  mut done : Int32
}

///|
let sampler_run : Ref[SamplerRun?] = Ref(None)

///|
/// Prepares a run under the default settings of the engine (MODEL.md
/// "Sampler"). Returns the number of parameters, or -1 without a model.
#export_name("bench_sampler_prepare_default")
pub fn sampler_prepare_default() -> Int32 {
  let settings = @sampler.Settings::default()
  sampler_prepare(
    @sampler.SAMPLER_CHAINS,
    settings.warmup,
    @sampler.SAMPLER_DRAWS,
    settings.target_accept,
    match settings.scale_from {
      Draws => 0
      DrawsAndGradients => 1
    },
  )
}

///|
/// The chains of the prepared run.
#export_name("bench_sampler_chains")
pub fn sampler_chains() -> Int32 {
  guard sampler_run.val is Some(run) else { return -1 }
  run.divergent.length()
}

///|
/// The draws a chain of the prepared run keeps.
#export_name("bench_sampler_draws")
pub fn sampler_draws() -> Int32 {
  guard sampler_run.val is Some(run) else { return -1 }
  run.n_draws
}

///|
/// Prepares a run of `chains` chains of `warmup` + `draws` transitions on the
/// built model, started from its quick estimate. `scale_from` is 0 for the
/// draws and 1 for the draws and the gradients. Returns the number of
/// parameters, or -1 without a model.
#export_name("bench_sampler_prepare")
pub fn sampler_prepare(
  chains : Int32,
  warmup : Int32,
  draws : Int32,
  target_accept : Double,
  scale_from : Int32,
) -> Int32 {
  guard prepared.val is Some(p) else { return -1 }
  let n = p.data.n_params()
  sampler_run.val = Some({
    settings: {
      ..@sampler.Settings::default(),
      warmup,
      target_accept,
      scale_from: if scale_from == 0 {
        Draws
      } else {
        DrawsAndGradients
      },
    },
    n_draws: draws,
    mode: @model.quick_estimate(p.data).theta,
    theta: FixedArray::make(n, 0.0),
    draws: Array::makei(n, _ => {
      Array::makei(chains, _ => FixedArray::make(draws, 0.0))
    }),
    divergent: FixedArray::make(chains, 0),
    gradients: FixedArray::make(chains, 0),
    warmup_gradients: FixedArray::make(chains, 0),
    steps: FixedArray::make(chains, 0.0),
    chain: None,
    chain_index: 0,
    done: 0,
  })
  n
}

///|
/// Starts chain `chain` of the prepared run with `seed`, a whole number below
/// 2^53. The time of this call is the chain's search for its first step size.
#export_name("bench_sampler_start")
pub fn sampler_start(seed : Double, chain : Int32) -> Unit {
  guard prepared.val is Some(p) else { return }
  guard sampler_run.val is Some(run) else { return }
  run.chain = Some(
    @sampler.Chain::new(
      p.data,
      run.mode,
      seed.to_uint64(),
      chain,
      settings=run.settings,
    ),
  ) catch {
    _ => None
  }
  run.chain_index = chain
  run.done = 0
  run.divergent[chain] = 0
  run.gradients[chain] = 0
  run.warmup_gradients[chain] = 0
}

///|
/// Advances the started chain by up to `transitions` transitions and stores
/// its draws. Returns how many transitions the chain still has to make.
#export_name("bench_sampler_advance")
pub fn sampler_advance(transitions : Int32) -> Int32 {
  guard prepared.val is Some(p) else { return -1 }
  guard sampler_run.val is Some(run) else { return -1 }
  guard run.chain is Some(chain) else { return -1 }
  let c = p.data.n_channels()
  let k = p.data.n_base()
  let n = p.data.n_params()
  let index = run.chain_index
  let total = run.settings.warmup + run.n_draws
  for _ in 0..<transitions {
    if run.done >= total {
      break
    }
    chain.transition()
    let stats = chain.stats()
    run.gradients[index] += stats.n_steps
    if stats.warmup {
      run.warmup_gradients[index] += stats.n_steps
    } else {
      let d = run.done - run.settings.warmup
      if stats.diverging {
        run.divergent[index] += 1
      }
      chain.write_position(run.theta)
      if p.described {
        for i in 0..<n {
          run.draws[i][index][d] = run.theta[i]
        }
        run.done += 1
        continue
      }
      let params = @model.constrain(run.theta, p.data) catch { _ => break }
      for i in 0..<c {
        run.draws[i][index][d] = run.theta[i]
        run.draws[c + i][index][d] = params.alpha[i]
        run.draws[2 * c + i][index][d] = params.ec[i]
      }
      for i in 0..<k {
        run.draws[3 * c + i][index][d] = params.b[i]
      }
      run.draws[n - 1][index][d] = params.sigma
    }
    run.done += 1
  }
  run.steps[index] = chain.step()
  total - run.done
}

///|
/// The gradients chain `chain` took, warm-up included.
#export_name("bench_sampler_gradients")
pub fn sampler_gradients(chain : Int32) -> Int32 {
  guard sampler_run.val is Some(run) else { return -1 }
  run.gradients[chain]
}

///|
/// The gradients chain `chain` took during its warm-up.
#export_name("bench_sampler_warmup_gradients")
pub fn sampler_warmup_gradients(chain : Int32) -> Int32 {
  guard sampler_run.val is Some(run) else { return -1 }
  run.warmup_gradients[chain]
}

///|
/// The divergent transitions of chain `chain` after its warm-up.
#export_name("bench_sampler_divergent")
pub fn sampler_divergent(chain : Int32) -> Int32 {
  guard sampler_run.val is Some(run) else { return -1 }
  run.divergent[chain]
}

///|
/// The step size chain `chain` ended with, its jitter included.
#export_name("bench_sampler_step")
pub fn sampler_step(chain : Int32) -> Double {
  guard sampler_run.val is Some(run) else { return @double.not_a_number }
  run.steps[chain]
}

///|
/// One stored draw of one parameter.
#export_name("bench_sampler_draw")
pub fn sampler_draw(parameter : Int32, chain : Int32, draw : Int32) -> Double {
  guard sampler_run.val is Some(run) else { return @double.not_a_number }
  run.draws[parameter][chain][draw]
}

///|
/// `rhat` of one parameter over the stored chains.
#export_name("bench_sampler_rhat")
pub fn sampler_rhat(parameter : Int32) -> Double {
  guard sampler_run.val is Some(run) else { return @double.not_a_number }
  @diagnostics.rhat(run.draws[parameter])
}

///|
/// `ess_bulk` of one parameter over the stored chains.
#export_name("bench_sampler_ess")
pub fn sampler_ess(parameter : Int32) -> Double {
  guard sampler_run.val is Some(run) else { return @double.not_a_number }
  @diagnostics.ess_bulk(run.draws[parameter])
}
