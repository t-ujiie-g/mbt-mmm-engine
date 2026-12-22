///|
/// A channel the table keeps: as the project describes it, as prepared on the kept periods, and
/// the projects its rows are read from, one per geo with its name or one of no geo.
priv struct KeptChannel {
  channel : ChannelSpec
  prepared : PreparedChannel
  projects : Array[(String?, Spec)]
}

///|
/// The channels with their media before the kept periods (FORMATS.md "Data preparation", 11) and
/// the first day used of each source it is read from (`_add_history` in `prepare_reference.py`).
/// Each has as many periods of it as the longest, zeros in front.
fn with_history(
  spec : Spec,
  kept : Array[KeptChannel],
  starts : Array[Int32],
  period : Granularity,
) -> (Array[PreparedChannel], Array[(String, Int32)]) raise PrepareError {
  let used : Array[(String, Int32)] = []
  let before = kept.map(one => {
    let groups = variable_sources(spec, one.channel)
    let mut first = joined_coverage(groups[0]).0
    for group in groups {
      let from = joined_coverage(group).0
      if from > first {
        first = from
      }
    }
    let past = period_starts(first, starts[0], period)
    if past.length() > 0 {
      for source in groups.flatten() {
        used.push((source.name, past[0]))
      }
    }
    past
  })
  let longest = before.fold(init=0, (most, past) => {
    if past.length() > most {
      past.length()
    } else {
      most
    }
  })
  let channels = kept.mapi((c, one) => {
    let past = before[c]
    let padded = (values : Array[Double]) => {
      [..Array::make(longest - past.length(), 0.0), ..values]
    }
    let media = []
    let frequency = []
    for project in one.projects {
      let (geo, spec) = project
      let read = () => variable_series(spec, one.channel, past, period)
      let (x, f) = match geo {
        Some(geo) => in_geo(geo, read)
        None => read()
      }
      media.push_iter(padded(x).iter())
      if f is Some(f) {
        frequency.push_iter(padded(f).iter())
      }
    }
    {
      ..one.prepared,
      media_history: media,
      frequency_history: if one.prepared.frequency is Some(_) {
        Some(frequency)
      } else {
        None
      },
    }
  })
  (channels, used)
}

///|
/// The sources of a channel's variable, those that are summed together: its media, or its spend
/// when it has no other variable; its reach and its frequency apart.
fn variable_sources(
  spec : Spec,
  channel : ChannelSpec,
) -> Array[Array[Source]] raise PrepareError {
  let find_all = (names : Array[String]) => {
    names.map(name => find(spec.sources, name))
  }
  match (channel.reach, channel.frequency) {
    (Some(reach), Some(frequency)) => [find_all([reach]), find_all([frequency])]
    _ =>
      [
        find_all(
          if channel.media.is_empty() {
            channel.spend
          } else {
            channel.media
          },
        ),
      ]
  }
}
