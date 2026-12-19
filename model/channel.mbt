///|
/// What the shape of a channel over time is computed from (MODEL.md
/// "Channels"): one series, or reach with its average frequency.
pub(all) enum Variable {
  Media
  ReachFrequency
}

///|
/// The parameter that sets a channel's total contribution: an ROI on its
/// spend, or a share of the KPI total.
pub(all) enum Effect {
  Roi
  Share
}

///|
/// One channel of a model: its variable, its effect and its priors.
pub(all) struct Channel {
  variable : Variable
  effect : Effect
  priors : Priors
}

///|
/// A channel, by default one series with an ROI under the default priors of
/// its variable.
pub fn Channel::new(
  variable~ : Variable = Media,
  effect~ : Effect = Roi,
  priors? : Priors,
) -> Channel {
  let priors = match priors {
    Some(given) => given
    None => Priors::default(variable~)
  }
  { variable, effect, priors, }
}

///|
/// A description of the channels that cannot be modelled (MODEL.md "Input
/// errors"): it does not have one entry and one series per channel, a
/// reach-and-frequency channel lacks its frequency, or a channel without
/// spend has an ROI, or a prior parameter is out of range (`Priors::usable`).
pub suberror ChannelError {
  ChannelCount(expected~ : Int32, got~ : Int32)
  MissingFrequency(channel~ : Int32)
  RoiWithoutSpend(channel~ : Int32)
  PriorOutOfRange(channel~ : Int32)
}
