// Names from a column of a file or a list of pairs (FORMATS.md "Column roles", "Geography"). The maps
// are looked up only: an order comes from the rows.

///|
/// The names without repeats, in the order they first appear.
fn distinct_names(names : Iter[String]) -> Array[String] {
  let out : Array[String] = []
  for name in names {
    if !out.contains(name) {
      out.push(name)
    }
  }
  out
}

///|
/// The distinct names of a column in order of appearance and the index of each row's name among
/// them. A blank name is refused as `blank`, a name past the first `most` as `too_many`, before
/// anything is made per name.
fn index_names(
  cells : Array[String],
  most~ : Int32,
  blank~ : PrepareKind,
  too_many~ : PrepareKind,
) -> (Array[String], Array[Int32]) raise PrepareError {
  let names : Array[String] = []
  let index : Map[String, Int32] = Map([])
  let index_of_row = cells.map(cell => {
    if cell == "" {
      raise refuse(blank)
    }
    match index.get(cell) {
      Some(at) => at
      None => {
        if names.length() == most {
          raise refuse(too_many)
        }
        index.set(cell, names.length())
        names.push(cell)
        names.length() - 1
      }
    }
  })
  (names, index_of_row)
}

///|
/// The name each name is put in, from pairs of the two: the first pair of a name counts, and a blank
/// target is refused as `blank`.
fn targets_of(
  pairs : Array[(String, String)],
  blank~ : PrepareKind,
) -> Map[String, String] raise PrepareError {
  let targets : Map[String, String] = Map([])
  for pair in pairs {
    let (name, target) = pair
    if target == "" {
      raise refuse(blank)
    }
    if !targets.contains(name) {
      targets.set(name, target)
    }
  }
  targets
}
