///|
/// The ROI of the channels `members` taken together, over those with spend and through the
/// `mediators` too, summarised; not a number when none has spend (MODEL.md "Layers"). Raises as
/// `results` does; a member that is not a channel aborts.
pub fn pooled_roi(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  members : Array[Int32],
  mediators~ : Array[Mediator] = [],
) -> Summary raise {
  let funnel = Funnel::new(draws, model, mediators)
  let { spend_total, kpi_value, .. } = funnel.sources[0].spec
  let paid = members.filter(c => spend_total[c] > 0.0)
  if paid.is_empty() {
    return Summary::missing()
  }
  let mut spend = 0.0
  for c in paid {
    spend += spend_total[c]
  }
  let values = FixedArray::make(draws.length(), 0.0)
  for d in 0..<draws.length() {
    let draw = funnel.draw(d)
    let mut value = 0.0
    for c in paid {
      value += draw.channel_total(c) * kpi_value
    }
    values[d] = value / spend
  }
  summarize(values)
}
