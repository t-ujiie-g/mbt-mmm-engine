///|
/// A project with a `geo` column (FORMATS.md "Geography"): `geos` holds the geo of each row of each
/// source of `spec`, `None` for a file without the column; `groups` are pairs of a geo and the geo
/// it is put in; `country` asks for the national table of the same files.
pub(all) struct GeoSpec {
  spec : Spec
  geos : Array[Array[String]?]
  population : Population
  groups : Array[(String, String)]
  country : Bool
}

///|
/// The table of a project with a `geo` column. The series of `table` hold `G` rows of `T` values geo
/// by geo, or `T` values for a national one; for the table of the country `geos` and `population`
/// are empty. `absent_geos`: per source, the geos of the project it has no row of, zero activity
/// there; `national_only`: the positions of the channels of a geo model without a series per geo.
pub struct PreparedGeo {
  geos : Array[String]
  population : Array[Double]
  ignored_population : Array[String]
  absent_geos : Array[(String, Array[String])]
  national_only : Array[Int32]
  table : Prepared
}

///|
/// The table of a project with a `geo` column (`prepare_geo` in `prepare_reference.py`, whose order
/// of checks it keeps): that of a geo model for two or more geos, at most `max_geos` (`MAX_GEOS` of
/// `model`), else the national one.
pub fn prepare_geo(
  spec : GeoSpec,
  max_geos~ : Int32,
) -> PreparedGeo raise PrepareError {
  if spec.geos.length() != spec.spec.sources.length() {
    raise refuse(BadSource)
  }
  let kpi = the_kpi(spec.spec.sources)
  let (used, _) = used_sources(spec.spec, kpi)
  if used.iter().all(source => spec.cells_of(source.name) is None) {
    return of_country(prepare(spec.spec), None, [])
  }
  let groups = GeoGroups::from_pairs(spec.groups)
  let files = geo_sources(spec, used, groups)
  let means = mean_controls(spec.spec, files)
  let geos = project_geos(kpi, used, files, spec.country)
  let absent_geos = files
    .map(file => (file.source.name, file.absent(geos)))
    .filter(entry => entry.1.length() > 0)
  let named = distinct_names(files.iter().flat_map(file => file.put_in.iter()))
  if spec.country || geos.length() == 1 {
    let averaged = files
      .iter()
      .any(file => file.geos.length() > 1 && means.contains(file.source.name))
    let people = if averaged {
      Some(People::from_table(spec.population, groups, named))
    } else {
      None
    }
    let joined = with_sources(spec.spec, files, means, people, None)
    return of_country(prepare(joined), people, absent_geos)
  }
  if geos.length() > max_geos {
    raise refuse(TooManyGeos, source=kpi.name)
  }
  for channel in spec.spec.channels {
    check_not_mixed(channel, files)
  }
  let people = People::from_table(spec.population, groups, named)
  let population = people.of_project(geos)
  let period = period_of(spec.spec, used)
  for source in used {
    if find_file(files, source.name) is None {
      check_source(source)
    }
  }
  let specs = geos.map(geo => {
    in_geo(geo, () => {
      with_sources(spec.spec, files, means, Some(people), Some(geo))
    })
  })
  let starts = common_starts(geos, specs, period)
  let table = geo_table(spec.spec, geos, specs, files, used, starts, period)
  let national_only = []
  for c, channel in table.channels {
    if channel.media.length() == starts.length() {
      national_only.push(c)
    }
  }
  {
    geos,
    population,
    ignored_population: people.ignored,
    absent_geos,
    national_only,
    table,
  }
}

///|
/// The `geo` column of the source of the name, `None` for a file without one.
fn GeoSpec::cells_of(self : GeoSpec, name : String) -> Array[String]? {
  let sources = self.spec.sources
  for i = sources.length() - 1; i >= 0; i = i - 1 {
    if sources[i].name == name {
      return self.geos[i]
    }
  }
  None
}

