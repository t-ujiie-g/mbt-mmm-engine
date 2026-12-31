///|
/// The model of the inputs of `geo_small` with `change` applied.
fn build_with(change : (GeoInputs) -> GeoInputs) -> @model.Model raise {
  let dataset = @testdata.GeoDataset::parse(@testdata.geo_small_fixture)
  let n_times = dataset.kpi[0].length()
  let config = @testdata.fixture_config(n_times, @testdata.weeks_per_year)
  let base = @model.base_design(n_times, config, [])
  let inputs = change({
    kpi: dataset.kpi,
    population: dataset.population,
    spend: dataset.spend,
    media: dataset.media,
    frequency: dataset.frequency,
    controls: dataset.controls,
    base,
    channels: dataset.channels(),
    max_lag: config.max_lag,
    kpi_value: 1.0,
    coef_sd: [],
    history: 0,
    per_capita: [],
    group: [],
    group_rho: 0.0,
  })
  @model.build_geo_model(
    inputs.kpi,
    inputs.population,
    inputs.spend,
    inputs.base,
    inputs.max_lag,
    inputs.channels,
    media=inputs.media,
    frequency=inputs.frequency,
    controls=inputs.controls,
    kpi_value=inputs.kpi_value,
    coef_sd=inputs.coef_sd,
    history=inputs.history,
    per_capita=inputs.per_capita,
    group=inputs.group,
    group_rho=inputs.group_rho,
  )
}

///|
priv struct GeoInputs {
  kpi : Array[FixedArray[Double]]
  population : FixedArray[Double]
  spend : Array[@model.GeoSeries]
  media : Array[@model.GeoSeries]
  frequency : Array[@model.GeoSeries?]
  controls : Array[@model.GeoSeries]
  base : Array[FixedArray[Double]]
  channels : Array[@model.Channel]
  max_lag : Int32
  kpi_value : Double
  coef_sd : FixedArray[Double]
  history : Int32
  per_capita : Array[Bool]
  group : FixedArray[Int32]
  group_rho : Double
}

///|
/// The error `build_with(change)` raises, if any.
fn refused(change : (GeoInputs) -> GeoInputs) -> Error? {
  refusal(() => build_with(change))
}

///|
test "geo_small builds as a model of several geos" {
  assert_true(build_with(inputs => inputs) is Geo(_))
}

///|
test "a geo model refuses no geo, more than MAX_GEOS and populations that are not positive" {
  let first = (inputs : GeoInputs) => inputs.kpi[0]
  assert_true(
    refused(inputs => { ..inputs, kpi: [], }) is Some(@model.GeoCount(0)),
  )
  assert_true(
    refused(inputs => {
      ..inputs,
      kpi: Array::make(@model.MAX_GEOS + 1, first(inputs)),
    })
    is Some(@model.GeoCount(51)),
  )
  let populations : Array[FixedArray[Double]] = [
    [1.0, 2.0, 0.0, 3.0, 4.0],
    [1.0, 2.0, @double.infinity, 3.0, 4.0],
    [1.0, 2.0, -1.0, 3.0, 4.0],
    [1.0, 1.0, 1.0, 1.0],
  ]
  for population in populations {
    assert_true(
      refused(inputs => { ..inputs, population, }) is Some(@model.Population),
    )
  }
  assert_eq(@model.MAX_GEOS, 50)
}

