///|
/// The entries of `per_geo` in geo_results.json and funnel_results.json: a span and what each geo
/// did in it.
#derive(FromJson)
priv struct GoldenPerGeo {
  first : Int32
  periods : Int32
  geos : Array[GoldenGeo]
}

///|
#derive(FromJson)
priv struct GoldenGeo {
  kpi : Json
  spend : Array[Json]
  baseline : GoldenSummary
  contribution : GoldenSummary
  activity : GoldenSummary
  roi : GoldenSummary
  above : Array[Json]
  own : GoldenSummary
}

///|
/// A model of geos with its draws, its data and what the golden has of its geos.
priv struct PerGeoCase {
  model : @model.Model
  draws : Array[FixedArray[Double]]
  data : @testdata.GeoDataset
  mediators : Array[@post.Mediator]
  golden : Array[GoldenPerGeo]
}

///|
fn per_geo_cases() -> Array[PerGeoCase] raise {
  let cases = []
  for case_ in geo_cases() {
    let (data, { draws, per_geo, .. }) = case_
    let model = data.model()
    cases.push({ model, draws, data, mediators: [], golden: per_geo, })
  }
  for run in funnel_runs() {
    if run.golden.per_geo is Some(golden) {
      let { model, mediators, inputs, .. } = run
      let draws = run.golden.draws[0]
      cases.push({ model, draws, data: inputs[0], mediators, golden, })
    }
  }
  cases
}

///|
/// The case with draw `d` of every model alone.
fn PerGeoCase::at(self : PerGeoCase, d : Int32) -> PerGeoCase {
  let mediators = self.mediators.map(m => { ..m, draws: [m.draws[d]], })
  { ..self, draws: [self.draws[d]], mediators, }
}

///|
fn PerGeoCase::over(
  self : PerGeoCase,
  span : (Int32, Int32),
  kpi? : Array[FixedArray[Double]],
  spend? : Array[@model.GeoSeries],
) -> Array[@post.GeoResults] raise {
  let { model, draws, data, mediators, .. } = self
  @post.geo_results(
    draws,
    model,
    kpi.unwrap_or(data.kpi),
    spend.unwrap_or(data.spend),
    span,
    mediators~,
  )
}

///|
test "the results per geo match the goldens: summaries within 1e-10, KPI and spend within 1e-12, `above` equal" {
  let cases = per_geo_cases()
  assert_eq(cases.map(c => c.golden.length()), [4, 4, 4, 2, 2])
  for case_ in cases {
    for want in case_.golden {
      let got = case_.over((want.first, want.periods))
      assert_eq(got.length(), want.geos.length())
      for g, geo in want.geos {
        let { kpi, baseline, own, channels, } = got[g]
        assert_true(close(kpi, number(geo.kpi), 1.0e-12))
        assert_true(summary_close(baseline, geo.baseline, 1.0e-10))
        assert_true(summaries_close(own, geo.own, 1.0e-10))
        let each = (value : (@post.GeoChannel) -> @post.Summary) => {
          channels.map(value)
        }
        assert_true(
          summaries_close(each(c => c.contribution), geo.contribution, 1.0e-10),
        )
        assert_true(
          summaries_close(each(c => c.activity), geo.activity, 1.0e-10),
        )
        assert_true(summaries_close(each(c => c.roi), geo.roi, 1.0e-10))
        for i, channel in channels {
          assert_true(close(channel.spend, number(geo.spend[i]), 1.0e-12))
          assert_true(close(channel.above, number(geo.above[i]), 0.0))
        }
      }
    }
  }
}

///|
test "in every draw the geos add up to the country over the same span, wherever it lies" {
  let cases = per_geo_cases()
  // The variable from before the KPI, for less and for more than the carryover lasts.
  for case_ in geo_cases() {
    for before in [3, 12] {
      let data = case_.0.with_history(before)
      let model = data.model()
      let draws = [FixedArray::make(model.n_params(), 0.1)]
      cases.push({ model, draws, data, mediators: [], golden: [], })
    }
  }
  for case_ in cases {
    for d in 0..<case_.draws.length() {
      let one = case_.at(d)
      let { model, draws, data, mediators, .. } = one
      let spend = country_spend(data)
      let t = data.kpi[0].length()
      for span in [(12, 13), (0, t), (0, 1), (1, 2), (t - 3, 2), (t - 1, 1)] {
        let geos = one.over(span)
        let country = @post.spans(
          draws,
          model,
          country_kpi(data),
          spend,
          [span, (0, t)],
          mediators~,
        )
        let whole = country[1]
        let country = country[0]
        let adds_up = (
          value : (@post.GeoResults) -> @post.Summary,
          want : @post.Summary,
        ) => {
          let sum = geos.fold(init=0.0, (sum, geo) => sum + value(geo).mean)
          assert_true(@num.within(sum, want.mean, 1.0e-11))
        }
        adds_up(geo => geo.baseline, country.baseline)
        for i, channel in country.channels {
          adds_up(geo => geo.channels[i].contribution, channel.contribution)
          adds_up(geo => geo.channels[i].activity, channel.activity)
          adds_up(geo => geo.channels[i].whole, whole.channels[i].activity)
        }
        for j, own in country.own {
          // What a mediator brings without the advertising may be near 0 beside its parts.
          let sum = geos.fold(init=0.0, (sum, geo) => sum + geo.own[j].mean)
          let whole = country.channels.fold(init=own.mean.abs(), (most, c) => {
            most + c.contribution.mean
          })
          assert_true((sum - own.mean).abs() <= 1.0e-11 * whole)
        }
      }
    }
  }
}

