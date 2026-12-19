///|
/// The ROI of the channels `members` taken together, per draw
/// `sum total[c] v / sum S[c]` over the members with spend, both sums from the
/// first member, summarised; not a number when no member has spend (MODEL.md
/// "Layers"). Raises when a draw does not have `data.n_params()` values.
pub fn pooled_roi(
  draws : Array[FixedArray[Double]],
  data : @model.ModelData,
  members : Array[Int32],
) -> Summary raise @model.ParamsError {
  let paid = members.filter(c => data.spend_total[c] > 0.0)
  if paid.is_empty() {
    return Summary::missing()
  }
  let mut spend = 0.0
  for c in paid {
    spend += data.spend_total[c]
  }
  let values = FixedArray::make(draws.length(), 0.0)
  for d, theta in draws {
    let params = @model.constrain(theta, data)
    let mut value = 0.0
    for c in paid {
      value += channel_total(params, data, c) * data.kpi_value
    }
    values[d] = value / spend
  }
  summarize(values)
}