///|
test "a geo model refuses a KPI that is not a finite series in every geo, or constant per capita" {
  let nan_at = (row : FixedArray[Double]) => {
    let out = row.copy()
    out[3] = @double.not_a_number
    out
  }
  assert_true(
    refused(inputs => {
      ..inputs,
      kpi: inputs.kpi.mapi((g, row) => if g == 2 { nan_at(row) } else { row }),
    })
    is Some(@model.NotFinite(Kpi)),
  )
  assert_true(
    refused(inputs => {
      ..inputs,
      kpi: inputs.kpi.mapi((g, row) => {
        if g == 1 {
          FixedArray::makei(50, t => row[t])
        } else {
          row
        }
      }),
    })
    is Some(@model.SeriesLength(Kpi)),
  )
  assert_true(
    refused(inputs => {
      ..inputs,
      kpi: inputs.kpi.mapi((g, row) => {
        FixedArray::makei(row.length() + g % 2, t => row[t % row.length()])
      }),
    })
    is Some(@model.SeriesLength(Kpi)),
  )
  assert_true(
    refused(inputs => {
      ..inputs,
      kpi: inputs.kpi.mapi((g, row) => row.map(_ => inputs.population[g] * 7.0)),
    })
    is Some(@transform.ConstantKpi),
  )
  assert_true(
    refused(inputs => { ..inputs, kpi: inputs.kpi.map(_ => []), })
    is Some(@model.SeriesLength(Kpi)),
  )
}

///|
test "a geo model refuses channels whose series are short, negative, mixed or zero everywhere" {
  let short = (row : FixedArray[Double]) => FixedArray::makei(50, t => row[t])
  let negative = (row : FixedArray[Double]) => row.map(x => -x)
  let zero = (row : FixedArray[Double]) => row.map(_ => 0.0)
  let first = (inputs : GeoInputs, f) => {
    let change = (list : Array[@model.GeoSeries]) => {
      list.mapi((i, s) => if i == 0 { @testdata.each_row(s, f) } else { s })
    }
    { ..inputs, spend: change(inputs.spend), media: change(inputs.media), }
  }
  assert_true(
    refused(inputs => first(inputs, short))
    is Some(@model.SeriesLength(Spend(0))),
  )
  assert_true(
    refused(inputs => first(inputs, negative))
    is Some(@model.Negative(Spend(0))),
  )
  assert_true(
    refused(inputs => first(inputs, zero)) is Some(@transform.NoSpend),
  )
  assert_true(
    refused(inputs => {
      ..inputs,
      media: inputs.media.mapi((i, s) => {
        match (i, s) {
          (1, PerGeo(rows)) => Nationwide(rows[0])
          _ => s
        }
      }),
    })
    is Some(@model.MixedChannel(channel=1)),
  )
  assert_true(
    refused(inputs => {
      ..inputs,
      spend: inputs.spend.mapi((i, s) => {
        match (i, s) {
          (0, PerGeo(rows)) => PerGeo([rows[0], rows[1]])
          _ => s
        }
      }),
    })
    is Some(@model.SeriesLength(Spend(0))),
  )
  assert_true(
    refused(inputs => { ..inputs, media: [inputs.media[0]], })
    is Some(@model.ChannelCount(expected=1, got=3)),
  )
  assert_true(
    refused(inputs => { ..inputs, spend: [inputs.spend[0]], })
    is Some(@model.ChannelCount(expected=3, got=1)),
  )
}

///|
test "a geo model refuses a reach-and-frequency channel without its frequency" {
  let rf = @model.Channel::new(variable=ReachFrequency)
  assert_true(
    refused(inputs => {
      ..inputs,
      channels: [inputs.channels[0], inputs.channels[1], rf],
    })
    is Some(@model.MissingFrequency(channel=2)),
  )
  let positive = (row : FixedArray[Double]) => row.map(x => x + 1.0)
  assert_true(
    refused(inputs => {
      ..inputs,
      channels: [inputs.channels[0], inputs.channels[1], rf],
      frequency: [
        None,
        None,
        Some(@testdata.each_row(inputs.media[2], positive)),
      ],
    })
    is Some(@model.FrequencyWithoutReach(channel=2)),
  )
  assert_true(
    refused(inputs => {
      ..inputs,
      channels: [inputs.channels[0], inputs.channels[1], rf],
      frequency: [None, None, Some(inputs.spend[0])],
    })
    is Some(@model.MixedChannel(channel=2)),
  )
}

