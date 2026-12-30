///|
/// The label of a channel in one geo, from its label in the run and the summary of what its `activity`
/// there brought over the data (MODEL.md "Results per geo"): never high, and low without an effect.
pub fn geo_label(channel : Level, activity : @post.Summary) -> Level {
  let narrow = activity.q95 > 0.0 && activity.q95 <= INTERVAL_LOW * activity.q05
  lowest([channel, if narrow { Medium } else { Low }])
}
