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
/// How far the running median of a KPI of `p` periods a year reaches to each side: half of a quarter.
fn half_window(p : Int32) -> Int32 {
  let quarter = (p / 4) | 1
  (if quarter > 3 { quarter } else { 3 }) / 2
}

///|
/// The median of `y` over the periods `known` among `t - h` to `t + h`, at
/// every `t` of `known`, which is in order.
fn running_median(
  y : FixedArray[Double],
  h : Int32,
  known : Array[Int32],
) -> FixedArray[Double] {
  let mut first = 0
  let mut last = 0
  FixedArray::makei(known.length(), k => {
    while known[first] < known[k] - h {
      first += 1
    }
    while last < known.length() && known[last] <= known[k] + h {
      last += 1
    }
    @num.median(FixedArray::makei(last - first, i => y[known[first + i]]))
  })
}

///|
/// The runs of bins of the year in which the KPI stands more than `PEAK_RISE` robust spreads above its
/// running median in every recorded period, two at least (MODEL.md "Recurring peaks of the KPI").
/// None below two years of data or when the KPI has no spread.
pub fn recurring_peaks(
  kpi : FixedArray[Double],
  periods_per_year : Double,
  recorded~ : FixedArray[Bool] = [],
) -> Array[PeakRun] {
  let t = kpi.length()
  let p = periods_in_year(periods_per_year)
  guard p >= 1 && t >= 2 * p else { return [] }
  let known = recorded_periods(recorded, t)
  guard !known.is_empty() else { return [] }
  let m = running_median(kpi, half_window(p), known)
  let rise = FixedArray::makei(known.length(), k => kpi[known[k]] - m[k])
  let centre = @num.median(rise)
  let spread = MAD_SCALE * @num.median(rise.map(r => (r - centre).abs()))
  guard spread > 0.0 else { return [] }
  let of_bin = FixedArray::make(p, 0)
  let rising = FixedArray::make(p, 0)
  for k, at in known {
    of_bin[at % p] += 1
    if rise[k] > PEAK_RISE * spread {
      rising[at % p] += 1
    }
  }
  let peak = FixedArray::makei(p, b => of_bin[b] >= 2 && rising[b] == of_bin[b])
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
