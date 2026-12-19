///|
/// A KPI more than this many robust spreads over its running median in every
/// year makes a period of the year a peak. Provisional (MODEL.md "Recurring
/// peaks of the KPI").
pub const PEAK_RISE : Double = 3.0

///|
/// The median absolute deviation times this is the standard deviation of
/// normal noise.
pub const MAD_SCALE : Double = 1.4826

///|
/// A period of the year in which the KPI rises every year: `first` is its
/// first bin (`t mod P`), `length` its number of consecutive bins. A run
/// across the turn of the year starts near `P - 1` and counts on through 0.
#derive(Eq, Debug)
pub struct PeakRun {
  first : Int32
  length : Int32
}

///|
/// The median of `y` over the periods `t - h` to `t + h` that exist, at
/// every `t`.
pub fn running_median(y : FixedArray[Double], h : Int32) -> FixedArray[Double] {
  let n = y.length()
  FixedArray::makei(n, t => {
    let first = if t - h > 0 { t - h } else { 0 }
    let last = if t + h + 1 < n { t + h + 1 } else { n }
    @num.median(FixedArray::makei(last - first, i => y[first + i]))
  })
}

///|
/// The periods of the year in which the KPI stands above its running median
/// by more than `PEAK_RISE` robust spreads in every year (MODEL.md "Recurring
/// peaks of the KPI"), as runs of consecutive bins in the order of their
/// first bins. None below two years of data or when the KPI has no spread.
pub fn recurring_peaks(
  kpi : FixedArray[Double],
  periods_per_year : Double,
) -> Array[PeakRun] {
  let t = kpi.length()
  let p = periods_in_year(periods_per_year)
  guard p >= 1 && t >= 2 * p else { return [] }
  let quarter = (p / 4) | 1
  let w = if quarter > 3 { quarter } else { 3 }
  let m = running_median(kpi, w / 2)
  let rise = FixedArray::makei(t, i => kpi[i] - m[i])
  let centre = @num.median(rise)
  let spread = MAD_SCALE *
    @num.median(FixedArray::makei(t, i => (rise[i] - centre).abs()))
  guard spread > 0.0 else { return [] }
  let peak = FixedArray::makei(p, b => {
    let mut every = true
    for i = b; i < t; i = i + p {
      if !(rise[i] > PEAK_RISE * spread) {
        every = false
      }
    }
    every
  })
  let runs : Array[PeakRun] = []
  let mut b = 0
  while b < p {
    if peak[b] {
      let first = b
      while b < p && peak[b] {
        b += 1
      }
      runs.push({ first, length: b - first, })
    } else {
      b += 1
    }
  }
  if runs.length() > 1 &&
    runs[0].first == 0 &&
    runs[runs.length() - 1].first + runs[runs.length() - 1].length == p {
    let last = runs.pop().unwrap()
    let head = runs[0]
    runs[0] = { first: last.first, length: last.length + head.length, }
    runs.sort_by_key(run => run.first)
  }
  runs
}
