///|
#derive(FromJson)
priv struct GoldenSettings {
  seed : Int32
  chain : Int32
  warmup : Int32
  draws : Int32
  target_accept : Double
  max_depth : Int32
}

///|
#derive(FromJson)
priv struct GoldenTransition {
  theta : Array[Double]
  logp : Double
  energy : Double
  index : Int32
  depth : Int32
  n_steps : Int32
  diverging : Bool
  max_depth_reached : Bool
  accept : Double
  accept_sym : Double
  step : Double
  warmup : Bool
}

///|
#derive(FromJson)
priv struct GoldenTrace {
  dataset : String
  scale_from : String
  mode : FixedArray[Double]
  initial_scale : Array[Double]
  initial_step : Double
  transitions : Array[GoldenTransition]
  final_scale : Array[Double]
}

///|
#derive(FromJson)
priv struct SamplerGolden {
  settings : GoldenSettings
  traces : Array[GoldenTrace]
}

///|
/// The model of a dataset under its default settings.
fn model_data(name : String) -> @model.ModelData raise {
  let text = match name {
    "weekly_3ch" => @testdata.weekly_3ch_fixture
    "weekly_short" => @testdata.weekly_short_fixture
    _ => fail("no dataset " + name)
  }
  @testdata.Dataset::parse(text).fixture_model()
}

///|
/// How many transitions of every trace are compared; the trace of weekly_3ch is
/// compared whole. A trace amplifies the last bits (COMMANDS.md "Goldens").
const COMPARED : Int32 = 25

///|
/// Equal within 1e-8, relative to the larger of 1 and the expected value.
fn close(got : Double, want : Double) -> Bool {
  (got - want).abs() <=
  1.0e-8 * (if want.abs() > 1.0 { want.abs() } else { 1.0 })
}

///|
fn all_close(got : FixedArray[Double], want : Array[Double]) -> Bool {
  guard got.length() == want.length() else { return false }
  for i, value in want {
    guard close(got[i], value) else { return false }
  }
  true
}

///|
test "a chain follows the traces of sampler.json: counts and flags identical, numbers within 1e-8" {
  let golden : SamplerGolden = @json.from_json(
    @json.parse(@testdata.sampler_golden),
  )
  assert_eq(golden.settings.max_depth, @sampler.SAMPLER_MAX_DEPTH)
  assert_eq(golden.traces.length(), 3)
  for trace in golden.traces {
    let data = model_data(trace.dataset)
    let scale_from : @sampler.ScaleFrom = match trace.scale_from {
      "draws" => Draws
      "draws_and_gradients" => DrawsAndGradients
      other => fail("no scale estimate " + other)
    }
    let chain = @sampler.Chain::new(
      National(data),
      trace.mode,
      golden.settings.seed.to_uint64(),
      golden.settings.chain,
      settings={
        ..@sampler.Settings::default(),
        warmup: golden.settings.warmup,
        target_accept: golden.settings.target_accept,
        scale_from,
      },
    )
    let n = chain.n_params()
    assert_eq(n, data.n_params())
    let x = FixedArray::make(n, 0.0)
    chain.write_scale(x)
    assert_true(all_close(x, trace.initial_scale))
    assert_true(close(chain.step(), trace.initial_step))
    let whole = trace.dataset == "weekly_3ch"
    assert_eq(
      trace.transitions.length(),
      golden.settings.warmup + golden.settings.draws,
    )
    let compared = if whole { trace.transitions.length() } else { COMPARED }
    for i in 0..<compared {
      let want = trace.transitions[i]
      chain.transition()
      let got = chain.stats()
      assert_eq(got.index, want.index)
      assert_eq(got.depth, want.depth)
      assert_eq(got.n_steps, want.n_steps)
      assert_eq(got.diverging, want.diverging)
      assert_eq(got.max_depth_reached, want.max_depth_reached)
      assert_eq(got.warmup, want.warmup)
      assert_true(close(got.logp, want.logp))
      assert_true(close(got.energy, want.energy))
      assert_true(close(got.accept, want.accept))
      assert_true(close(got.accept_sym, want.accept_sym))
      assert_true(close(got.step, want.step))
      chain.write_position(x)
      assert_true(all_close(x, want.theta))
    }
    if whole {
      chain.write_scale(x)
      assert_true(all_close(x, trace.final_scale))
    }
  }
}

