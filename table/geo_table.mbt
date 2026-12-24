// The table of a geo model from the project of each geo: its series in layout order, and a national
// spend given to the geos (FORMATS.md "Geography").

///|
/// The table of a geo model on the kept periods (`_geo_table` in `prepare_reference.py`): the series
/// of `specs`, the project of each geo, one geo after the other, and the national ones once; and the
/// positions of the channels without a series per geo.
fn geo_table(
  spec : Spec,
  geos : Array[String],
  specs : Array[Spec],
  files : Array[GeoSource],
  used : Array[Source],
  starts : Array[Int32],
  period : Granularity,
) -> (Prepared, Array[Int32]) raise PrepareError {
  let kpi = specs.mapi((g, one) => {
    let source = the_kpi(one.sources)
    in_geo(geos[g], () => {
      finite(source.name, starts, to_periods(source, starts, period, false))
    })
  })
  // The KPI of the country must be a number too.
  let _ = summed_over_geos(used[0].name, starts, kpi)
  let kept = []
  let national_only = []
  let left_out = []
  for channel in spec.channels {
    let per_geo = [..channel.spend, ..variable_names(channel)]
      .iter()
      .any(name => find_file(files, name) is Some(_))
    let rows = if per_geo {
      specs.mapi((g, one) => {
        in_geo(geos[g], () => channel_series(one, channel, starts, period))
      })
    } else {
      [channel_series(spec, channel, starts, period)]
    }
    let shared_spend = has_shared_spend(channel, files)
    match geo_channel(spec, channel, starts, rows, shared_spend~) {
      Some(prepared) => {
        let projects = if per_geo {
          specs.mapi((g, one) => (Some(geos[g]), one))
        } else {
          national_only.push(kept.length())
          [(None, spec)]
        }
        kept.push({ channel, prepared, projects, })
      }
      None => left_out.push(channel.name)
    }
  }
  let mediators = spec.mediators.map(mediator => {
    let projects = if find_file(files, mediator.source) is Some(_) {
      specs.mapi((g, one) => (Some(geos[g]), one))
    } else {
      [(None, spec)]
    }
    KeptMediator::new(mediator, projects, kept, starts, period)
  })
  let (channels, mediators, history) = with_history(
    spec, kept, mediators, starts, period,
  )
  let controls : Array[PreparedControl] = spec.controls.map(control => {
    let values = if find_file(files, control.source) is Some(_) {
      specs
      .mapi((g, one) => {
        in_geo(geos[g], () => control_series(one, control, starts, period))
      })
      .flatten()
    } else {
      control_series(spec, control, starts, period)
    }
    { name: control.source, values, }
  })
  controls.push_iter(interval_controls(spec, starts, period).iter())
  let kpi = kpi.flatten()
  let table = assembled(
    spec,
    used,
    starts,
    period,
    history,
    kpi~,
    channels~,
    controls~,
    mediators~,
    left_out~,
  )
  (table, national_only)
}

///|
/// A channel of a geo model from its series per geo, or its one national series. What is said of it
/// (left out, its flags and reports) is read from the sum over the geos. With `shared_spend` each
/// of `rows` holds the national spend whole: it is reported on as its file gives it, then allocated.
fn geo_channel(
  spec : Spec,
  channel : ChannelSpec,
  starts : Array[Int32],
  rows : Array[ChannelSeries],
  shared_spend~ : Bool,
) -> PreparedChannel? raise PrepareError {
  let spend = rows.map(series => series.spend)
  let media = rows.map(series => series.media)
  let national : ChannelSeries = {
    spend: if shared_spend {
      spend[0]
    } else {
      summed_over_geos(channel.name, starts, spend)
    },
    media: summed_over_geos(channel.name, starts, media),
    frequency: None,
  }
  guard describe_channel(spec, channel, starts, national) is Some(described) else {
    return None
  }
  Some({
    ..described,
    spend: if shared_spend {
      allocated(channel.name, spend[0], rows.map(media_units))
    } else {
      spend.flatten()
    },
    media: media.flatten(),
    frequency: if rows[0].frequency is Some(_) {
      Some(rows.filter_map(series => series.frequency).flatten())
    } else {
      None
    },
  })
}

///|
/// The media a channel's spend buys in each period: its variable, or its reach times its frequency.
fn media_units(series : ChannelSeries) -> Array[Double] {
  match series.frequency {
    Some(frequency) => series.media.mapi((t, reach) => reach * frequency[t])
    None => series.media
  }
}

///|
/// A national spend given to the geos, in layout order (`_allocated` in `prepare_reference.py`):
/// that of each period in proportion to the geos' media `units` in it, or in a period of none by
/// their shares of the units of all periods.
fn allocated(
  name : String,
  spend : Array[Double],
  units : Array[Array[Double]],
) -> Array[Double] raise PrepareError {
  let of_period = Array::make(spend.length(), 0.0)
  let of_geo = Array::make(units.length(), 0.0)
  let mut every = 0.0
  for g, row in units {
    for t, value in row {
      of_period[t] += value
      of_geo[g] += value
    }
    every += of_geo[g]
  }
  guard every.is_finite() && every > 0.0 else {
    raise refuse(TooLarge, source=name)
  }
  units
  .mapi((g, row) => {
    row.mapi((t, value) => {
      let share = if of_period[t] > 0.0 {
        value / of_period[t]
      } else {
        of_geo[g] / every
      }
      spend[t] * share
    })
  })
  .flatten()
}

///|
/// The sum over the geos in each period, refused with the name where it passes the largest double.
fn summed_over_geos(
  name : String,
  starts : Array[Int32],
  rows : Array[Array[Double]],
) -> Array[Double] raise PrepareError {
  let total = rows[0].copy()
  for row in rows[1:] {
    for t, value in row {
      total[t] += value
    }
  }
  finite(name, starts, total)
}
