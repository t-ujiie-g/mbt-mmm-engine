///|
/// The correlation with the KPI from which a control is mostly the KPI again
/// (MODEL.md "Reliability labels"). Provisional, 2026-12-16.
pub const KPI_LIKE_CORRELATION : Double = 0.95

///|
/// The correlation of each control with the KPI, both as the model reads them
/// (over the periods fitted, before they are centred and scaled), as NumPy's
/// `corrcoef` gives it: NaN when either is constant.
pub fn control_correlations(
  kpi : FixedArray[Double],
  controls : Array[FixedArray[Double]],
) -> FixedArray[Double] {
  FixedArray::makei(controls.length(), k => {
    correlations([controls[k], kpi])[0][1]
  })
}

///|
/// The controls whose correlation with the KPI is at least
/// `KPI_LIKE_CORRELATION`, by their index (MODEL.md "Reliability labels"). A
/// correlation that is NaN raises nothing.
pub fn kpi_like_controls(
  kpi : FixedArray[Double],
  controls : Array[FixedArray[Double]],
) -> Array[Int32] {
  let found = []
  for k, r in control_correlations(kpi, controls) {
    if r >= KPI_LIKE_CORRELATION {
      found.push(k)
    }
  }
  found
}

///|
/// The flag every channel takes from the controls: `KpiLikeControl` when any
/// control is KPI-like (`kpi_like_controls`).
pub fn control_flags(
  kpi : FixedArray[Double],
  controls : Array[FixedArray[Double]],
) -> Array[Flag] {
  if kpi_like_controls(kpi, controls).is_empty() {
    []
  } else {
    [KpiLikeControl]
  }
}
