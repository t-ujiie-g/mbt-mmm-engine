// What every export shares: the input and output regions, the error codes and the helpers that
// read the input and write the output (FORMATS.md "Engine exports").

///|
/// Makes room for `bytes` of input and returns where the host writes them, or
/// -1 when they are too many.
#export_name("mmm_input")
pub fn input(bytes : Int32) -> Int32 {
  @wasmio.prepare_input(bytes)
}

///|
/// Where the output of the last call starts.
#export_name("mmm_output")
pub fn output() -> Int32 {
  @wasmio.output_addr()
}

///|
/// The input is not what the export expects: no KPI yet, series of the wrong
/// length, a value out of range.
pub const ERROR_INPUT : Int32 = -1

///|
/// The data cannot be modelled (`@model.DataError`).
pub const ERROR_DATA : Int32 = -2

///|
/// The description of the channels does not fit the data
/// (`@model.ChannelError`).
pub const ERROR_CHANNEL : Int32 = -3

///|
/// The KPI is constant or a channel's variable is zero throughout
/// (`@transform.ScaleError`).
pub const ERROR_SCALE : Int32 = -4

///|
/// A baseline that does not fit the data: too many knots or seasonal columns,
/// or a first day of the week out of range (`@transform.BaselineError`).
pub const ERROR_KNOTS : Int32 = -5

///|
/// The output does not fit in memory.
pub const ERROR_OUTPUT : Int32 = -6

///|
/// A plan the engine refuses: bounds or a budget of a reallocation
/// (`@post.ReallocationError`), a forecast's plan (`@post.PlanError`). `plan_error_code` gives it.
pub const ERROR_PLAN : Int32 = -7

///|
/// A file was refused by the CSV reader (`@table.CsvError`); its kind and
/// line are read with `mmm_error_detail`.
pub const ERROR_CSV : Int32 = -8

///|
/// A table cannot be made from the sources (`@table.PrepareError`); its kind,
/// source and days are read with `mmm_error_detail`.
pub const ERROR_PREPARE : Int32 = -9

///|
/// A national control of a geo model asked for per capita
/// (`@model.NationalPerCapita`).
pub const ERROR_NATIONAL_PER_CAPITA : Int32 = -10

///|
/// The code of what `@post` refuses in a plan, a span, a set of periods or a reallocation.
fn plan_error_code(error : Error) -> Int32 {
  match error {
    @post.Horizon(..)
    | @post.ControlPlan(..)
    | @post.MediaPlan(..)
    | @post.FrequencyPlan(..)
    | @post.BaseColumns(..)
    | @post.ActualKpi
    | @post.Segment(..)
    | @post.EventLength(..)
    | @post.PeriodSet(..)
    | @post.Multiplier(..)
    | @post.BoundsLength(..)
    | @post.Bounds(..)
    | @post.Budget
    | @post.Steps(..) => ERROR_PLAN
    _ => ERROR_INPUT
  }
}

///|
/// The packed detail of the last `ERROR_CSV` or `ERROR_PREPARE`.
let detail : Ref[Bytes] = Ref(b"")

///|
/// Writes the detail of the last `ERROR_CSV` or `ERROR_PREPARE` (FORMATS.md
/// "Engine exports") and returns its number of bytes, 0 when there is none.
#export_name("mmm_error_detail")
pub fn error_detail() -> Int32 {
  written_bytes(detail.val)
}

///|
/// Keeps the detail of `error` for `mmm_error_detail` and returns `ERROR_CSV`.
fn refused_csv(error : @table.CsvError) -> Int32 {
  let w = @wasmio.Writer::new()
  w.string(error.kind())
  w.i32(error.row())
  detail.val = w.to_bytes()
  ERROR_CSV
}

///|
/// Keeps the detail of `error` for `mmm_error_detail` and returns
/// `ERROR_PREPARE`.
fn refused_prepare(error : @table.PrepareError) -> Int32 {
  let w = @wasmio.Writer::new()
  w.string(error.kind().name())
  w.string(error.source())
  w.i32(error.count())
  w.i32s(error.days())
  write_strings(w, error.geos())
  detail.val = w.to_bytes()
  ERROR_PREPARE
}