///|
test "a geo model refuses controls and base columns that are not as long as the periods" {
  let short = (row : FixedArray[Double]) => FixedArray::makei(50, t => row[t])
  assert_true(
    refused(inputs => {
      ..inputs,
      controls: [@testdata.each_row(inputs.controls[0], short)],
    })
    is Some(@model.SeriesLength(Base(7))),
  )
  assert_true(
    refused(inputs => {
      ..inputs,
      controls: [
        inputs.controls[0],
        @testdata.each_row(inputs.controls[1], short),
      ],
    })
    is Some(@model.SeriesLength(Base(8))),
  )
  assert_true(
    refused(inputs => { ..inputs, base: inputs.base.map(short), })
    is Some(@model.SeriesLength(Base(0))),
  )
}

///|
test "a geo model refuses settings out of range" {
  assert_true(
    refused(inputs => { ..inputs, max_lag: 105, }) is Some(@model.MaxLag(105)),
  )
  assert_true(
    refused(inputs => { ..inputs, kpi_value: 0.0, }) is Some(@model.KpiValue),
  )
  assert_true(
    refused(inputs => { ..inputs, coef_sd: [1.0, 1.0, 1.0], })
    is Some(@model.CoefSd),
  )
  for narrow in [1.0e-160, 1.0e-200] {
    assert_true(
      refused(inputs => {
        let n_base = inputs.base.length() + inputs.controls.length()
        { ..inputs, coef_sd: FixedArray::make(n_base, narrow), }
      })
      is Some(@model.CoefSd),
    )
  }
  let priors = { ..@model.Priors::default(), roi_sd: -1.0, }
  assert_true(
    refused(inputs => {
      ..inputs,
      channels: [
        inputs.channels[0],
        inputs.channels[1],
        @model.Channel::new(priors~),
      ],
    })
    is Some(@model.PriorOutOfRange(channel=2)),
  )
}

///|
test "a geo model refuses a history below 0 and media that do not reach back so far" {
  assert_true(
    refused(inputs => { ..inputs, history: -1, }) is Some(@model.History(-1)),
  )
  assert_true(
    refused(inputs => { ..inputs, history: 3, })
    is Some(@model.SeriesLength(Media(0))),
  )
}

///|
test "a geo model refuses groups that are not one per channel and a group_rho outside [0, 1)" {
  let groups : Array[FixedArray[Int32]] = [[0, 0], [0, -2, 0]]
  for group in groups {
    assert_true(refused(inputs => { ..inputs, group, }) is Some(@model.Group))
  }
  for group_rho in [-0.1, 1.0, @double.not_a_number] {
    assert_true(
      refused(inputs => { ..inputs, group_rho, }) is Some(@model.GroupRho),
    )
  }
}

///|
test "a geo model refuses an ROI without spend and a share of a KPI that is not above 0" {
  let zero = (row : FixedArray[Double]) => row.map(_ => 0.0)
  assert_true(
    refused(inputs => {
      ..inputs,
      spend: inputs.spend.map(series => @testdata.each_row(series, zero)),
    })
    is Some(@model.RoiWithoutSpend(channel=0)),
  )
  assert_true(
    refused(inputs => {
      ..inputs,
      kpi: inputs.kpi.map(row => row.map(y => -y)),
      channels: [
        inputs.channels[0],
        @model.Channel::new(effect=Share),
        inputs.channels[2],
      ],
    })
    is Some(@model.ShareOfNoKpi(channel=1)),
  )
}

///|
/// The inputs of `inputs` with only its first `n` geos.
fn first_geos(inputs : GeoInputs, n : Int32) -> GeoInputs {
  let first = (series : @model.GeoSeries) => {
    match series {
      PerGeo(rows) => @model.GeoSeries::PerGeo(Array::makei(n, g => rows[g]))
      Nationwide(_) => series
    }
  }
  {
    ..inputs,
    kpi: Array::makei(n, g => inputs.kpi[g]),
    population: FixedArray::makei(n, g => inputs.population[g]),
    spend: inputs.spend.map(first),
    media: inputs.media.map(first),
    controls: inputs.controls.map(first),
  }
}

