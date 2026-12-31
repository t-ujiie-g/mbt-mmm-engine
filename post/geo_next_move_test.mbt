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
    run(golden.draws, base, media[1:].to_owned()) is Err(@post.MediaPlan(..)),
  )
  assert_true(
    run(golden.draws, base[1:].to_owned(), media) is Err(@post.BaseColumns(..)),
  )
  assert_true(run([], base, media) is Err(@post.NoDraws))
  guard run([golden.draws[0]], base, media) is Ok(one) else {
    fail("one draw was refused")
  }
  assert_true(one.ratio.iter().all(ratio => ratio.is_nan()))
}
