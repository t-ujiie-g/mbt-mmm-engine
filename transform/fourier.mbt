///|
/// The seasonality columns of the baseline (MODEL.md "Baseline"), `n_times`
/// rows stored row by row: `sin(2 pi k t / period)` then `cos(2 pi k t / period)`
/// for `k = 1..order`, with `t` counted from `first` (later than 0 for the
/// periods after the data).
pub fn fourier_design(
  n_times : Int32,
  period : Double,
  order : Int32,
  first~ : Int32 = 0,
) -> FixedArray[Double] {
  let n_columns = 2 * order
  let design = FixedArray::make(n_times * n_columns, 0.0)
  for t in 0..<n_times {
    for k in 1..<=order {
      let angle = 2.0 *
        @math.PI *
        k.to_double() *
        (first + t).to_double() /
        period
      design[t * n_columns + 2 * (k - 1)] = @num.sin(angle)
      design[t * n_columns + 2 * (k - 1) + 1] = @num.cos(angle)
    }
  }
  design
}

///|
/// Raises `FourierOrder` for a negative `order` or for more seasonal columns
/// (`2 order`) than the `n_times` periods of the data (MODEL.md "Baseline").
pub fn check_fourier_order(
  n_times : Int32,
  order : Int32,
) -> Unit raise BaselineError {
  if order < 0 || order > n_times / 2 {
    raise FourierOrder(n_times~, order~)
  }
}
