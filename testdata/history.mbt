///|
/// The weeks of a dataset of history.json that lose their KPI, `HISTORY_WEEKS`
/// of the reference.
let history_weeks : Int32 = 10

///|
/// A dataset of history.json with media before the KPI: its model, its series
/// (those of the country for geos, `media` in the periods of the KPI) and its
/// entry of the golden.
pub struct HistoryCase {
  model : @model.Model
  kpi : FixedArray[Double]
  spend : Array[FixedArray[Double]]
  media : Array[FixedArray[Double]]
  controls : Array[@model.GeoSeries]
  golden : Json
}

///|
/// The cases of history.json: two national datasets, then two of geos whose
/// first control is per capita (`history_dataset` of the reference).
pub fn history_cases() -> Array[HistoryCase] raise {
  guard @json.parse(history_golden) is Object(golden) else {
    fail("history.json is not an object")
  }
  let cases = []
  for text in [weekly_3ch_fixture, weekly_mixed_fixture] {
    let whole = Dataset::parse(text)
    let config = fixture_config(whole.kpi.length(), weeks_per_year)
    let dataset = whole.with_history(history_weeks)
    let data = dataset.model(config)
    cases.push({
      model: National(data),
      kpi: dataset.kpi,
      spend: dataset.spend,
      media: dataset.media.map(x => in_periods(x)),
      controls: dataset.controls.map(x => Nationwide(x)),
      golden: golden[dataset.name],
    })
  }
  for text in [geo_small_fixture, geo_skewed_fixture] {
    let whole = GeoDataset::parse(text)
    let config = fixture_config(whole.kpi[0].length(), weeks_per_year)
    let dataset = {
      ..whole.with_history(history_weeks),
      per_capita: whole.controls.mapi((k, _) => k == 0),
    }
    cases.push({
      model: dataset.model(config~),
      kpi: @model.GeoSeries::PerGeo(dataset.kpi).national(),
      spend: dataset.spend.map(series => series.national()),
      media: dataset.media.map(series => in_periods(series.national())),
      controls: dataset.controls,
      golden: golden[dataset.name],
    })
  }
  cases
}

///|
/// A series without the weeks before the KPI.
fn in_periods(series : FixedArray[Double]) -> FixedArray[Double] {
  FixedArray::makei(series.length() - history_weeks, t => {
    series[history_weeks + t]
  })
}