///|
/// The table of the country, with the population rows ignored when the populations were read.
fn of_country(
  table : Prepared,
  people : People?,
  absent_geos : Array[(String, Array[String])],
) -> PreparedGeo {
  let ignored_population = match people {
    Some(people) => people.ignored
    None => []
  }
  {
    geos: [],
    population: [],
    ignored_population,
    absent_geos,
    national_only: [],
    table,
  }
}

///|
/// The sources of the project that have a `geo` column, read in the order they are used. Their
/// rows are found by name, so a name two sources share is refused (`BadSource`).
fn geo_sources(
  spec : GeoSpec,
  used : Array[Source],
  groups : GeoGroups,
) -> Array[GeoSource] raise PrepareError {
  let sources = spec.spec.sources
  let files : Array[GeoSource] = []
  for source in used {
    if sources.iter().filter(other => other.name == source.name).count() > 1 {
      raise refuse(BadSource, source=source.name)
    }
    if spec.cells_of(source.name) is Some(cells) &&
      find_file(files, source.name) is None {
      files.push(GeoSource::read(source, cells, groups))
    }
  }
  files
}

///|
/// The source of the name with a `geo` column, or `None` for a national one.
fn find_file(files : Array[GeoSource], name : String) -> GeoSource? {
  files.iter().find_first(file => file.source.name == name)
}

///|
/// The names without repeats, in the order they first appear.
fn distinct_names(names : Iter[String]) -> Array[String] {
  let out : Array[String] = []
  for name in names {
    if !out.contains(name) {
      out.push(name)
    }
  }
  out
}

///|
/// The names of the controls with a `geo` column that are means. One given as a sum too is refused:
/// its rows are joined once.
fn mean_controls(
  spec : Spec,
  files : Array[GeoSource],
) -> Array[String] raise PrepareError {
  let means = spec.controls
    .filter(control => {
      control.mean && find_file(files, control.source) is Some(_)
    })
    .map(control => control.source)
  for control in spec.controls {
    if !control.mean && means.contains(control.source) {
      raise refuse(BadSource, source=control.source)
    }
  }
  means
}

///|
/// The geos of the project, those of the KPI in order of appearance, or none for the country of a
/// KPI without a `geo` column. A source that names another geo is refused, and so is a control that
/// lacks one; an activity that lacks one is 0 there.
fn project_geos(
  kpi : Source,
  used : Array[Source],
  files : Array[GeoSource],
  country : Bool,
) -> Array[String] raise PrepareError {
  guard find_file(files, kpi.name) is Some(sales) else {
    if country {
      return []
    }
    raise refuse(KpiWithoutGeo, source=kpi.name)
  }
  let geos = distinct_names(sales.put_in.iter())
  for source in used {
    guard find_file(files, source.name) is Some(file) else { continue }
    let unknown = []
    for i, geo in file.geos {
      if !geos.contains(file.put_in[i]) {
        unknown.push(geo)
      }
    }
    if unknown.length() > 0 {
      raise refuse(UnknownGeo, source=source.name, geos=unknown)
    }
    let absent = file.absent(geos)
    if absent.length() > 0 && source.role is Control {
      raise refuse(MissingControl, source=source.name, geos=absent)
    }
  }
  geos
}

///|
/// The geos of the project the file has no row of.
fn GeoSource::absent(self : GeoSource, geos : Array[String]) -> Array[String] {
  geos.filter(geo => !self.put_in.contains(geo))
}

///|
/// Refuses a channel with columns per geo and national ones, but for a national spend beside media
/// per geo, which `geo_channel` allocates.
fn check_not_mixed(
  channel : ChannelSpec,
  files : Array[GeoSource],
) -> Unit raise PrepareError {
  let names = if has_shared_spend(channel, files) {
    variable_names(channel)
  } else {
    [..channel.spend, ..variable_names(channel)]
  }
  let per_geo = names.filter(name => find_file(files, name) is Some(_)).length()
  if per_geo > 0 && per_geo < names.length() {
    raise refuse(MixedGeoChannel, source=channel.name)
  }
}

