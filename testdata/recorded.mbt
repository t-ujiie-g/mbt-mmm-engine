///|
/// A dataset of recorded.json, a KPI with periods without a record, and its model;
/// `golden` is the whole file.
pub struct RecordedCase {
  dataset : Dataset
  model : @model.Model
  golden : Json
}

///|
/// The two datasets of recorded.json (`gapped_datasets` of the reference).
pub fn recorded_cases() -> Array[RecordedCase] raise {
  let (golden, recorded) = recorded_file()
  let cases = []
  for text in [weekly_3ch_fixture, weekly_mixed_fixture] {
    let dataset = Dataset::parse(text).with_gaps(recorded)
    cases.push({ dataset, model: National(dataset.fixture_model()), golden, })
  }
  cases
}

///|
/// The dataset's entry of `section` of recorded.json.
pub fn RecordedCase::entry(self : RecordedCase, section : String) -> Json raise {
  guard self.golden is Object(sections) &&
    sections.get(section) is Some(Object(datasets)) &&
    datasets.get(self.dataset.name) is Some(entry) else {
    fail("recorded.json has no \{section} of \{self.dataset.name}")
  }
  entry
}

///|
/// The inputs of the models of the full funnel of recorded.json, only the outcome
/// model's without a record, and its entry.
pub fn recorded_funnel() -> (Array[GeoDataset], Json) raise {
  let (golden, recorded) = recorded_file()
  guard golden is { "funnel": funnel, .. } else {
    fail("recorded.json has no funnel")
  }
  let inputs = funnel_inputs("funnel_weekly").mapi((j, its) => {
    if j == 0 {
      its.with_gaps(recorded)
    } else {
      its
    }
  })
  (inputs, funnel)
}

///|
/// `geo_small` without the KPI of the periods recorded.json names for it, and its entry.
pub fn recorded_geo() -> (GeoDataset, Json) raise {
  let (golden, _) = recorded_file()
  guard golden is { "geo": { "recorded": recorded, .. } as entry, .. } else {
    fail("recorded.json has no geo")
  }
  let recorded : FixedArray[Bool] = @json.from_json(recorded)
  (GeoDataset::parse(geo_small_fixture).with_gaps(recorded), entry)
}

///|
/// recorded.json and which periods of its datasets have a KPI.
fn recorded_file() -> (Json, FixedArray[Bool]) raise {
  let golden = @json.parse(recorded_golden)
  guard golden is { "recorded": recorded, .. } else {
    fail("recorded.json has no recorded")
  }
  (golden, @json.from_json(recorded))
}
