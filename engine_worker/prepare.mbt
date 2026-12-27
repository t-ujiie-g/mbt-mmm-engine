// The model's table made from the sources of a project (FORMATS.md "Data preparation").

///|
/// The sources, channels, controls and intervals packed in the input
/// (FORMATS.md "Engine exports"), or None when the packing is malformed; what
/// follows them is left to the caller.
fn read_spec(r : @wasmio.Reader) -> @table.Spec? {
  // The smallest packed size of each item bounds its count.
  let sources = []
  for _ in 0..<r.count(14) {
    let name = r.string()
    guard role_of(r.u8()) is Some(role) &&
      granularity_of(r.u8()) is Some(granularity) else {
      return None
    }
    let days = r.i32s()
    let values = r.f64s().map(nan_to_none)
    sources.push(@table.Source::{ name, role, granularity, days, values, })
  }
  let channels = Array::makei(r.count(19), _ => @table.ChannelSpec::{
    name: r.string(),
    spend: read_strings(r),
    media: read_strings(r),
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
  let mediators = Array::makei(r.count(5), _ => @table.MediatorSpec::{
    source: r.string(),
    moved_by: if r.flag() {
      Some(read_strings(r))
    } else {
      None
    },
  })
  let intervals = Array::makei(r.count(8), _ => {
    let name = r.string()
    let ranges = Array::makei(r.count(8), _ => (r.i32(), r.i32()))
    @table.Interval::{ name, ranges, }
  })
  let kpi_outcome = r.flag()
  let daily = r.flag()
  guard r.ok() else { return None }
  Some({
    sources,
    channels,
    controls,
    mediators,
    intervals,
    kpi_outcome,
    daily,
  })
}

///|
/// Makes the model's table from the packed `Spec` of the input and writes it
/// packed. Returns the number of bytes, `ERROR_PREPARE`, `ERROR_INPUT` for a
/// malformed input, or `ERROR_OUTPUT` for a table too large to hand over.
#export_name("mmm_prepare")
pub fn prepare() -> Int32 {
  let r = @wasmio.Reader::new(@wasmio.input_bytes())
  guard read_spec(r) is Some(spec) && r.at_end() else { return ERROR_INPUT }
  let table = @table.prepare(spec) catch {
    error => return refused_prepare(error)
  }
  guard output_fits(table) else { return ERROR_OUTPUT }
  let w = @wasmio.Writer::new()
  write_prepared(w, table)
  written_bytes(w.to_bytes())
}

///|
/// Whether the output can hold the series of `p`: a `Writer` that outgrows its buffer traps.
fn output_fits(p : @table.Prepared) -> Bool {
  let mut values = 0L
  let add = (n : Int32) => values += n.to_int64()
  for c in p.channels {
    add(2 * c.spend.length() + c.media.length() + 2 * c.media_history.length())
  }
  p.controls.each(c => add(c.values.length()))
  p.mediators.each(m => add(m.values.length() + m.history.length()))
  values <= MAX_WORKING_VALUES / 4L
}

///|
/// Writes the prepared table packed (FORMATS.md "Engine exports").
fn write_prepared(w : @wasmio.Writer, p : @table.Prepared) -> Unit {
  w.u8(granularity_code(p.period))
  w.f64(p.periods_per_year)
  w.i32s(p.starts)
  w.f64s(p.kpi)
  w.i32(p.recorded.length())
  p.recorded.each(known => w.flag(known))
  w.i32(p.gaps.length())
  for gap in p.gaps {
    w.i32(gap.0)
    w.i32(gap.1)
  }
  w.i32(p.channels.length())
  for c in p.channels {
    w.string(c.name)
    w.u8(if c.variable is ReachFrequency { 1 } else { 0 })
    w.u8(if c.effect is Share { 1 } else { 0 })
    w.f64s(c.spend)
    w.f64s(c.media)
    w.f64s(c.media_history)
    match (c.frequency, c.frequency_history) {
      (Some(values), Some(history)) => {
        w.flag(true)
        w.f64s(values)
        w.f64s(history)
      }
      _ => w.flag(false)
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
  w.i32(p.mediators.length())
  for m in p.mediators {
    w.string(m.name)
    w.f64s(m.values)
    w.f64s(m.history)
    write_strings(w, m.moved_by)
  }
  write_strings(w, p.left_out)
  w.i32(p.dropped_days.length())
  for dropped in p.dropped_days {
    w.string(dropped.0)
    w.i32(dropped.1)
  }
  write_strings(w, p.spread)
  w.i32(p.overlap_days.length())
  for overlap in p.overlap_days {
    w.string(overlap.0)
    w.u8(role_code(overlap.1))
    w.i32(overlap.2)
  }
}
