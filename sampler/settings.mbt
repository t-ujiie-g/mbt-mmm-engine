///|
/// The number of chains of a run. This and the constants below are the
/// settings of the sampler (MODEL.md "Sampler").
pub const SAMPLER_CHAINS : Int32 = 4

///|
/// The warm-up transitions of a chain.
pub const SAMPLER_WARMUP : Int32 = 1000

///|
/// The draws a chain keeps after its warm-up.
pub const SAMPLER_DRAWS : Int32 = 2000

///|
/// The acceptance rate the step size is adapted to.
pub const SAMPLER_TARGET_ACCEPT : Double = 0.99

///|
/// The most doublings of one trajectory.
pub const SAMPLER_MAX_DEPTH : Int32 = 10

///|
/// The largest maximum depth a chain accepts: a chain allocates its states
/// per level of depth, and a trajectory of 2^20 steps is already far beyond
/// any use.
pub const MAX_DEPTH_LIMIT : Int32 = 20

///|
/// A step diverges when the energy rises by more than this from the start of
/// the trajectory.
pub const SAMPLER_MAX_ENERGY_ERROR : Double = 1000.0

///|
/// A chain starts at the mode moved by a uniform number in [-this, this) in
/// every unconstrained coordinate.
pub const SAMPLER_START_JITTER : Double = 1.0

///|
/// The step size the search for the first one starts from.
pub const STEP_INITIAL : Double = 0.1

///|
/// The step of a transition is the adapted one times a uniform number in
/// [1 - this, 1 + this).
pub const STEP_JITTER : Double = 0.1

///|
/// The largest step size the adaptation proposes: pi.
pub const STEP_MAX : Double = 3.141592653589793

///|
/// The most doublings or halvings of the search for the first step size.
pub const STEP_SEARCH_ITERATIONS : Int32 = 100

///|
/// The search for the first step size stops doubling above this.
pub const STEP_SEARCH_MAX : Double = 1.0e5

///|
/// The search for the first step size stops halving below this.
pub const STEP_SEARCH_MIN : Double = 1.0e-10

///|
/// The exponent of the weight of the newest step size in the dual average.
pub const DUAL_AVERAGE_K : Double = 0.75

///|
/// How many transitions the dual average counts before the first.
pub const DUAL_AVERAGE_T0 : Double = 10.0

///|
/// How strongly the dual average answers the acceptance rate.
pub const DUAL_AVERAGE_GAMMA : Double = 0.05

///|
/// The share of the warm-up in which the scale estimate is replaced every
/// `WINDOW_EARLY` draws.
pub const WARMUP_EARLY_SHARE : Double = 0.3

///|
/// The share of the warm-up, at its end, in which only the step size adapts.
pub const WARMUP_STEP_SHARE : Double = 0.15

///|
/// The draws between two replacements of the scale estimate early on.
pub const WINDOW_EARLY : Int32 = 10

///|
/// The draws of the first window after the early part.
pub const WINDOW_FIRST : Int32 = 80

///|
/// Each window is this many times the last.
pub const WINDOW_GROWTH : Double = 1.5

///|
/// The scale is estimated from at least this many draws.
pub const SCALE_MIN_SAMPLES : Int32 = 3

///|
/// The smallest `scale^2`, and the smallest `|gradient|` the first scale is
/// taken from.
pub const SCALE_LOWER : Double = 1.0e-20

///|
/// The largest `scale^2`, and the largest `|gradient|` the first scale is
/// taken from.
pub const SCALE_UPPER : Double = 1.0e20

///|
/// The draw of a transition that diverged counts for the scale only when it
/// lies more than this many steps from the start of its trajectory.
pub const SCALE_MIN_STEPS_DIVERGED : Int32 = 4

///|
/// `exp` is taken as infinite from this argument on, just below where a
/// double overflows.
pub const EXP_LIMIT : Double = 709.0

///|
/// What the scale of each parameter is estimated from during warm-up.
/// `Draws`: the squares of the draws. `DrawsAndGradients`: the squares of the
/// draws over those of the gradients, the default of nuts-rs.
pub(all) enum ScaleFrom {
  Draws
  DrawsAndGradients
}

///|
/// What a chain can be told (MODEL.md "Sampler"): the warm-up transitions
/// (not negative), the acceptance rate the step size is adapted to (between 0
/// and 1), the most doublings of one trajectory (from 1 to `MAX_DEPTH_LIMIT`)
/// and what the scale is estimated from.
pub(all) struct Settings {
  warmup : Int32
  target_accept : Double
  max_depth : Int32
  scale_from : ScaleFrom
}

///|
/// The settings of MODEL.md.
pub fn Settings::default() -> Settings {
  {
    warmup: SAMPLER_WARMUP,
    target_accept: SAMPLER_TARGET_ACCEPT,
    max_depth: SAMPLER_MAX_DEPTH,
    scale_from: Draws,
  }
}
