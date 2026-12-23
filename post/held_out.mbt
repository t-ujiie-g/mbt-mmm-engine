///|
/// What happened in the periods after a model's data, in its units (MODEL.md "Model comparison"):
/// its controls, and each channel's variable and frequency (read for reach and frequency only), a
/// row per geo where the model has one, else national.
pub(all) struct Actual {
  controls : Array[@model.GeoSeries]
  media : Array[@model.GeoSeries]
  frequency : Array[@model.GeoSeries]
}

///|
/// The rows of `series`, or `None` unless it has as many as asked, each of `horizon` finite values.
fn rows_of(
  series : @model.GeoSeries,
  n_rows : Int32,
  horizon : Int32,
) -> Array[FixedArray[Double]]? {
  let rows = match series {
    Nationwide(row) => [row]
    PerGeo(rows) => rows
  }
  guard rows.length() == n_rows &&
    rows
    .iter()
    .all(row => row.length() == horizon && row.iter().all(v => v.is_finite())) else {
    return None
  }
  Some(rows)
}

///|
/// The `actual` values of a control standardized as the model has its `history`, one row per geo;
/// `per_capita` as the model reads it.
fn Source::later_control(
  self : Source,
  history : @model.GeoSeries,
  actual : @model.GeoSeries,
  horizon : Int32,
  per_capita~ : Bool,
) -> Array[FixedArray[Double]]? {
  let people = self.population
  let (past, n_rows) = match history {
    Nationwide(row) => ([row], 1)
    PerGeo(rows) => (rows, people.length())
  }
  guard rows_of(actual, n_rows, horizon) is Some(rows) else { return None }
  let read = (rows : Array[FixedArray[Double]]) => {
    if per_capita {
      rows.mapi((g, row) => row.map(x => x / people[g]))
    } else {
      rows
    }
  }
  let all = FixedArray::from_array(
    read(past).map(row => Array::from_fixed_array(row)).flatten(),
  )
  let scaled = read(rows).map(row => @transform.standardize_like(row, all))
  Some(
    Array::makei(people.length(), g => scaled[if n_rows == 1 { 0 } else { g }]),
  )
}

///|
/// The periods of `actual`, which has the first `c` channels, for a model whose data ends before
/// them, with the `controls` of its data; `n_times` periods in, the shared columns of the baseline continue as in a plan.
fn Source::happened(
  self : Source,
  config : @model.Config,
  controls : Array[@model.GeoSeries],
  actual : Actual,
  c : Int32,
  horizon : Int32,
  per_capita : Array[Bool],
) -> Later raise PlanError {
  guard actual.controls.length() == controls.length() else {
    raise ControlPlan(control=actual.controls.length())
  }
  guard actual.media.length() == c else {
    raise MediaPlan(channel=actual.media.length())
  }
  let (shared, _) = future_base_design(self.n_times, config, horizon, [], [])
  let later_controls = []
  for k, history in controls {
    guard self.later_control(
        history,
        actual.controls[k],
        horizon,
        per_capita=per_capita.get(k) == Some(true),
      )
      is Some(rows) else {
      raise ControlPlan(control=k)
    }
    match self.model {
      National(_) => shared.push(rows[0])
      Geo(_) => later_controls.push(rows)
    }
  }
  let scaled = []
  let frequency = []
  let positive = (rows : Array[FixedArray[Double]]) => {
    rows.iter().all(row => row.iter().all(v => v >= 0.0))
  }
  for i in 0..<c {
    let n_rows = self.media[i].length()
    guard rows_of(actual.media[i], n_rows, horizon) is Some(rows) &&
      positive(rows) else {
      raise MediaPlan(channel=i)
    }
    scaled.push(
      rows.mapi((s, row) => {
        let unit = self.unit_of(i, s)
        row.map(x => x * unit)
      }),
    )
    if self.spec.is_rf[i] {
      guard i < actual.frequency.length() &&
        rows_of(actual.frequency[i], n_rows, horizon) is Some(rows) &&
        positive(rows) else {
        raise FrequencyPlan(channel=i)
      }
      frequency.push(rows)
    } else {
      frequency.push([])
    }
  }
  { horizon, shared, controls: later_controls, scaled, frequency, }
}

///|
/// What a mediator's model needs of the held-out periods (MODEL.md "Results of a full funnel"): the
/// `controls` it was built with and which are `per_capita`, and what happened to them and to its
/// own channels, for the country when the mediator is one series.
pub(all) struct MediatorActual {
  controls : Array[@model.GeoSeries]
  per_capita : Array[Bool]
  actual : Actual
}

///|
/// The mean expected KPI of the country in the `horizon` periods after the data of `model`, given
/// what happened in them (MODEL.md "Model comparison"). `config`, `controls` and `per_capita` are
/// those the model was built with; `mediators` are predicted, each from its `MediatorActual`.
pub fn held_out(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  config : @model.Config,
  controls : Array[@model.GeoSeries],
  actual : Actual,
  horizon : Int32,
  per_capita~ : Array[Bool] = [],
  mediators~ : Array[(Mediator, MediatorActual)] = [],
) -> FixedArray[Double] raise {
  guard draws.length() > 0 else { raise NoDraws }
  let funnel = Funnel::new(draws, model, mediators.map(m => m.0))
  let c = funnel.n_channels()
  let later = [
    funnel.outcome.happened(config, controls, actual, c, horizon, per_capita),
  ]
  for j, entry in mediators {
    let (_, { controls, per_capita, actual, }) = entry
    let source = funnel.sources[j]
    let c = source.n_channels()
    later.push(
      source.happened(config, controls, actual, c, horizon, per_capita),
    )
  }
  let sums = FixedArray::make(horizon, 0.0)
  for d in 0..<draws.length() {
    let split = funnel.draw(d).ahead(later)
    let brought = Array::makei(c, i => split.total(i))
    for h in 0..<horizon {
      let mut expected = split.baseline[h]
      for series in [..brought, ..split.own] {
        expected += series[h]
      }
      sums[h] += expected
    }
  }
  sums.map(sum => sum / draws.length().to_double())
}
