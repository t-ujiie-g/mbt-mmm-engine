///|
/// The entry `next_move` of geo_results.json: plans per geo with the controls of the forecasts.
#derive(FromJson)
priv struct GoldenGeoMove {
  future_base : Array[Array[Double]]
  frequency : Array[Json]
  cases : Array[GoldenGeoPlan]
}

///|
#derive(FromJson)
priv struct GoldenGeoPlan {
  media : Array[Json]
  ratio : Array[Double]
}

///|
/// A series of a plan: a row per geo, one for the country, or null for a channel without a frequency.
fn plan_series(json : Json) -> @model.GeoSeries raise {
  match json {
    Null => Nationwide([])
    Array([Array(_), ..]) => PerGeo(@json.from_json(json))
    _ => Nationwide(@json.from_json(json))
  }
}

///|
fn geo_data(model : @model.Model) -> @model.GeoData {
  guard model is Geo(data) else { abort("not a model of geos") }
  data
}

///|
test "the next move of a model of geos matches geo_results.json within 1e-9" {
  for case_ in geo_cases() {
    let (dataset, golden) = case_
    let want = golden.next_move
    let ratios = []
    for plan in want.cases {
      let got = @post.geo_next_move(
        golden.draws,
        geo_data(dataset.model()),
        columns(want.future_base),
        plan.media.map(plan_series),
        frequency=want.frequency.map(plan_series),
      )
      assert_true(all_close(got.ratio, plan.ratio, 1.0e-9))
      assert_true(got.direct_ratio.is_empty() && got.effective_draws.is_nan())
      assert_eq(got.draws, golden.draws.length())
      ratios.push(got.ratio)
    }
    assert_true(ratios[0] != ratios[1])
  }
}

///|
test "the next move of a model of geos refuses a plan that is not its own, and one draw says nothing" {
  let (dataset, golden) = geo_cases()[1]
  let want = golden.next_move
  let media = want.cases[0].media.map(plan_series)
  let base = columns(want.future_base)
  let run = (draws, base, media) => {
    Ok(@post.geo_next_move(draws, geo_data(dataset.model()), base, media)) catch {
      error => Err(error)
    }
  }
  let first = (series : @model.GeoSeries) => [series, ..media[1:]]
  guard media[0] is PerGeo(rows) else { fail("the channel has no row per geo") }
  let bad = [
    first(Nationwide(rows[0])),
    first(PerGeo(rows[1:].to_owned())),
    first(PerGeo(rows.map(row => row.map(x => -1.0 - x)))),
    first(PerGeo(rows.map(row => row.map(_ => @double.infinity)))),
  ]
  for media in bad {
    assert_true(
      run(golden.draws, base, media) is Err(@post.MediaPlan(channel=0)),
    )
  }
  assert_true(
    run(golden.draws, base, [..media, media[0]])
    is Err(@post.MediaPlan(channel=n)) &&
    n == media.length() + 1,
  )
  assert_true(
    run(golden.draws, base, media[1:].to_owned())
    is Err(@post.MediaPlan(channel=n)) &&
    n == media.length() - 1,
  )
  assert_true(
    run(golden.draws, base[1:].to_owned(), media) is Err(@post.BaseColumns(..)),
  )
  assert_true(run([], base, media) is Err(@post.NoDraws))
  // Twenty equal draws say as little: the mean of their logs may differ from them in its last bit.
  for n in [1, 20] {
    let same = Array::make(n, golden.draws[0])
    guard run(same, base, media) is Ok(one) else {
      fail("\{n} equal draws were refused")
    }
    assert_true(one.ratio.iter().all(ratio => ratio.is_nan()))
  }
}

///|
test "the next move of a model of geos wants the frequency of every channel that has one" {
  for case_ in geo_cases() {
    let (dataset, golden) = case_
    let data = geo_data(dataset.model())
    guard data.spec.is_rf.iter().any(rf => rf) else { continue }
    let want = golden.next_move
    let refused = (frequency : Array[@model.GeoSeries]) => {
      try {
        @post.geo_next_move(
          golden.draws,
          data,
          columns(want.future_base),
          want.cases[0].media.map(plan_series),
          frequency~,
        )
        |> ignore
        None
      } catch {
        error => Some(error)
      }
    }
    let rf = data.spec.is_rf.iter().take_while(x => !x).count()
    let frequency = want.frequency.map(plan_series)
    assert_true(refused(frequency) is None)
    for
      bad in [[], frequency[:rf].to_owned(), frequency.map(_ => Nationwide([]))] {
      assert_true(
        refused(bad) is Some(@post.FrequencyPlan(channel=i)) && i == rf,
      )
    }
    return
  }
  fail("no golden has a channel of reach and frequency")
}
