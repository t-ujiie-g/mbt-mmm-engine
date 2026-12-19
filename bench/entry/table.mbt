///|
let csv_text : Ref[String] = Ref("")

///|
let csv_read : Ref[@table.CsvTable?] = Ref(None)

///|
/// The next value of a linear congruential sequence: invented values, the same everywhere.
fn next_value(state : Ref[UInt64]) -> Int32 {
  state.val = state.val * 6364136223846793005UL + 1442695040888963407UL
  (state.val >> 33).to_int()
}

///|
/// Writes a synthetic export of an ad platform: one row a day and campaign, `columns` columns
/// (a date, a campaign, then counts, amounts with separators and a `%`), `rows` rows after the
/// header. Keeps the text for `bench_read_csv` and returns its length in code units.
#export_name("bench_make_csv")
pub fn make_csv(rows : Int32, columns : Int32, seed : Int32) -> Int32 {
  let state = Ref(seed.to_uint64() + 1UL)
  let out = StringBuilder()
  out.write_string("日付,キャンペーン")
  for c in 2..<columns {
    out.write_string(",指標")
    out.write_string(c.to_string())
  }
  out.write_char('\n')
  let campaigns = 50
  for r in 0..<rows {
    let day = 19723 + r / campaigns
    out.write_string(@table.format_day(day))
    out.write_string(",キャンペーン ")
    out.write_string((r % campaigns).to_string())
    for c in 2..<columns {
      out.write_char(',')
      let v = next_value(state) % 1000000
      match c % 3 {
        0 => out.write_string(v.to_string())
        1 => {
          out.write_string("\"¥")
          out.write_string((v / 1000).to_string())
          out.write_char(',')
          let low = (v % 1000).to_string()
          for _ in low.length()..<3 {
            out.write_char('0')
          }
          out.write_string(low)
          out.write_char('"')
        }
        _ => {
          out.write_string((v % 100).to_string())
          out.write_char('.')
          out.write_string((v / 100 % 10).to_string())
          out.write_char('%')
        }
      }
    }
    out.write_char('\n')
  }
  csv_text.val = out.to_string()
  csv_text.val.length()
}

///|
/// Reads the kept text with `read_csv` `times` times; returns the number of rows, or -1 when it
/// is refused.
#export_name("bench_read_csv")
pub fn run_read_csv(times : Int32) -> Int32 {
  csv_read.val = None
  for _ in 0..<times {
    csv_read.val = Some(@table.read_csv(csv_text.val)) catch { _ => None }
  }
  guard csv_read.val is Some(read) else { return -1 }
  read.rows.length()
}

///|
/// Reads every cell after the first two columns of the last table as a number; returns their
/// sum, or NaN when a cell is not a number.
#export_name("bench_read_numbers")
pub fn run_read_numbers() -> Double {
  guard csv_read.val is Some(read) else { return @double.not_a_number }
  let mut total = 0.0
  for r in 1..<read.rows.length() {
    let row = read.rows[r]
    for c in 2..<row.length() {
      let value = @table.read_number(row[c]) catch {
        _ => return @double.not_a_number
      }
      total += value.unwrap_or(0.0)
    }
  }
  total
}

///|
/// Reads the first column of every row of the last table as a date; returns the sum of the day
/// numbers, or -1 when a cell is not a date.
#export_name("bench_read_dates")
pub fn run_read_dates() -> Double {
  guard csv_read.val is Some(read) else { return -1.0 }
  let mut total = 0.0
  for r in 1..<read.rows.length() {
    let (_, day) = @table.read_date(read.rows[r][0]) catch { _ => return -1.0 }
    total += day.to_double()
  }
  total
}

///|
/// Drops the kept text and table, so that their memory can be collected.
#export_name("bench_drop_csv")
pub fn drop_csv() -> Unit {
  csv_text.val = ""
  csv_read.val = None
}

///|
/// The largest file `read_csv` accepts, so that the host does not repeat the number.
#export_name("bench_max_file_bytes")
pub fn max_file_bytes() -> Int32 {
  @table.MAX_FILE_BYTES
}
