// The mediators of a full funnel (FORMATS.md "Mediators"), prepared as the KPI is.

///|
/// A mediator as prepared on the kept periods, and the projects its rows are read from, one per geo
/// with its name or one of no geo.
priv struct KeptMediator {
  prepared : PreparedMediator
  projects : Array[(String?, Spec)]
}

///|
/// The source of a mediator, refused (`BadMediator`) for another role, one given twice or a channel
/// that is not of the project.
fn mediator_source(
  spec : Spec,
  mediator : MediatorSpec,
) -> Source raise PrepareError {
  let source = find(spec.sources, mediator.source)
  let times = spec.mediators
    .filter(other => other.source == mediator.source)
    .length()
  let known = mediator.moved_by
    .unwrap_or([])
    .iter()
    .all(name => spec.channels.iter().any(channel => channel.name == name))
  guard source.role == Mediator && times == 1 && known else {
    raise refuse(BadMediator, source=mediator.source)
  }
  source
}

///|
/// The mediator of the table from its `projects`: those of the `kept` channels move it that the user
/// chose, or that do not harvest demand. Refused when it is the same in every period of each geo.
fn KeptMediator::new(
  mediator : MediatorSpec,
  projects : Array[(String?, Spec)],
  kept : Array[KeptChannel],
  starts : Array[Int32],
  period : Granularity,
) -> KeptMediator raise PrepareError {
  let name = mediator.source
  let moved_by = kept
    .filter(one => {
      match mediator.moved_by {
        Some(names) => names.contains(one.channel.name)
        None => !demand_kinds.contains(one.channel.kind)
      }
    })
    .map(one => one.channel.name)
  let empty = { name, values: [], history: [], moved_by, }
  let rows = KeptMediator::{ prepared: empty, projects, }.rows(starts, period)
  let _ = summed_over_geos(name, starts, rows)
  if rows.iter().all(row => row.iter().all(value => value == row[0])) {
    raise refuse(ConstantMediator, source=name)
  }
  { prepared: { ..empty, values: rows.flatten(), }, projects, }
}

///|
/// The values of the mediator in the periods, a row per project.
fn KeptMediator::rows(
  self : KeptMediator,
  starts : Array[Int32],
  period : Granularity,
) -> Array[Array[Double]] raise PrepareError {
  let name = self.prepared.name
  self.projects.map(project => {
    let (geo, spec) = project
    let read = () => {
      let source = find(spec.sources, name)
      finite(name, starts, to_periods(source, starts, period, false))
    }
    match geo {
      Some(geo) => in_geo(geo, read)
      None => read()
    }
  })
}
