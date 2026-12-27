// The runs of a full funnel (MODEL.md "Full funnel"): the mediators' models kept beside the outcome
// model, and what the exports after a run read of all of them.

///|
/// A model with the draws of its chains (chain x draw x parameter) and their divergent transitions.
priv struct Sampled {
  built : Built
  chains : Array[Array[FixedArray[Double]]]
  divergent : Int32
}

///|
/// The model built last with the chains pooled, if there are any.
fn sampled() -> Sampled? {
  guard built.val is Some(built) && pooled.length() > 0 else { return None }
  Some({ built, chains: pooled.copy(), divergent: pooled_divergent.val, })
}

///|
/// The draws of every chain, one after another.
fn Sampled::draws(self : Sampled) -> Array[FixedArray[Double]] {
  self.chains.flatten()
}

///|
/// A mediator's run, and the outcome model's channel that each of its channels is.
priv struct KeptMediator {
  run : Sampled
  moved_by : Array[Int32]
}

///|
/// The mediators `mmm_keep_mediator` kept, in the order of the outcome model's last channels.
let kept : Array[KeptMediator] = []

///|
/// Keeps the model built last and its pooled chains as the next mediator of the outcome model to
/// come; the input is the channel of the outcome model that each of its channels is. Returns the
/// number of mediators kept, or `ERROR_INPUT`.
#export_name("mmm_keep_mediator")
pub fn keep_mediator() -> Int32 {
  guard sampled() is Some(run) else { return ERROR_INPUT }
  let values = @wasmio.input_f64s()
  guard values.length() == run.built.media.length() &&
    whole_ints(values, 0, values.length()) is Some(moved_by) &&
    moved_by.iter().all(i => i >= 0) else {
    return ERROR_INPUT
  }
  forget_dataset()
  kept.push({ run, moved_by, })
  kept.length()
}

///|
/// What the exports after a run read: the outcome model's run and its `draws`, the kept `mediators`
/// as `@post` takes them, and the number of channels of advertising, without the mediators.
priv struct Analysis {
  run : Sampled
  b : Built
  draws : Array[FixedArray[Double]]
  mediators : Array[@post.Mediator]
  n_channels : Int32
}

///|
/// The analysis of the chains pooled last, or `None` without any or with more mediators kept than
/// the model has channels.
fn analysis() -> Analysis? {
  guard sampled() is Some(run) else { return None }
  let n_channels = run.built.media.length() - kept.length()
  guard n_channels >= 0 else { return None }
  let mediators = kept.map(m => @post.Mediator::{
    model: m.run.built.model,
    draws: m.run.draws(),
    moved_by: m.moved_by,
  })
  Some({ run, b: run.built, draws: run.draws(), mediators, n_channels, })
}