///|
test "a national channel has a contribution per geo, without a spend, an ROI or `above`" {
  for case_ in per_geo_cases() {
    let geos = case_.over((0, 20))
    let mut national = 0
    for i in 0..<geos[0].channels.length() {
      let shared = case_.data.spend[i] is Nationwide(_)
      if shared {
        national += 1
      }
      for geo in geos {
        let { spend, contribution, roi, above, .. } = geo.channels[i]
        assert_true(contribution.mean >= 0.0)
        assert_eq(spend.is_nan(), shared)
        if shared {
          assert_true(roi.mean.is_nan() && above.is_nan())
        }
      }
    }
    assert_true(national > 0)
  }
}

///|
test "a geo with all of a channel's spend has an ROI and nothing to be above" {
  let case_ = per_geo_cases()[1]
  let spend = case_.data.spend.copy()
  guard spend.search_by(series => series is PerGeo(_)) is Some(i) &&
    spend[i] is PerGeo(rows) else {
    fail("no channel per geo")
  }
  spend[i] = PerGeo(
    rows.mapi((g, row) => if g == 0 { row } else { row.map(_ => 0.0) }),
  )
  let geos = case_.over((0, 50), spend~)
  assert_false(geos[0].channels[i].roi.mean.is_nan())
  assert_true(geos[1].channels[i].roi.mean.is_nan())
  assert_true(geos.iter().all(geo => geo.channels[i].above.is_nan()))
}

///|
test "a national model is one geo, whose results are the span's" {
  let dataset = @testdata.GeoDataset::parse(@testdata.geo_small_fixture)
  let data = {
    ..dataset,
    geos: ["country"],
    population: [1.0],
    kpi: [country_kpi(dataset)],
    spend: country_spend(dataset).map(x => PerGeo([x])),
    media: dataset.media.map(x => PerGeo([x.national()])),
    controls: dataset.controls.map(x => PerGeo([x.national()])),
  }
  let model = data.model()
  let theta = FixedArray::make(model.n_params(), 0.1)
  let geos = @post.geo_results([theta], model, data.kpi, data.spend, (4, 9))
  let spend = country_spend(data)
  let span = @post.spans([theta], model, data.kpi[0], spend, [(4, 9)])[0]
  assert_eq(geos.length(), 1)
  assert_eq(geos[0].kpi, span.kpi)
  assert_true(@num.within(geos[0].baseline.mean, span.baseline.mean, 1.0e-14))
  for i, channel in geos[0].channels {
    let want = span.channels[i]
    assert_true(@num.within(channel.roi.mean, want.roi.mean, 1.0e-13))
    assert_true(channel.above.is_nan())
  }
}

///|
test "a span outside the data and series that are not the model's are refused" {
  let case_ = per_geo_cases()[1]
  let { kpi, spend, .. } = case_.data
  let t = kpi[0].length()
  let refusal = (
    span : (Int32, Int32),
    kpi : Array[FixedArray[Double]],
    spend : Array[@model.GeoSeries],
  ) => {
    try {
      ignore(case_.over(span, kpi~, spend~))
      None
    } catch {
      error => Some(error)
    }
  }
  for span in [(0, 0), (-1, 3), (t - 1, 2)] {
    assert_true(refusal(span, kpi, spend) is Some(@post.PlanError::Segment(..)))
  }
  let short = kpi.map(row => FixedArray::makei(t - 1, s => row[s]))
  for
    got in [
      refusal((0, 5), [kpi[0]], spend),
      refusal((0, 5), short, spend),
      refusal((0, 5), kpi, [spend[0]]),
      refusal((0, 5), kpi, spend.map(_ => PerGeo(short))),
    ] {
    assert_true(got is Some(@post.PlanError::SeriesLength(..)))
  }
  // A spend for the country where the channel has rows, and the other way round.
  let mut kinds = 0
  for i, series in spend {
    let others : Array[@model.GeoSeries] = match series {
      PerGeo(rows) => [Nationwide(rows[0])]
      Nationwide(row) =>
        [PerGeo(kpi), Nationwide(FixedArray::makei(t - 1, s => row[s]))]
    }
    for other in others {
      let changed = spend.mapi((j, own) => if j == i { other } else { own })
      let got = refusal((0, 5), kpi, changed)
      assert_true(got is Some(@post.PlanError::SeriesLength(..)))
      kinds += 1
    }
  }
  assert_true(kinds > spend.length())
}
