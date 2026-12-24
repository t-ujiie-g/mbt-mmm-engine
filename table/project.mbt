///|
/// What a series is read from: the project of a geo, or the one project of a national series.
priv struct Project {
  geo : String?
  spec : Spec
}

///|
/// What `make` reads of the project, its refusal naming the geo.
fn[T] Project::read(
  self : Project,
  make : (Spec) -> T raise PrepareError,
) -> T raise PrepareError {
  match self.geo {
    Some(geo) => in_geo(geo, () => make(self.spec))
    None => make(self.spec)
  }
}
