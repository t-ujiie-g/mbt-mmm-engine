///|
/// The ROI of the channels `members` taken together, per draw `sum total[c] v / sum S[c]` over the
/// members with spend, both sums from the first member, summarised; not a number when no member
/// has spend (MODEL.md "Layers"). Raises when a draw does not have `model.n_params()` values.
pub fn pooled_roi(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  members : Array[Int32],
) -> Summary raise @model.ParamsError {
  let source = Source::new(model)
  let { spend_total, kpi_value, .. } = source.scales
  let paid = members.filter(c => spend_total[c] > 0.0)
  if paid.is_empty() {
    return Summary::missing()
  }
  let mut spend = 0.0
  for c in paid {
    spend += spend_total[c]
  }
  let values = FixedArray::make(draws.length(), 0.0)
  for d, theta in draws {
    let draw = source.draw(theta)
    let mut value = 0.0
    for c in paid {
      value += draw.channel_total(c) * kpi_value
    }
    values[d] = value / spend
  }
  summarize(values)
}
