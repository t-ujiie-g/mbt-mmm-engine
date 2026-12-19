// Budget reallocation over the pooled draws (MODEL.md "Budget reallocation").

///|
/// Reallocates the budget over the pooled draws (MODEL.md "Budget
/// reallocation"); `budget` NaN keeps the present total, an empty input the
/// default bounds. Returns the number of f64s, or a negative `ERROR_*`.
#export_name("mmm_reallocate")
pub fn reallocate(budget : Double, steps : Int32) -> Int32 {
  guard inputs.data is Some(data) && pooled.length() > 0 else {
    return ERROR_INPUT
  }
  let bounds = @wasmio.input_f64s()
  let c = data.n_channels()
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
  let found = @post.reallocate(
    pooled_draws(),
    data,
    budget?=if budget.is_nan() { None } else { Some(budget) },
    lower?,
    upper?,
    steps~,
  ) catch {
    @post.BoundsLength(..)
    | @post.Bounds(..)
    | @post.Budget
    | @post.Steps(..) => return ERROR_PLAN
    _ => return ERROR_INPUT
  }
  let out = [found.budget]
  push_all(out, found.spend_before)
  push_all(out, found.spend_after)
  for taken in found.steps_taken {
    out.push(taken.to_double())
  }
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