///|
/// The names of the sources of a channel's variable.
fn variable_names(channel : ChannelSpec) -> Array[String] {
  [..channel.media, ..listed(channel.reach), ..listed(channel.frequency)]
}

///|
/// Whether the channel has a national spend beside a variable with a `geo` column.
fn has_shared_spend(channel : ChannelSpec, files : Array[GeoSource]) -> Bool {
  let per_geo = (name : String) => find_file(files, name) is Some(_)
  channel.spend.length() > 0 &&
  !channel.spend.iter().any(per_geo) &&
  variable_names(channel).iter().any(per_geo)
}

///|
/// The project of one geo: each source of `files` with the rows of the geos put in `target` as one,
/// checked. With `None` those of every geo, which `prepare` checks.
fn with_sources(
  spec : Spec,
  files : Array[GeoSource],
  means : Array[String],
  people : People?,
  target : String?,
) -> Spec raise PrepareError {
  let sources = spec.sources.map(source => {
    guard find_file(files, source.name) is Some(file) else { return source }
    let joined = if source.role is Frequency {
      frequency_rows(spec, files, file, target)
    } else {
      file.join(file.members(target), means.contains(source.name), people)
    }
    if target is Some(_) {
      check_source(joined)
    }
    joined
  })
  { ..spec, sources, }
}

///|
/// What `make` gives, its refusal naming the geo.
fn[T] in_geo(
  geo : String,
  make : () -> T raise PrepareError,
) -> T raise PrepareError {
  make() catch {
    PrepareError(kind, source~, days~, count~, geos~) => {
      let geos = if geos.is_empty() { [geo] } else { geos }
      raise PrepareError(kind, source~, days~, count~, geos~)
    }
  }
}

///|
/// The kept periods, the same in every geo (`specs`: the project of each). Otherwise the error names
/// the periods some geos keep and others do not, and the geos that lack one of them.
fn common_starts(
  geos : Array[String],
  specs : Array[Spec],
  period : Granularity,
) -> Array[Int32] raise PrepareError {
  let kept = specs.map(spec => {
    covered_starts(used_sources(spec, the_kpi(spec.sources)).1, period)
  })
  let every = distinct_sorted(kept.flatten())
  let differ = every.filter(start => {
    kept.iter().any(starts => starts.binary_search(start) is Err(_))
  })
  if differ.length() > 0 {
    let lacking = []
    for g, geo in geos {
      if kept[g].length() < every.length() {
        lacking.push(geo)
      }
    }
    raise refuse(GeoPeriodsDiffer, days=differ, geos=lacking)
  }
  if every.length() < MIN_PERIODS {
    raise refuse(TooFewPeriods)
  }
  every
}

///|
/// The table of a geo model on the kept periods (`_geo_table` in `prepare_reference.py`): the series
/// of `specs`, the project of each geo, one geo after the other, and the national ones once.
fn geo_table(
  spec : Spec,
  geos : Array[String],
  specs : Array[Spec],
  files : Array[GeoSource],
  used : Array[Source],
  starts : Array[Int32],
  period : Granularity,
) -> Prepared raise PrepareError {
  let kpi = specs.mapi((g, one) => {
    let source = the_kpi(one.sources)
    in_geo(geos[g], () => {
      finite(source.name, starts, to_periods(source, starts, period, false))
    })
  })
  // The KPI of the country must be a number too.
  let _ = summed_over_geos(used[0].name, starts, kpi)
  let kept = []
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
          [(None, spec)]
        }
        kept.push({ channel, prepared, projects, })
      }
      None => left_out.push(channel.name)
    }
  }
  let (channels, history) = with_history(spec, kept, starts, period)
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
  {
    period,
    periods_per_year: period.periods_per_year(),
    starts,
    kpi: kpi.flatten(),
    channels,
    controls,
    left_out,
    dropped_days: dropped_days(used, starts, period, history),
    spread: spread(used, period),
    overlap_days: overlaps(spec),
  }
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
