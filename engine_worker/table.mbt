///|
/// A file was refused by the CSV reader (`@table.CsvError`); its kind and
/// line are read with `mmm_error_detail`.
pub const ERROR_CSV : Int32 = -8

///|
/// A table cannot be made from the sources (`@table.PrepareError`); its kind,
/// source and days are read with `mmm_error_detail`.
pub const ERROR_PREPARE : Int32 = -9

///|
/// The CSV file read last: its rows, the header first.
let csv : Ref[@table.CsvTable?] = Ref(None)

///|
/// The packed detail of the last `ERROR_CSV` or `ERROR_PREPARE`.
let detail : Ref[Bytes] = Ref(b"")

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
/// Writes the detail of the last `ERROR_CSV` or `ERROR_PREPARE` (FORMATS.md
/// "Engine exports") and returns its number of bytes, 0 when there is none.
#export_name("mmm_error_detail")
pub fn error_detail() -> Int32 {
  written_bytes(detail.val)
}

///|
fn refused_csv(error : @table.CsvError) -> Int32 {
  let w = @wasmio.Writer::new()
  w.string(error.kind())
  w.i32(error.row())
  detail.val = w.to_bytes()
  ERROR_CSV
}

///|
fn refused_prepare(error : @table.PrepareError) -> Int32 {
  let w = @wasmio.Writer::new()
  w.string(error.kind().name())
  w.string(error.source())
  w.i32(error.count())
  w.i32s(error.days())
  detail.val = w.to_bytes()
  ERROR_PREPARE
}

///|
/// Reads the input, the UTF-8 text of a file, as CSV (FORMATS.md "Input
/// files") and keeps its rows; `delimiter` is 0 to detect it, or the code
/// point of a comma, a tab or a semicolon. Writes 6 f64s: the delimiter's
/// code point, the rows with the header, the cells of the header, then the
/// lines skipped, the rows padded and the rows trimmed. Returns 6, or
/// `ERROR_CSV`, or `ERROR_INPUT` for text that is not UTF-8.
#export_name("mmm_read_csv")
pub fn read_csv(delimiter : Int32) -> Int32 {
  csv.val = None
  guard @wasmio.input_length() <= @table.MAX_FILE_BYTES else {
    return refused_csv(TooLarge)
  }
  let text = @utf8.decode(@wasmio.input_bytes()) catch {
    _ => return ERROR_INPUT
  }
  let read = try {
    if delimiter == 0 {
      @table.read_csv(text)
    } else {
      guard delimiter is (0x09 | 0x2C | 0x3B) else { return ERROR_INPUT }
      @table.read_csv(text, delimiter=delimiter.unsafe_to_char())
    }
  } catch {
    error => return refused_csv(error)
  }
  csv.val = Some(read)
  written([
    read.delimiter.to_int().to_double(),
    read.rows.length().to_double(),
    read.rows[0].length().to_double(),
    read.skipped_lines.to_double(),
    read.padded_rows.to_double(),
    read.trimmed_rows.to_double(),
  ])
}

///|
/// Forgets the CSV file read last.
#export_name("mmm_drop_csv")
pub fn drop_csv() -> Unit {
  csv.val = None
}

///|
/// Writes `count` rows of the CSV file read last from row `first` (the
/// header is row 0), fewer at its end: the number of rows, then per row its
/// number of cells and the cells, as strings. Returns the number of bytes,
/// or `ERROR_INPUT` without a file or for a `first` outside its rows.
#export_name("mmm_csv_rows")
pub fn csv_rows(first : Int32, count : Int32) -> Int32 {
  guard csv.val is Some(read) &&
    first >= 0 &&
    first < read.rows.length() &&
    count >= 0 else {
    return ERROR_INPUT
  }
  let last = if count > read.rows.length() - first {
    read.rows.length()
  } else {
    first + count
  }
  let w = @wasmio.Writer::new()
  w.i32(last - first)
  for r in first..<last {
    let row = read.rows[r]
    w.i32(row.length())
    for cell in row {
      w.string(cell)
    }
  }
  written_bytes(w.to_bytes())
}