///|
test "finite series whose sum or spread overflows are refused with one geo as with several" {
  let huge = (row : FixedArray[Double]) => {
    row.mapi((t, _) => if t % 2 == 0 { 1.0e308 } else { 1.5e308 })
  }
  let huge_at = (list : Array[@model.GeoSeries], at : Int32) => {
    list.mapi((i, series) => {
      if i == at {
        @testdata.each_row(series, huge)
      } else {
        series
      }
    })
  }
  for n in [1, 5] {
    for k in 0..<2 {
      let error = refused(inputs => {
        first_geos({ ..inputs, controls: huge_at(inputs.controls, k), }, n)
      })
      guard error is Some(@model.NotFinite(Base(at))) else {
        fail("the control must be refused")
      }
      assert_eq(at, 7 + k)
    }
    for i in 0..<3 {
      let error = refused(inputs => {
        first_geos({ ..inputs, spend: huge_at(inputs.spend, i), }, n)
      })
      guard error is Some(@model.NotFinite(Spend(at))) else {
        fail("the spend must be refused")
      }
      assert_eq(at, i)
    }
    assert_true(
      refused(inputs => {
        let kpi = inputs.kpi.map(row => {
          row.mapi((t, y) => if t == 0 { 1.0e300 } else { y })
        })
        first_geos({ ..inputs, kpi, }, n)
      })
      is Some(@model.NotFinite(Kpi)),
    )
  }
}

///|
test "a geo model refuses a per_capita that does not have one entry per control" {
  for n in [1, 5] {
    assert_true(
      refused(inputs => first_geos({ ..inputs, per_capita: [true], }, n))
      is Some(@model.PerCapitaCount(expected=2, got=1)),
    )
    assert_true(
      refused(inputs => {
        first_geos({ ..inputs, per_capita: [true, false, false], }, n)
      })
      is Some(@model.PerCapitaCount(expected=2, got=3)),
    )
    assert_true(
      refused(inputs => first_geos({ ..inputs, per_capita: [true, false], }, n))
      is None,
    )
  }
}

///|
test "a model of one geo refuses a series with more than one row" {
  assert_true(
    refused(inputs => {
      ..inputs,
      kpi: [inputs.kpi[0]],
      population: [inputs.population[0]],
      controls: [],
    })
    is Some(@model.SeriesLength(Spend(0))),
  )
  let one = (series : @model.GeoSeries) => {
    match series {
      PerGeo(rows) => @model.GeoSeries::PerGeo([rows[0]])
      Nationwide(_) => series
    }
  }
  let built = build_with(inputs => {
    ..inputs,
    kpi: [inputs.kpi[0]],
    population: [-1.0],
    spend: inputs.spend.map(one),
    media: inputs.media.map(one),
    controls: inputs.controls.map(one),
  })
  assert_true(built is National(_))
}

///|
test "the parameters and decomposition of a geo model refuse a vector of the wrong length" {
  let data = geo_data(@testdata.GeoDataset::parse(@testdata.geo_small_fixture))
  let short : FixedArray[Double] = [1.0, 2.0, 3.0]
  assert_eq(data.n_params(), 53)
  assert_true(
    refusal(() => @model.geo_constrain(short, data))
    is Some(@model.ThetaLength(expected=53, got=3)),
  )
  assert_true(
    refusal(() => @model.geo_baseline(short, data))
    is Some(@model.ThetaLength(expected=53, got=3)),
  )
  assert_true(
    refusal(() => @model.geo_contributions(short, data))
    is Some(@model.ThetaLength(expected=53, got=3)),
  )
}
