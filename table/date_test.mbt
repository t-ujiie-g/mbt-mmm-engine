///|
/// The number of days from 1970-01-01 to a day written as `YYYY-MM-DD`.
fn day_of(text : String) -> Int32 raise {
  @table.read_date(text).1
}

///|
/// The error `read_date` raises for `text`, if any.
fn date_refusal(text : String) -> @table.DateError? {
  try {
    let _ = @table.read_date(text)
    None
  } catch {
    e => Some(e)
  }
}

///|
test "the years a date may have are MODEL.md's" {
  assert_eq((@table.MIN_YEAR, @table.MAX_YEAR), (1900, 2200))
  assert_true(date_refusal("1900-01-01") is None)
  assert_true(date_refusal("1899-12-31") is Some(YearOutOfRange))
  assert_true(date_refusal("2200-12-31") is None)
  assert_true(date_refusal("2201-01-01") is Some(YearOutOfRange))
}

///|
test "read_date says why a cell is not a date" {
  assert_true(date_refusal("") is Some(BlankDate))
  assert_true(date_refusal("　") is Some(BlankDate))
  assert_true(date_refusal("2026-13-01") is Some(NoSuchMonth))
  assert_true(date_refusal("2026-00") is Some(NoSuchMonth))
  assert_true(date_refusal("2026-02-29") is Some(NoSuchDay))
  assert_true(date_refusal("2026-01-00") is Some(NoSuchDay))
  for
    text in [
      "2026", "202601", "2026-01-05 01:00", "2026-01 00:00", "2026/01-05", "2026年1月5",
      "2026-01-05x", "26/1/5",
    ] {
    assert_true(date_refusal(text) is Some(NotADate))
  }
}

///|
test "read_date reads days, months and midnight" {
  let day = day_of("2026-01-05")
  assert_eq(@table.read_date("2026/1/5"), (Day, day))
  assert_eq(@table.read_date("２０２６年１月５日"), (Day, day))
  assert_eq(@table.read_date("20260105 0:00"), (Day, day))
  assert_eq(@table.read_date("2026-01-05T00:00:00"), (Day, day))
  assert_eq(@table.read_date("2026年1月"), (Month, day - 4))
  assert_eq(@table.read_date("2024-02-29"), (Day, day_of("2024-02-29")))
}

///|
test "read_date refuses a missing month or day, a bad kanji form and a time that is not midnight" {
  for
    text in [
      "2026--05", "2026-01-", "2026/1/", "2026年1月5x", "2026年月5日", "2026-01-05 0:50",
      "2026-01-05 00:05", "2026-01-05 00:00:50", "2026-01-05 :00", "2026-01-05T:00:00",
    ] {
    assert_true(date_refusal(text) is Some(NotADate))
  }
}