///|
/// Appends the rows a column reports and the number of all of them.
fn put_bad(
  out : Array[Double],
  bad_count : Int32,
  bad_rows : Array[Int32],
) -> Unit {
  out.push(bad_count.to_double())
  out.push(bad_rows.length().to_double())
  for r in bad_rows {
    out.push(r.to_double())
  }
}

///|
/// Reads column `column` of the CSV file read last as numbers (FORMATS.md
/// "Input files"). Writes the number of data rows `n`, the `n` values (NaN
/// for a blank cell or one that is not a number), the number of cells that
/// are not numbers, the number of those reported and their rows. Returns
/// the number of f64s, or `ERROR_INPUT` without a file or such a column.
#export_name("mmm_read_numbers")
pub fn read_numbers(column : Int32) -> Int32 {
  guard csv.val is Some(read) else { return ERROR_INPUT }
  let found = @table.read_number_column(read.rows, column) catch {
    _ => return ERROR_INPUT
  }
  let out = [found.values.length().to_double()]
  for v in found.values {
    out.push(v.unwrap_or(@double.not_a_number))
  }
  put_bad(out, found.bad_count, found.bad_rows)
  written(FixedArray::from_array(out))
}

///|
fn granularity_code(g : @table.Granularity) -> Int32 {
  match g {
    Daily => 0
    Weekly => 1
    Monthly => 2
  }
}

///|
/// Reads column `column` of the CSV file read last as dates (FORMATS.md
/// "Input files"). Writes the number of data rows `n`, the `n` kinds (0 a
/// day, 1 a month), the `n` dates as days since 1970-01-01, the number of
/// cells that are not dates, the number of those reported and their rows,
/// then the granularity of the column (0 days, 1 weeks, 2 months; -1 when a
/// cell is not a date or the column mixes days and months). Returns the
/// number of f64s, or `ERROR_INPUT` without a file or such a column.
#export_name("mmm_read_dates")
pub fn read_dates(column : Int32) -> Int32 {
  guard csv.val is Some(read) else { return ERROR_INPUT }
  let found = @table.read_date_column(read.rows, column) catch {
    _ => return ERROR_INPUT
  }
  let out = [found.days.length().to_double()]
  for kind in found.kinds {
    out.push(if kind is Month { 1.0 } else { 0.0 })
  }
  for day in found.days {
    out.push(day.to_double())
  }
  put_bad(out, found.bad_count, found.bad_rows)
  let granularity = if found.bad_count > 0 {
    -1
  } else {
    granularity_code(@table.detect_granularity(found.kinds, found.days)) catch {
      _ => -1
    }
  }
  out.push(granularity.to_double())
  written(FixedArray::from_array(out))
}

///|
/// Splits the long rows of the CSV file read last by the values of its
/// column `column` (FORMATS.md "Column roles", `split`). The input is packed:
/// the `n` days of the data rows, the `n` values of one numeric column (NaN
/// for a blank), then the groups, pairs of a value of the column and the
/// channel it is put in (`group_keys`). Writes the names of the channels in
/// the order they first appear, the days in ascending order, then one series
/// of values per name (FORMATS.md "Engine exports"). Returns the number of
/// bytes, `ERROR_PREPARE`, or `ERROR_INPUT` without a file or for input that
/// does not match its rows.
#export_name("mmm_split")
pub fn split(column : Int32) -> Int32 {
  guard csv.val is Some(read) && column >= 0 && column < read.rows[0].length() else {
    return ERROR_INPUT
  }
  let n = read.rows.length() - 1
  let r = @wasmio.Reader::new(@wasmio.input_bytes())
  let days = r.i32s()
  let values = r.f64s().map(v => if v.is_nan() { None } else { Some(v) })
  // The smallest packed size of a pair of strings bounds their count.
  let groups = Array::makei(r.count(8), _ => (r.string(), r.string()))
  guard r.ok() && r.at_end() && days.length() == n && values.length() == n else {
    return ERROR_INPUT
  }
  let cells = Array::makei(n, row => read.rows[row + 1][column])
  let (names, sorted, series) = @table.split_sum(
    days,
    @table.group_keys(cells, groups),
    values,
  ) catch {
    error => return refused_prepare(error)
  }
  let w = @wasmio.Writer::new()
  w.i32(names.length())
  for name in names {
    w.string(name)
  }
  w.i32s(sorted)
  for values in series {
    w.f64s(values)
  }
  written_bytes(w.to_bytes())
}

