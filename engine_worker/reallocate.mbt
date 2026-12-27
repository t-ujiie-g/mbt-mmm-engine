// Budget reallocation over the pooled draws (MODEL.md "Budget reallocation").

///|
/// Reallocates the budget over the pooled draws (MODEL.md "Budget reallocation"), over the set of the
/// first `periods` values of the input, or the whole data when it is -1; `budget` NaN keeps the
/// present total, no bounds after them the default ones. Returns the number of f64s, or an `ERROR_*`.
#export_name("mmm_reallocate")
pub fn reallocate(budget : Double, steps : Int32, periods : Int32) -> Int32 {
  guard analysis() is Some({ b, draws, mediators, n_channels: c, .. }) else {
    return ERROR_INPUT
  }
  let values = @wasmio.input_f64s()
  let within = if periods == -1 { 0 } else { periods }
  guard whole_ints(values, 0, within) is Some(set) else { return ERROR_INPUT }
  let bounds = values[within:]
  guard bounds.length() == 0 || bounds.length() == 2 * c else {
    return ERROR_INPUT
  }
  let (lower, upper) = if bounds.length() == 0 {
    (None, None)
  } else {
    (
      Some(FixedArray::makei(c, i => bounds[i])),
      Some(FixedArray::makei(c, i => bounds[c + i])),
    )
  }
  let budget = if budget.is_nan() { None } else { Some(budget) }
  let found = try {
    if periods == -1 {
      @post.reallocate(
        draws,
        b.model,
        budget?,
        lower?,
        upper?,
        steps~,
        mediators~,
      )
    } else {
      @post.reallocate_periods(
        draws,
        b.model,
        b.spend,
        set,
        budget?,
        lower?,
        upper?,
        steps~,
        mediators~,
      )
    }
  } catch {
    error => return plan_error_code(error)
  }
  let out = [found.budget]
  push_all(out, found.spend_before)
  push_all(out, found.spend_after)
  for taken in found.steps_taken {
    out.push(taken.to_double())
  }
  push_all(out, found.boundary)
  for
    summaries in [
      found.contribution_before,
      found.contribution_after,
      found.roi_after,
    ] {
    summaries.each(s => put(out, s))
  }
  put(out, found.total_before)
  put(out, found.total_after)
  put(out, found.uplift)
  written(FixedArray::from_array(out))
}

///|
/// Writes the defaults of `mmm_reallocate`: how far each channel may move from
/// its present spend, as a fraction of it, and the number of steps. Returns 2.
#export_name("mmm_default_reallocation")
pub fn default_reallocation() -> Int32 {
  written([@post.REALLOCATION_RANGE, @post.REALLOCATION_STEPS.to_double()])
}
