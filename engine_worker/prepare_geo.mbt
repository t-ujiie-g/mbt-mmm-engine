// The files with a `geo` column: their geos, their rows by geo, and the table of a geo model
// (FORMATS.md "Geography").

///|
/// The geos of column `column` of the CSV file read last, packed: the distinct
/// ones in the order they appear, then the index of each data row's. Returns the
/// number of bytes, `ERROR_PREPARE`, or `ERROR_INPUT` without such a column.
#export_name("mmm_read_geos")
pub fn read_geos(column : Int32) -> Int32 {
  guard csv.val is Some(read) && column >= 0 && column < read.rows[0].length() else {
    return ERROR_INPUT
  }
  let (names, index_of_row) = @table.read_geos(column_cells(read, column)) catch {
    error => return refused_prepare(error)
  }
  let w = @wasmio.Writer::new()
  write_strings(w, names)
  w.i32s(index_of_row)
  written_bytes(w.to_bytes())
}

///|
/// Splits the long rows of the CSV file read last by the values of column
/// `column` and the geos of column `geo_column`, from the input of `mmm_split`.
/// Returns the number of bytes, `ERROR_PREPARE`, or `ERROR_INPUT`.
#export_name("mmm_split_geos")
pub fn split_geos(column : Int32, geo_column : Int32) -> Int32 {
  guard csv.val is Some(read) &&
    column >= 0 &&
    column < read.rows[0].length() &&
    geo_column >= 0 &&
    geo_column < read.rows[0].length() else {
    return ERROR_INPUT
  }
  let n = read.rows.length() - 1
  let r = @wasmio.Reader::new(@wasmio.input_bytes())
  let days = r.i32s()
  let values = r.f64s().map(nan_to_none)
  let groups = read_groups(r)
  guard r.ok() && r.at_end() && days.length() == n && values.length() == n else {
    return ERROR_INPUT
  }
  let (names, geos, parts) = @table.split_geos(
    days,
    @table.group_keys(column_cells(read, column), groups),
    column_cells(read, geo_column),
    values,
  ) catch {
    error => return refused_prepare(error)
  }
  let w = @wasmio.Writer::new()
  write_strings(w, names)
  write_strings(w, geos)
  for part in parts {
    w.i32s(part.days)
    w.i32s(part.geos)
    w.f64s(part.values.map(v => v.unwrap_or(@double.not_a_number)))
  }
  written_bytes(w.to_bytes())
}

///|
/// The geo of each row of a source, packed as a flag and, when it is 1, the
/// geos and the index of each row's. The outer `None` is an index out of range.
fn read_geo_column(r : @wasmio.Reader) -> Array[String]?? {
  if !r.flag() {
    return Some(None)
  }
  let names = read_strings(r)
  let index_of_row = r.i32s()
  guard index_of_row.iter().all(i => i >= 0 && i < names.length()) else {
    return None
  }
  Some(Some(index_of_row.map(i => names[i])))
}

///|
fn read_strings(r : @wasmio.Reader) -> Array[String] {
  Array::makei(r.count(4), _ => r.string())
}

///|
/// The packed project of `mmm_prepare_geo`, or None when the packing is malformed.
fn read_geo_spec(r : @wasmio.Reader) -> @table.GeoSpec? {
  guard read_spec(r) is Some(spec) else { return None }
  let geos = []
  for _ in spec.sources {
    guard read_geo_column(r) is Some(column) else { return None }
    geos.push(column)
  }
  let population : @table.Population = {
    geos: read_strings(r),
    values: r.f64s().map(nan_to_none),
  }
  let groups = read_groups(r)
  let country = r.flag()
  guard r.ok() && r.at_end() else { return None }
  Some({ spec, geos, population, groups, country, })
}

///|
/// Makes the table of the packed project of the input, whose files have a `geo`
/// column, and writes it packed. Returns the number of bytes, `ERROR_PREPARE`,
/// or `ERROR_INPUT` for a malformed input.
#export_name("mmm_prepare_geo")
pub fn prepare_geo() -> Int32 {
  let r = @wasmio.Reader::new(@wasmio.input_bytes())
  guard read_geo_spec(r) is Some(spec) else { return ERROR_INPUT }
  let prepared = @table.prepare_geo(spec, max_geos=@model.MAX_GEOS) catch {
    error => return refused_prepare(error)
  }
  let w = @wasmio.Writer::new()
  write_strings(w, prepared.geos)
  w.f64s(prepared.population)
  write_strings(w, prepared.ignored_population)
  w.i32(prepared.ignored_population_count)
  w.i32(prepared.absent_geos.length())
  for absent in prepared.absent_geos {
    w.string(absent.0)
    write_strings(w, absent.1)
  }
  w.i32s(prepared.national_only)
  write_prepared(w, prepared.table)
  written_bytes(w.to_bytes())
}
