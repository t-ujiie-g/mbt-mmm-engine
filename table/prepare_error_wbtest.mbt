///|
/// The kind, source, days and count of the error `check`, or `None` when it raises none.
fn refusal(
  check : () -> Unit raise PrepareError,
) -> (PrepareKind, String, Array[Int32], Int32)? {
  check() catch {
    e => return Some((e.kind(), e.source(), e.days(), e.count()))
  }
  None
}

///|
test "an error keeps the first MAX_REPORTED_ROWS days and counts them all" {
  let days = Array::makei(MAX_REPORTED_ROWS + 5, i => i)
  let error = refuse(MissingKpi, source="sales", days~)
  assert_eq(error.days(), days[:MAX_REPORTED_ROWS].to_owned())
  assert_eq(error.count(), MAX_REPORTED_ROWS + 5)
  let exact = Array::makei(MAX_REPORTED_ROWS, i => i)
  assert_eq(refuse(MissingKpi, days=exact).days(), exact)
  assert_eq(refuse(NoKpi).count(), 0)
}
