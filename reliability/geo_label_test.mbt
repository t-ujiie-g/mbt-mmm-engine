///|
test "a geo's label is the channel's, at most medium, and low past the wide interval or without an effect" {
  let of = (channel : @reliability.Level, q05, q95) => {
    // Of 21 draws the 5% quantile is the second and the 95% the twentieth.
    let draws = FixedArray::makei(21, i => if i <= 1 { q05 } else { q95 })
    let activity = @post.summarize(draws)
    @reliability.geo_label(channel, activity)
  }
  assert_eq(of(High, 1.0, 1.1), Medium)
  assert_eq(of(Medium, 1.0, @reliability.INTERVAL_LOW), Medium)
  assert_eq(of(High, 0.2, 0.8), Medium)
  assert_eq(of(High, 1.0, @reliability.INTERVAL_LOW + 0.1), Low)
  assert_eq(of(High, 0.5, 0.4 * @reliability.INTERVAL_LOW), Medium)
  assert_eq(of(High, 0.5, 0.6 * @reliability.INTERVAL_LOW), Low)
  assert_eq(of(Low, 1.0, 1.1), Low)
  assert_eq(of(High, 0.0, 0.0), Low)
  assert_eq(of(High, @double.not_a_number, @double.not_a_number), Low)
}
