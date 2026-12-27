///|
#derive(FromJson)
priv struct PeakCase {
  name : String
  kpi : Array[Double]
  periods_per_year : Double
  running_median : Array[Double]
  runs : Array[Array[Int32]]
}

///|
#derive(FromJson)
priv struct PeaksGolden {
  cases : Array[PeakCase]
}

///|
test "recurring_peaks and running_median match peaks.json: runs identical, medians within 1e-12" {
  let golden : PeaksGolden = @json.from_json(
    @json.parse(@testdata.peaks_golden),
  )
  assert_eq(golden.cases.map(c => c.name), [
    "seasonal_flat_large_0", "count_small_0", "monthly_large_0", "no_season_large_0",
    "turn_of_year", "under_two_years", "constant",
  ])
  for case_ in golden.cases {
    let kpi = FixedArray::from_array(case_.kpi)
    let p = case_.periods_per_year.floor().to_int()
    let quarter = (p / 4) | 1
    let w = if quarter > 3 { quarter } else { 3 }
    let m = running_median(kpi, w / 2, recorded_periods([], kpi.length()))
    assert_eq(m.length(), case_.running_median.length())
    for i, want in case_.running_median {
      assert_true(@num.within(m[i], want, 1.0e-12))
    }
    let runs = recurring_peaks(kpi, case_.periods_per_year).map(run => {
      [run.first, run.length]
    })
    assert_eq(runs, case_.runs)
  }
}

///|
test "running_median takes the periods that exist at either end, and the known ones alone" {
  let five : FixedArray[Double] = [5.0, 1.0, 3.0, 2.0, 4.0]
  assert_eq(running_median(five, 1, [0, 1, 2, 3, 4]), [3.0, 3.0, 2.0, 3.0, 3.0])
  assert_eq(running_median([4.0, 1.0, 3.0], 2, [0, 1, 2]), [3.0, 3.0, 3.0])
  assert_eq(running_median([], 2, []), [])
  assert_eq(running_median(five, 1, [0, 3, 4]), [5.0, 3.0, 3.0])
}