///|
test "the same seed and chain give the same draws; another chain or seed does not" {
  let data = model_data("weekly_short")
  let mode = @model.Model::National(data).quick_estimate().theta
  let settings = { ..@sampler.Settings::default(), warmup: 20, }
  let run = (seed : UInt64, chain_index : Int32) => {
    let chain = @sampler.Chain::new(
      National(data),
      mode,
      seed,
      chain_index,
      settings~,
    )
    let x = FixedArray::make(chain.n_params(), 0.0)
    let out = []
    for _ in 0..<30 {
      chain.transition()
      chain.write_position(x)
      for value in x {
        out.push(value)
      }
      out.push(chain.stats().logp)
      out.push(chain.stats().step)
    }
    out
  }
  let first = run(7, 0)
  assert_eq(run(7, 0), first)
  assert_true(run(7, 1) != first)
  assert_true(run(8, 0) != first)
}

///|
test "Chain::new refuses a mode of the wrong length" {
  let data = model_data("weekly_short")
  let short = FixedArray::make(data.n_params() - 1, 0.0)
  let refused = try {
    let _ = @sampler.Chain::new(National(data), short, 1, 0)
    false
  } catch {
    StartLength(expected~, got~) =>
      expected == data.n_params() && got == data.n_params() - 1
  }
  assert_true(refused)
}

///|
test "the default settings are those of MODEL.md" {
  let settings = @sampler.Settings::default()
  assert_eq(settings.warmup, 1000)
  assert_eq(settings.target_accept, 0.99)
  assert_eq(settings.max_depth, 10)
  assert_true(settings.scale_from is Draws)
  assert_eq(@sampler.SAMPLER_CHAINS, 4)
  assert_eq(@sampler.SAMPLER_DRAWS, 2000)
}

///|
test "a chain on a dataset: warm-up flags, finite draws and the step size it reports" {
  let data = model_data("weekly_short")
  let mode = @model.Model::National(data).quick_estimate().theta
  let settings = { ..@sampler.Settings::default(), warmup: 40, }
  let chain = @sampler.Chain::new(National(data), mode, 20261205, 2, settings~)
  let x = FixedArray::make(chain.n_params(), 0.0)
  let grad = FixedArray::make(chain.n_params(), 0.0)
  let work = @model.Workspace::new(data)
  for i in 0..<60 {
    let step = chain.step()
    chain.transition()
    let stats = chain.stats()
    assert_eq(stats.warmup, i < 40)
    assert_eq(stats.step, step)
    assert_true(stats.n_steps >= 1 && stats.n_steps < 1024)
    assert_true(stats.depth <= @sampler.SAMPLER_MAX_DEPTH)
    assert_true(stats.accept >= 0.0 && stats.accept <= 1.0)
    assert_true(stats.accept_sym >= 0.0 && stats.accept_sym <= 1.0)
    chain.write_position(x)
    // The log density a transition reports is that of the draw it returns.
    assert_eq(@model.logp_and_grad(x, data, work, grad), stats.logp)
    assert_true(stats.energy >= -stats.logp)
  }
}

///|
test "a chain on a geo model: draws on its parameters, the log density of each draw" {
  let model = @testdata.GeoDataset::parse(@testdata.geo_small_fixture).model()
  guard model is Geo(data) else { fail("geo_small is a model of several geos") }
  let mode = model.quick_estimate().theta
  let settings = { ..@sampler.Settings::default(), warmup: 10, }
  let chain = @sampler.Chain::new(model, mode, 20261205, 1, settings~)
  let n = chain.n_params()
  assert_eq(n, data.n_params())
  let x = FixedArray::make(n, 0.0)
  let grad = FixedArray::make(n, 0.0)
  let work = @model.GeoWorkspace::new(data)
  for i in 0..<15 {
    chain.transition()
    let stats = chain.stats()
    assert_eq(stats.warmup, i < 10)
    assert_true(stats.depth <= @sampler.SAMPLER_MAX_DEPTH)
    chain.write_position(x)
    assert_eq(@model.geo_logp_and_grad(x, data, work, grad), stats.logp)
  }
  let refused = try {
    let _ = @sampler.Chain::new(model, FixedArray::make(n + 1, 0.0), 1, 0)
    false
  } catch {
    StartLength(expected~, got~) => expected == n && got == n + 1
  }
  assert_true(refused)
}
