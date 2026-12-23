///|
/// A model of funnel.json, the outcome model or that of a mediator, with its
/// entry of the golden.
pub struct FunnelCase {
  model : @model.Model
  golden : Json
}

///|
/// The models of funnel.json: per dataset, national then of geos, the outcome
/// model and then each mediator's (`funnel_golden` of the reference).
pub fn funnel_cases() -> Array[FunnelCase] raise {
  guard @json.parse(funnel_golden)
    is { "funnel_weekly": Array(weekly), "funnel_geo": Array(geos), .. } else {
    fail("funnel.json does not hold its two datasets")
  }
  let cases = []
  for golden in [..weekly, ..geos] {
    guard golden is { "inputs": inputs, .. } else {
      fail("a model of funnel.json without inputs")
    }
    cases.push({ model: GeoDataset::of(inputs).model(), golden, })
  }
  cases
}
