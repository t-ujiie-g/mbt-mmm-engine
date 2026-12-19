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
  let golden : PeaksGolden = @json.from_json(@json.parse(peaks_golden))
  assert_eq(golden.cases.map(c => c.name), [
    "seasonal_flat_large_0", "count_small_0", "monthly_large_0", "no_season_large_0",
    "turn_of_year", "under_two_years", "constant",
  ])
  for case_ in golden.cases {
    let kpi = FixedArray::from_array(case_.kpi)
    let p = case_.periods_per_year.floor().to_int()
    let quarter = (p / 4) | 1
    let w = if quarter > 3 { quarter } else { 3 }
    let m = @reliability.running_median(kpi, w / 2)
    assert_eq(m.length(), case_.running_median.length())
    for i, want in case_.running_median {
      assert_true(@num.within(m[i], want, 1.0e-12))
    }
    assert_eq(runs_of(kpi, case_.periods_per_year), case_.runs)
  }
}

///|
test "running_median takes the periods that exist at either end" {
  assert_eq(@reliability.running_median([5.0, 1.0, 3.0, 2.0, 4.0], 1), [
    3.0, 3.0, 2.0, 3.0, 3.0,
  ])
  assert_eq(@reliability.running_median([4.0, 1.0, 3.0], 2), [3.0, 3.0, 3.0])
  assert_eq(@reliability.running_median([], 2), [])
}

///|
test "recurring_peaks: a peak must rise in every year, and a run across the turn of the year is one" {
  // Two years of 12 periods: flat with a small wobble so that the spread is above 0.
  let base = (t : Int32) => 10.0 + 0.01 * (t * 7 % 5).to_double()
  let once = FixedArray::makei(24, t => {
    if t == 4 || t == 9 || t == 21 {
      base(t) + 5.0
    } else {
      base(t)
    }
  })
  assert_eq(runs_of(once, 12.0), [[9, 1]])
  // 24 periods a year (a window of 7): bins 23 and 0 rise in each of two years.
  let turn = FixedArray::makei(48, t => {
    if t % 24 == 23 || t % 24 == 0 {
      base(t) + 5.0
    } else {
      base(t)
    }
  })
  assert_eq(runs_of(turn, 24.0), [[23, 2]])
}

///|
test "recurring_peaks: none under two years, without a spread, or without a period in a year" {
  let rising = FixedArray::makei(23, t => t.to_double())
  assert_eq(@reliability.recurring_peaks(rising, 12.0), [])
  assert_eq(@reliability.recurring_peaks(FixedArray::make(48, 2.0), 12.0), [])
  assert_eq(@reliability.recurring_peaks(rising, 0.5), [])
  assert_eq(@reliability.PEAK_RISE, 3.0)
  assert_eq(@reliability.MAD_SCALE, 1.4826)
}

///|
/// The runs of `recurring_peaks` as [first, length] pairs.
fn runs_of(
  kpi : FixedArray[Double],
  periods_per_year : Double,
) -> Array[Array[Int32]] {
  @reliability.recurring_peaks(kpi, periods_per_year).map(run => {
    [run.first, run.length]
  })
}

///|
test "recurring_peaks: the window is a quarter of a year, and at least three periods" {
  let base = (t : Int32) => 10.0 + 0.01 * (t * 7 % 5).to_double()
  // 52 periods a year: a window of 13 lets a rise of 6 periods through, not one of 7.
  let weekly = FixedArray::makei(104, t => {
    let b = t % 52
    if (b >= 20 && b <= 25) || (b >= 35 && b <= 41) {
      base(t) + 5.0
    } else {
      base(t)
    }
  })
  assert_eq(runs_of(weekly, 52.0), [[20, 6]])
  // 12 periods a year: a window of 3 lets a rise of 1 period through, not one of 2.
  let monthly = FixedArray::makei(36, t => {
    if t % 12 == 4 || t % 12 == 5 || t % 12 == 9 {
      base(t) + 5.0
    } else {
      base(t)
    }
  })
  assert_eq(runs_of(monthly, 12.0), [[9, 1]])
  // 4 periods a year still has a window of 3.
  let quarterly = FixedArray::makei(12, t => {
    if t % 4 == 3 {
      base(t) + 5.0
    } else {
      base(t)
    }
  })
  assert_eq(runs_of(quarterly, 4.0), [[3, 1]])
}

///|
test "recurring_peaks: under two years a rise seen once a year is no peak" {
  let short = FixedArray::makei(23, t => {
    10.0 +
    0.01 * (t * 7 % 5).to_double() +
    (if t % 12 == 4 { 5.0 } else { 0.0 })
  })
  assert_eq(runs_of(short, 12.0), [])
}

///|
test "recurring_peaks: a KPI flat but for its peaks has no spread and no peak" {
  let flat = FixedArray::makei(36, t => if t % 12 == 4 { 150.0 } else { 100.0 })
  assert_eq(runs_of(flat, 12.0), [])
}

///|
test "recurring_peaks: the spread is taken about the median rise" {
  // A trend with a step pattern leaves the median rise above 0; the spread about 0 would hide the peak.
  let trend = FixedArray::makei(104, t => {
    0.25 * t.to_double() +
    (t % 4).to_double() +
    (if t % 52 == 5 { 6.0 } else { 0.0 })
  })
  assert_eq(runs_of(trend, 52.0), [[5, 1]])
}

///|
test "recurring_peaks: a rise of exactly PEAK_RISE spreads is not a peak" {
  // The rises are the values themselves (running median 0), their median 0 and spread MAD_SCALE.
  let r = @reliability.PEAK_RISE * @reliability.MAD_SCALE
  let kpi : FixedArray[Double] = [
    -1.0, 1.0, 0.0, 1.0, 0.0, r, -1.0, 1.0, 1.0, -1.0, -1.0, 0.0, 1.0, -1.0, -1.0,
    1.0, -1.0, r, -1.0, 0.0, 0.0, 1.0, -1.0, 1.0, 1.0, 0.0, 1.0, -1.0, 0.0, r, 0.0,
    -1.0, 1.0, -1.0, -1.0, -1.0,
  ]
  assert_eq(runs_of(kpi, 12.0), [])
  let above = FixedArray::makei(36, t => {
    if t % 12 == 5 {
      r + 1.0e-9
    } else {
      kpi[t]
    }
  })
  assert_eq(runs_of(above, 12.0), [[5, 1]])
}
