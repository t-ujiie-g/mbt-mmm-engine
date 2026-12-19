///|
#derive(FromJson)
priv struct AdstockCase {
  x : FixedArray[Double]
  alpha : Double
  max_lag : Int32
  out : Array[Double]
  dalpha : Array[Double]
}

///|
#derive(FromJson)
priv struct HillCase {
  a : FixedArray[Double]
  ec : Double
  out : Array[Double]
}

///|
#derive(FromJson)
priv struct KnotCase {
  n_times : Int32
  n_knots : Int32
  rows : Array[Array[Double]]
}

///|
#derive(FromJson)
priv struct FourierCase {
  n_times : Int32
  period : Double
  order : Int32
  rows : Array[Array[Double]]
}

///|
#derive(FromJson)
priv struct ScaleCase {
  dataset : String
  media_medians : Array[Double]
  kpi_mean : Double
  kpi_std : Double
}

///|
#derive(FromJson)
priv struct TransformsGolden {
  adstock : Array[AdstockCase]
  hill : Array[HillCase]
  knot_design : Array[KnotCase]
  fourier_design : Array[FourierCase]
  scale : ScaleCase
}

///|
fn golden() -> TransformsGolden raise {
  @json.from_json(@json.parse(transforms_golden))
}

///|
/// Whether a design stored row by row agrees with the golden's rows within 1e-12.
fn rows_match(design : FixedArray[Double], rows : Array[Array[Double]]) -> Bool {
  let n_columns = if rows.is_empty() { 0 } else { rows[0].length() }
  if design.length() != rows.length() * n_columns {
    return false
  }
  for t, row in rows {
    for k, expected in row {
      if !@num.within(design[t * n_columns + k], expected, 1.0e-12) {
        return false
      }
    }
  }
  true
}

///|
fn all_within(
  got : FixedArray[Double],
  expected : Array[Double],
  tolerance : Double,
) -> Bool {
  if got.length() != expected.length() {
    return false
  }
  for i, value in expected {
    if !@num.within(got[i], value, tolerance) {
      return false
    }
  }
  true
}