///|
/// The distinct values of column `column` of the CSV file read last, each
/// with the sum of one numeric column over its rows (`split_values`): what a
/// screen lists to group the values into channels. The input is packed: the
/// `n` values of the numeric column (NaN for a blank). Writes the names in
/// the order they first appear, then their totals. Returns the number of
/// bytes, `ERROR_PREPARE`, or `ERROR_INPUT` without a file or for input that
/// does not match its rows.
#export_name("mmm_split_values")
pub fn split_values(column : Int32) -> Int32 {
  guard csv.val is Some(read) && column >= 0 && column < read.rows[0].length() else {
    return ERROR_INPUT
  }
  let n = read.rows.length() - 1
  let r = @wasmio.Reader::new(@wasmio.input_bytes())
  let values = r.f64s().map(v => if v.is_nan() { None } else { Some(v) })
  guard r.ok() && r.at_end() && values.length() == n else { return ERROR_INPUT }
  let cells = Array::makei(n, row => read.rows[row + 1][column])
  let (names, totals) = @table.split_values(cells, values) catch {
    error => return refused_prepare(error)
  }
  let w = @wasmio.Writer::new()
  w.i32(names.length())
  for name in names {
    w.string(name)
  }
  w.f64s(FixedArray::from_array(totals))
  written_bytes(w.to_bytes())
}

///|
/// The sources, channels, controls and intervals packed in the input
/// (FORMATS.md "Engine exports"), or None when the packing is malformed.
fn read_spec(r : @wasmio.Reader) -> @table.Spec? {
  let role_of = (code : Int32) => {
    match code {
      0 => Some(@table.Kpi)
      1 => Some(Spend)
      2 => Some(Media)
      3 => Some(Reach)
      4 => Some(Frequency)
      5 => Some(Control)
      _ => None
    }
  }
  let granularity_of = (code : Int32) => {
    match code {
      0 => Some(@table.Daily)
      1 => Some(Weekly)
      2 => Some(Monthly)
      _ => None
    }
  }
  // The smallest packed size of each item bounds its count.
  let sources = []
  for _ in 0..<r.count(14) {
    let name = r.string()
    guard role_of(r.u8()) is Some(role) &&
      granularity_of(r.u8()) is Some(granularity) else {
      return None
    }
    let days = r.i32s()
    let values = r.f64s().map(v => if v.is_nan() { None } else { Some(v) })
    sources.push(@table.Source::{ name, role, granularity, days, values, })
  }
  let channels = Array::makei(r.count(19), _ => @table.ChannelSpec::{
    name: r.string(),
    spend: Array::makei(r.count(4), _ => r.string()),
    media: Array::makei(r.count(4), _ => r.string()),
    reach: r.option_string(),
    frequency: r.option_string(),
    kind: r.string(),
    outcome: r.flag(),
  })
  let controls = Array::makei(r.count(6), _ => @table.ControlSpec::{
    source: r.string(),
    mean: r.flag(),
    search_volume: r.flag(),
  })
  let intervals = Array::makei(r.count(8), _ => {
    let name = r.string()
    let ranges = Array::makei(r.count(8), _ => (r.i32(), r.i32()))
    @table.Interval::{ name, ranges, }
  })
  let kpi_outcome = r.flag()
  let daily = r.flag()
  guard r.ok() && r.at_end() else { return None }
  Some({ sources, channels, controls, intervals, kpi_outcome, daily, })
}

///|
/// The code of a flag from the inputs in the prepared table (FORMATS.md
/// "Engine exports").
fn input_flag_code(flag : @table.InputFlag) -> Int32 {
  match flag {
    ReportedOutcome => 0
    NoSearchVolume => 1
    DemandHarvesting => 2
    ReportedKpi => 3
  }
}

