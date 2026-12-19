///|
#derive(FromJson)
priv struct ChainsCase {
  chains : Array[FixedArray[Double]]
  rhat : Double
  ess_bulk : Double
}

///|
#derive(FromJson)
priv struct ChainsCases {
  independent : ChainsCase
  autocorrelated : ChainsCase
  one_chain_shifted : ChainsCase
  ties : ChainsCase
}

///|
#derive(FromJson)
priv struct DiagnosticsGolden {
  cases : ChainsCases
}

///|
fn golden_cases() -> Array[ChainsCase] raise {
  let golden : DiagnosticsGolden = @json.from_json(
    @json.parse(@testdata.diagnostics_golden),
  )
  let cases = golden.cases
  [cases.independent, cases.autocorrelated, cases.one_chain_shifted, cases.ties]
}

///|
test "rhat agrees with the golden within 1e-10" {
  for case in golden_cases() {
    assert_true(@num.within(@diagnostics.rhat(case.chains), case.rhat, 1.0e-10))
  }
}

///|
test "ess_bulk agrees with the golden within 1e-8" {
  for case in golden_cases() {
    assert_true(
      @num.within(@diagnostics.ess_bulk(case.chains), case.ess_bulk, 1.0e-8),
    )
  }
}
