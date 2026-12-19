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
