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
/// The periods of `actual` for a model whose data ends before them, with the `controls` of its data;
/// `n_times` periods in, the shared columns of the baseline continue as in a plan.
fn Source::happened(
  self : Source,
  config : @model.Config,
  controls : Array[@model.GeoSeries],
  actual : Actual,
  horizon : Int32,
  per_capita : Array[Bool],
) -> Later raise PlanError {
  let c = self.n_channels()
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
    let median = self.spec.media_median[i]
    scaled.push(
      rows.mapi((g, row) => {
        let people = if self.is_nationwide(i) {
          @num.sum(self.population)
        } else {
          self.population[g]
        }
        row.map(x => x / people / median)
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
/// The mean expected KPI of the country in the `horizon` periods after the data of `model`, given
/// what happened in them (MODEL.md "Model comparison"): the fitted series of a holdout. `config`,
/// `controls` and `per_capita` are those the model was built with.
pub fn held_out(
  draws : Array[FixedArray[Double]],
  model : @model.Model,
  config : @model.Config,
  controls : Array[@model.GeoSeries],
  actual : Actual,
  horizon : Int32,
  per_capita~ : Array[Bool] = [],
) -> FixedArray[Double] raise {
  guard draws.length() > 0 else { raise NoDraws }
  let source = Source::new(model)
  let later = source.happened(config, controls, actual, horizon, per_capita)
  let sums = FixedArray::make(horizon, 0.0)
  for theta in draws {
    let (baseline, parts) = source.draw(theta).later_parts(later)
    for h in 0..<horizon {
      let mut expected = baseline[h]
      for part in parts {
        expected += part[h]
      }
      sums[h] += expected
    }
  }
  sums.map(sum => sum / draws.length().to_double())
}
