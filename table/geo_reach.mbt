// The frequency of several geos put together (FORMATS.md "Geography", "Reach and frequency of
// several geos"). Their reach is a plain sum, which `GeoSource::join` makes.

///|
/// The rows of the frequency source `frequency` for the geos put in `target`, or with `None` for
/// every geo, as one source: weighted by the reach when there are several geos.
fn frequency_rows(
  spec : Spec,
  files : Array[GeoSource],
  frequency : GeoSource,
  target : String?,
) -> Source raise PrepareError {
  let name = frequency.source.name
  let channels = spec.channels.filter(channel => channel.frequency == Some(name))
  let reaches = distinct_names(
    channels.iter().flat_map(channel => listed(channel.reach).iter()),
  )
  let members = frequency.members(target)
  let together = members.length() > 1 ||
    reaches
    .iter()
    .any(reach => {
      find_file(files, reach) is Some(file) && file.members(target).length() > 1
    })
  if !together {
    return frequency.join(members, false, None)
  }
  // The rows are joined once, so with one reach only.
  guard reaches is [reach] else { raise refuse(BadSource, source=name) }
  guard find_file(files, reach) is Some(reach) else {
    raise refuse(MixedGeoChannel, source=channels[0].name)
  }
  join_frequency(frequency, members, reach, reach.members(target))
}

///|
/// The frequency of several geos as one source (`_join_frequency` in `prepare_geo_reference.py`): on
/// each day their exposures, the sum of reach times frequency, over their reach.
fn join_frequency(
  frequency : GeoSource,
  members : Array[Int32],
  reach : GeoSource,
  reach_members : Array[Int32],
) -> Source raise PrepareError {
  let people = reach.cells(reach_members)
  let times = frequency.cells(members)
  let source = frequency.source
  let exposures = source.values.mapi((row, value) => {
    let reached = people.get(frequency.cell(row)).unwrap_or(0.0)
    value.map(value => reached * value)
  })
  let joined = { ..frequency, source: { ..source, values: exposures, }, }.join(
    members,
    false,
    None,
  )
  let joined_reach = reach.join(reach_members, false, None)
  // What a sum over the geos would hide is refused here, by geo.
  reach.check_not_negative(reach_members)
  frequency.check_not_negative(members)
  // With two granularities, one is not the model's period: `reach_and_frequency` refuses that one.
  if reach.source.granularity == source.granularity {
    let unpaired = [
      ..reach.unpaired(reach_members, times),
      ..frequency.unpaired(members, people),
    ]
    if unpaired.length() > 0 {
      raise refuse(
        ReachWithoutFrequency,
        source=reach.source.name,
        days=distinct_sorted(unpaired.map(cell => cell.0)),
        geos=distinct_names(unpaired.iter().map(cell => cell.1)),
      )
    }
  }
  let values = joined.values.mapi((i, value) => {
    let total = match joined_reach.days.binary_search(joined.days[i]) {
      Ok(at) => joined_reach.values[at].unwrap_or(0.0)
      Err(_) => 0.0
    }
    value.map(exposures => if total > 0.0 { exposures / total } else { 0.0 })
  })
  { ..joined, values, }
}

///|
/// The day and geo of a row.
fn GeoSource::cell(self : GeoSource, row : Int32) -> (Int32, String) {
  (self.source.days[row], self.geos[self.geo_of_row[row]])
}

///|
/// The value of each day and geo of `members`, a blank as 0. Looked up only.
fn GeoSource::cells(
  self : GeoSource,
  members : Array[Int32],
) -> Map[(Int32, String), Double] {
  let cells : Map[(Int32, String), Double] = Map([])
  for row in self.rows_of(members) {
    cells.set(self.cell(row), self.source.values[row].unwrap_or(0.0))
  }
  cells
}

///|
fn GeoSource::check_not_negative(
  self : GeoSource,
  members : Array[Int32],
) -> Unit raise PrepareError {
  let { source, .. } = self
  let negative = self
    .rows_of(members)
    .filter(row => source.values[row].unwrap_or(0.0) < 0.0)
  if negative.length() > 0 {
    let days = distinct_sorted(negative.map(row => source.days[row]))
    raise refuse(Negative, source=source.name, days~)
  }
}

///|
/// The days and geos of `members` with a value above 0 where `other`, the cells of the channel's
/// other column, has none.
fn GeoSource::unpaired(
  self : GeoSource,
  members : Array[Int32],
  other : Map[(Int32, String), Double],
) -> Array[(Int32, String)] {
  self
  .rows_of(members)
  .filter(row => {
    self.source.values[row].unwrap_or(0.0) > 0.0 &&
    !(other.get(self.cell(row)).unwrap_or(0.0) > 0.0)
  })
  .map(row => self.cell(row))
}
