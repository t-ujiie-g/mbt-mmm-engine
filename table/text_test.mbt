///|
test "normalise trims blanks at the ends and turns full-width characters to ASCII" {
  assert_eq(@table.normalise("　＋１２．５％　"), "+12.5%")
  assert_eq(@table.normalise(" 2026／1／5 "), "2026/1/5")
  assert_eq(@table.normalise("１　２"), "1　2")
  assert_eq(@table.normalise("媒体−１"), "媒体-1")
  assert_eq(@table.normalise("😀１"), "😀1")
  assert_eq(@table.normalise(""), "")
}