///|
/// Makes the model's table from the sources of a project (FORMATS.md "Data
/// preparation"). The input is the packed `Spec` and the output the packed
/// prepared table, both in the layouts of FORMATS.md "Engine exports".
/// Returns the number of bytes, `ERROR_PREPARE`, or `ERROR_INPUT` for a
/// malformed input.
#export_name("mmm_prepare")
pub fn prepare() -> Int32 {
  guard read_spec(@wasmio.Reader::new(@wasmio.input_bytes())) is Some(spec) else {
    return ERROR_INPUT
  }
  let p = @table.prepare(spec) catch { error => return refused_prepare(error) }
  let w = @wasmio.Writer::new()
  w.u8(granularity_code(p.period))
  w.f64(p.periods_per_year)
  w.i32s(p.starts)
  w.f64s(p.kpi)
  w.i32(p.channels.length())
  for c in p.channels {
    w.string(c.name)
    w.u8(if c.variable is ReachFrequency { 1 } else { 0 })
    w.u8(if c.effect is Share { 1 } else { 0 })
    w.f64s(c.spend)
    w.f64s(c.media)
    match c.frequency {
      Some(values) => {
        w.flag(true)
        w.f64s(values)
      }
      None => w.flag(false)
    }
    w.i32(c.flags.length())
    for flag in c.flags {
      w.u8(input_flag_code(flag))
    }
    w.i32s(c.delivery_without_spend)
    w.i32s(c.spend_without_delivery)
  }
  w.i32(p.controls.length())
  for c in p.controls {
    w.string(c.name)
    w.f64s(c.values)
  }
  w.i32(p.left_out.length())
  p.left_out.each(name => w.string(name))
  w.i32(p.dropped_days.length())
  for dropped in p.dropped_days {
    w.string(dropped.0)
    w.i32(dropped.1)
  }
  w.i32(p.spread.length())
  p.spread.each(name => w.string(name))
  w.i32(p.overlap_days.length())
  for overlap in p.overlap_days {
    w.string(overlap.0)
    w.u8(if overlap.1 is Media { 2 } else { 1 })
    w.i32(overlap.2)
  }
  written_bytes(w.to_bytes())
}

///|
/// Writes the limits the engine holds inputs and runs to, for the messages of
/// a page (FORMATS.md "Engine exports"), as 25 f64s: the CSV reader's largest
/// file in bytes, rows, columns, field length and cells; the first and last
/// year of a date; the fewest periods of a table; the most channels a file is
/// split into; the reliability labels' fewest active periods, the interval
/// ratios above which a label is medium and low, the share of divergent
/// transitions from which a run is low, and the fewest data points per
/// effect; the most values a split column may have to be listed; the
/// calendar share of `seasonal_overlap` and the median contribution share of
/// `small_effect`; the days of an event's pace, the most check windows, their
/// band, the check windows off for low, the periods of a year of days and the
/// widest check window that can tell; the correlation with the KPI of a
/// KPI-like control; the change of an event's multiplier from which a control
/// moved with it. Returns 25.
#export_name("mmm_limits")
pub fn limits() -> Int32 {
  written([
    @table.MAX_FILE_BYTES.to_double(),
    @table.MAX_ROWS.to_double(),
    @table.MAX_COLUMNS.to_double(),
    @table.MAX_FIELD_LENGTH.to_double(),
    @table.MAX_CELLS.to_double(),
    @table.MIN_YEAR.to_double(),
    @table.MAX_YEAR.to_double(),
    @table.MIN_PERIODS.to_double(),
    @table.MAX_SPLIT_CHANNELS.to_double(),
    @reliability.MIN_ACTIVE_PERIODS.to_double(),
    @reliability.INTERVAL_MEDIUM,
    @reliability.INTERVAL_LOW,
    @reliability.MAX_DIVERGENT_SHARE,
    @reliability.RATIO_LOW,
    @table.MAX_SPLIT_VALUES.to_double(),
    @reliability.SEASON_OVERLAP,
    @reliability.MIN_EFFECT_SHARE,
    @post.EVENT_PACE_DAYS.to_double(),
    @post.EVENT_CHECKS.to_double(),
    @reliability.EVENT_CHECK_BAND,
    @reliability.EVENT_CHECKS_LOW.to_double(),
    @table.DAYS_PER_YEAR,
    @reliability.EVENT_CHECK_WIDTH,
    @reliability.KPI_LIKE_CORRELATION,
    @reliability.EVENT_USUAL_CHANGE,
  ])
}
