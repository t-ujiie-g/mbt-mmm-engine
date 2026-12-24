///|
test "detect_delimiter" {
  assert_eq(detect_delimiter(""), ',')
  assert_eq(detect_delimiter("abc\n"), ',')
  assert_eq(detect_delimiter("a\tb\n1\t2\n"), '\t')
  assert_eq(detect_delimiter("a;b;c\n1;2;3\n"), ';')
  // Counts differ between lines: the comma does not qualify.
  assert_eq(detect_delimiter("a,b;c\n1,2,3;4\n"), ';')
  // A tie goes to the comma, then the tab.
  assert_eq(detect_delimiter("a,b;c\n1,2;3\n"), ',')
  assert_eq(detect_delimiter("a\tb;c\n1\t2;3\n"), '\t')
  // The larger count wins.
  assert_eq(detect_delimiter("a;b;c,d\n1;2;3,4\n"), ';')
  // Delimiters inside quotes are not counted, and a quoted line end does not end the line.
  assert_eq(detect_delimiter("\"a;b\",c\n\"1\n;\",2\n"), ',')
  assert_eq(detect_delimiter("\u{FEFF}a\tb\r\n\r\n1\t2\r3\t4"), '\t')
}

///|
test "detect_delimiter reads only the first DELIMITER_LINES non-empty lines" {
  assert_eq(DELIMITER_LINES, 10)
  let lines = Array::make(DELIMITER_LINES, "a;b").join("\n\n")
  assert_eq(detect_delimiter("\{lines}\n1;2;3\n"), ';')
  let fewer = Array::make(DELIMITER_LINES - 1, "a;b").join("\n")
  assert_eq(detect_delimiter("\{fewer}\n1;2;3\n"), ',')
}
