// What the geos of a model add to the flags read from the country's series (MODEL.md
// "Reliability labels of a geo model").

///|
/// How much of a channel's variation over time within the geos, per capita, the geos do not
/// share, in the periods with a record: 0 for a national channel, when the geos all move alike, and
/// when nothing varies.
fn local_share(data : @model.GeoData, channel : Int32) -> Double {
  if data.national[channel] {
    return 0.0
  }
  // Counted from the first period, so that a constant series varies by exactly 0.
  let within = data.media[channel].map(series => {
    let x = @num.select(data.spec.in_periods(series), data.recorded)
    let since_first = x.map(value => value - x[0])
    let m = @num.mean(since_first)
    since_first.map(value => value - m)
  })
  let mut varies = 0.0
  let mut apart = 0.0
  for t in 0..<within[0].length() {
    let shared = @num.mean(
      FixedArray::makei(within.length(), g => within[g][t]),
    )
    for row in within {
      varies += row[t] * row[t]
      let own = row[t] - shared
      apart += own * own
    }
  }
  if varies > 0.0 {
    apart / varies
  } else {
    0.0
  }
}

///|
/// The number of geos that count when they are weighed by population.
fn effective_geos(population : FixedArray[Double]) -> Double {
  let total = @num.sum(population)
  total * total / @num.dot(population, population)
}

///|
/// `country`, the `data_flags` of the country's series, made those of the geo model: the geos add
/// data points to a channel as far as they vary apart, which can also clear its `LowVariation`;
/// one that they do not vary apart has `NoGeoVariation`.
pub fn geo_data_flags(country : DataFlags, data : @model.GeoData) -> DataFlags {
  let more_geos = effective_geos(data.population) - 1.0
  let channels = country.channels.mapi((i, channel) => {
    let share = local_share(data, i)
    let points = channel.points_per_effect * (1.0 + more_geos * share)
    let flags = if share < MIN_LOCAL_SHARE {
      [..channel.flags, NoGeoVariation]
    } else if share >= LOCAL_VARIATION_SHARE {
      channel.flags.filter(flag => flag != LowVariation)
    } else {
      channel.flags
    }
    {
      ..channel,
      flags,
      points_per_effect: points,
      data_level: level_of_points(points),
    }
  })
  let most = channels.fold(init=country.points_per_effect, (most, channel) => {
    if channel.points_per_effect > most {
      channel.points_per_effect
    } else {
      most
    }
  })
  {
    ..country,
    points_per_effect: most,
    data_level: level_of_points(most),
    channels,
  }
}
