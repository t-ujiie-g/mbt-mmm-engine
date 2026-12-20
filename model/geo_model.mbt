///|
/// A model of one geo, which is the national model, or of several
/// (`build_geo_model`).
pub(all) enum Model {
  National(ModelData)
  Geo(GeoData)
}

///|
/// The length of the model's parameter vector.
pub fn Model::n_params(self : Model) -> Int32 {
  match self {
    National(data) => data.n_params()
    Geo(data) => data.n_params()
  }
}

///|
/// Where the model's quick estimate starts.
pub fn Model::quick_start(self : Model) -> FixedArray[Double] {
  match self {
    National(data) => quick_start(data)
    Geo(data) => geo_quick_start(data)
  }
}

///|
/// The model's quick estimate (`quick_estimate`, `geo_quick_estimate`).
pub fn Model::quick_estimate(
  self : Model,
  max_iterations~ : Int32 = QUICK_MAX_ITERATIONS,
) -> QuickEstimate {
  match self {
    National(data) => quick_estimate(data, max_iterations~)
    Geo(data) => geo_quick_estimate(data, max_iterations~)
  }
}

///|
/// The model's log density with a workspace of its own: called with `theta`
/// and `grad`, it returns the log density and writes the gradient into `grad`.
pub fn Model::density(
  self : Model,
) -> (FixedArray[Double], FixedArray[Double]) -> Double {
  match self {
    National(data) => {
      let work = Workspace::new(data)
      (theta, grad) => logp_and_grad(theta, data, work, grad)
    }
    Geo(data) => {
      let work = GeoWorkspace::new(data)
      (theta, grad) => geo_logp_and_grad(theta, data, work, grad)
    }
  }
}
