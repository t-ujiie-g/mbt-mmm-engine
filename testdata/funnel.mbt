///|
/// A model of funnel.json, the outcome model or that of a mediator, with its
/// entry of the golden.
pub struct FunnelCase {
  model : @model.Model
  golden : Json
}

///|
/// The inputs of the models of a dataset of funnel.json, `funnel_weekly` (national) or `funnel_geo`:
/// the outcome model's, then each mediator's (`synthetic_funnel.funnel_inputs` of the reference).
pub fn funnel_inputs(dataset : String) -> Array[GeoDataset] raise {
  funnel_goldens(dataset).map(golden => golden.0)
}

///|
/// The models of funnel.json: per dataset, national then of geos, the outcome
/// model and then each mediator's (`funnel_golden` of the reference).
pub fn funnel_cases() -> Array[FunnelCase] raise {
  let cases = []
  for dataset in ["funnel_weekly", "funnel_geo"] {
    for entry in funnel_goldens(dataset) {
      let (inputs, golden) = entry
      cases.push({ model: inputs.model(), golden, })
    }
  }
  cases
}

///|
/// The inputs of each model of a dataset of funnel.json with its golden.
fn funnel_goldens(dataset : String) -> Array[(GeoDataset, Json)] raise {
  guard @json.parse(funnel_golden) is Object(datasets) &&
    datasets.get(dataset) is Some(Array(models)) else {
    fail("funnel.json has no \{dataset}")
  }
  let goldens = []
  for golden in models {
    guard golden is { "inputs": inputs, .. } else {
      fail("a model of funnel.json without inputs")
    }
    goldens.push((GeoDataset::of(inputs), golden))
  }
  goldens
}
