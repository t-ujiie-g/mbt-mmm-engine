///|
/// `log(2)`, equal to `log(2.0)` on every backend.
pub const LOG_2 : Double = 0.6931471805599453

///|
/// The sine of an angle in radians.
pub fn sin(x : Double) -> Double {
  @math.sin(x)
}

///|
/// The cosine of an angle in radians.
pub fn cos(x : Double) -> Double {
  @math.cos(x)
}

///|
/// `e` raised to `x`.
pub fn exp(x : Double) -> Double {
  @math.exp(x)
}

///|
/// The natural logarithm.
pub fn log(x : Double) -> Double {
  @math.ln(x)
}

///|
/// `log(1 + x)`, accurate for `x` near 0.
pub fn log1p(x : Double) -> Double {
  @math.ln_1p(x)
}

///|
/// The base-10 logarithm.
pub fn log10(x : Double) -> Double {
  @math.log10(x)
}

///|
/// `base` raised to `exponent`.
pub fn pow(base : Double, exponent : Double) -> Double {
  @math.pow(base, exponent)
}

///|
/// The logistic function, `1 / (1 + exp(-v))`.
pub fn sigmoid(v : Double) -> Double {
  1.0 / (1.0 + exp(-v))
}
