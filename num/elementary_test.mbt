///|
test "sin and cos at known angles" {
  assert_eq(@num.sin(0.0), 0.0)
  assert_eq(@num.cos(0.0), 1.0)
  assert_true(@num.within(@num.sin(0.5), 0.479425538604203, 1.0e-15))
  assert_true(@num.within(@num.cos(0.5), 0.8775825618903728, 1.0e-15))
}

///|
test "exp, log and log1p at known points" {
  assert_eq(@num.exp(0.0), 1.0)
  assert_eq(@num.log(1.0), 0.0)
  assert_eq(@num.log1p(0.0), 0.0)
  assert_true(@num.within(@num.exp(1.0), 2.718281828459045, 1.0e-15))
  assert_true(@num.within(@num.log(10.0), 2.302585092994046, 1.0e-15))
  assert_true(@num.within(@num.log1p(1.0e-10), 9.9999999995e-11, 1.0e-15))
}

///|
test "log10 at powers of 10" {
  assert_eq(@num.log10(1.0), 0.0)
  assert_eq(@num.log10(100.0), 2.0)
  assert_true(@num.within(@num.log10(0.001), -3.0, 1.0e-15))
}

///|
test "pow at known points" {
  assert_eq(@num.pow(2.0, 3.0), 8.0)
  assert_eq(@num.pow(5.0, 0.0), 1.0)
  assert_true(@num.within(@num.pow(16.0, -0.75), 0.125, 1.0e-15))
  assert_true(@num.within(@num.pow(7.0, -0.75), 0.23236808024254083, 1.0e-15))
}

///|
test "sigmoid at known points" {
  assert_eq(@num.sigmoid(0.0), 0.5)
  assert_eq(@num.sigmoid(2.0), 1.0 / (1.0 + @num.exp(-2.0)))
  assert_eq(@num.sigmoid(-800.0), 0.0)
  assert_eq(@num.sigmoid(800.0), 1.0)
}

///|
test "LOG_2 and LOG_SQRT_2PI are the logarithms they name, to the bit" {
  assert_eq(@num.LOG_2, @num.log(2.0))
  assert_eq(2.0 * @num.LOG_SQRT_2PI, @num.log(2.0 * 3.141592653589793))
}