///|
/// Reads a packed list of strings.
fn read_strings(r : @wasmio.Reader) -> Array[String] {
  Array::makei(r.count(4), _ => r.string())
}

///|
/// Writes a packed list of strings.
fn write_strings(w : @wasmio.Writer, strings : Array[String]) -> Unit {
  w.i32(strings.length())
  strings.each(s => w.string(s))
}

///|
/// Writes `values` as the output: their number, or `ERROR_OUTPUT`.
fn written(values : FixedArray[Double]) -> Int32 {
  let n = @wasmio.write_f64s(values)
  if n < 0 {
    ERROR_OUTPUT
  } else {
    n
  }
}

///|
/// Writes `bytes` as the output: their number, or `ERROR_OUTPUT`.
fn written_bytes(bytes : Bytes) -> Int32 {
  let n = @wasmio.write_bytes(bytes)
  if n < 0 {
    ERROR_OUTPUT
  } else {
    n
  }
}

///|
/// Appends `s` to `out` as 4 f64s: mean, 5%, 50% and 95% points.
fn put(out : Array[Double], s : @post.Summary) -> Unit {
  out.push(s.mean)
  out.push(s.q05)
  out.push(s.q50)
  out.push(s.q95)
}

///|
fn push_all(out : Array[Double], values : FixedArray[Double]) -> Unit {
  for value in values {
    out.push(value)
  }
}

///|
/// The seed `high * 2^32 + low` that the host passes as two halves.
fn seed_of(high : Int32, low : Int32) -> UInt64 {
  (high.reinterpret_as_uint().to_uint64() << 32) |
  low.reinterpret_as_uint().to_uint64()
}

///|
/// A value of a packed series: NaN stands for a blank.
fn nan_to_none(v : Double) -> Double? {
  if v.is_nan() {
    None
  } else {
    Some(v)
  }
}

///|
/// The smallest and largest values an `Int32` holds, as doubles.
const INT32_MIN : Double = -2147483648.0

///|
const INT32_MAX : Double = 2147483647.0

///|
/// The most periods a year may have: the data is compared with two years, counted in an `Int32`.
const MAX_PERIODS_PER_YEAR : Double = 1073741823.0

///|
/// Whether a year may have `periods` periods; not when it is NaN.
fn is_year(periods : Double) -> Bool {
  periods >= 1.0 && periods <= MAX_PERIODS_PER_YEAR
}

///|
/// The most f64s a baseline or the draws of a plan may take, 1 GiB: computing holds copies of them,
/// and a browser gives a wasm instance a few GiB.
const MAX_WORKING_VALUES : Int64 = 134217728L

///|
/// Whether `v` is a whole number that an `Int32` holds.
fn is_whole(v : Double) -> Bool {
  v.is_finite() && v.floor() == v && v >= INT32_MIN && v <= INT32_MAX
}

///|
/// The `count` values from `values[from]` as whole numbers that an `Int32` holds; None when one is
/// not or there are fewer.
fn whole_ints(
  values : FixedArray[Double],
  from : Int32,
  count : Int32,
) -> Array[Int32]? {
  guard count >= 0 && count <= values.length() - from else { return None }
  let out = []
  for j in from..<(from + count) {
    guard is_whole(values[j]) else { return None }
    out.push(values[j].to_int())
  }
  Some(out)
}

///|
/// The pairs of whole numbers (first, count) from `values[from]` to its end: a
/// segment, a span or a declared period each. None for an odd number of values
/// left or one that is not a whole number an `Int32` holds.
fn pairs_of(
  values : FixedArray[Double],
  from : Int32,
) -> Array[(Int32, Int32)]? {
  let n = values.length() - from
  guard n >= 0 && n % 2 == 0 else { return None }
  let out = []
  for j in 0..<(n / 2) {
    let a = values[from + 2 * j]
    let b = values[from + 2 * j + 1]
    guard is_whole(a) && is_whole(b) else { return None }
    out.push((a.to_int(), b.to_int()))
  }
  Some(out)
}
