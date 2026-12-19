///|
let quick : Ref[@model.QuickEstimate?] = Ref(None)

///|
/// Runs the quick estimate `times` times on the built model and returns the
/// log density at the mode; the rest is read with the exports below.
#export_name("bench_quick")
pub fn run_quick(times : Int32) -> Double {
  guard prepared.val is Some(p) else { return @double.not_a_number }
  let mut found = @model.quick_estimate(p.data)
  for _ in 1..<times {
    found = @model.quick_estimate(p.data)
  }
  quick.val = Some(found)
  found.logp
}

///|
/// The evaluations of `logp_and_grad` the last `bench_quick` took.
#export_name("bench_quick_evaluations")
pub fn quick_evaluations() -> Int32 {
  guard quick.val is Some(found) else { return -1 }
  found.evaluations
}

///|
/// One coordinate of the mode the last `bench_quick` found, or NaN for an
/// index the model does not have.
#export_name("bench_quick_theta")
pub fn quick_theta(index : Int32) -> Double {
  guard quick.val is Some(found) && index >= 0 && index < found.theta.length() else {
    return @double.not_a_number
  }
  found.theta[index]
}
