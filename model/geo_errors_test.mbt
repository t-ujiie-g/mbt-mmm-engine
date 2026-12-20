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
}

///|
/// The rows of a series per geo, each changed by `f`.
fn rows_of(
  series : @model.GeoSeries,
  f : (FixedArray[Double]) -> FixedArray[Double],
) -> @model.GeoSeries {
  match series {
    PerGeo(rows) => PerGeo(rows.map(f))
    Nationwide(values) => Nationwide(f(values))
  }
}

///|
test "geo_small builds as a model of several geos" {
  assert_true(
    (Ok(build_with(inputs => inputs)) catch { e => Err(e) }) is Ok(Geo(_)),
  )
}

///|
test "a geo model refuses no geo, more than MAX_GEOS and populations that are not positive" {
  let first = (inputs : GeoInputs) => inputs.kpi[0]
  assert_true(
    (Ok(build_with(inputs => { ..inputs, kpi: [], })) catch { e => Err(e) })
    is Err(@model.GeoCount(0)),
  )
  assert_true(
    (Ok(
      build_with(inputs => {
        ..inputs,
        kpi: Array::make(@model.MAX_GEOS + 1, first(inputs)),
      }),
    ) catch {
      e => Err(e)
    })
    is Err(@model.GeoCount(51)),
  )
  let populations : Array[FixedArray[Double]] = [
    [1.0, 2.0, 0.0, 3.0, 4.0],
    [1.0, 2.0, @double.infinity, 3.0, 4.0],
    [1.0, 2.0, -1.0, 3.0, 4.0],
    [1.0, 1.0, 1.0, 1.0],
  ]
  for population in populations {
    assert_true(
      (Ok(build_with(inputs => { ..inputs, population, })) catch {
        e => Err(e)
      })
      is Err(@model.Population),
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
    (Ok(
      build_with(inputs => {
        ..inputs,
        kpi: inputs.kpi.mapi((g, row) => if g == 2 { nan_at(row) } else { row }),
      }),
    ) catch {
      e => Err(e)
    })
    is Err(@model.NotFinite(Kpi)),
  )
  assert_true(
    (Ok(
      build_with(inputs => {
        ..inputs,
        kpi: inputs.kpi.mapi((g, row) => {
          if g == 1 {
            FixedArray::makei(50, t => row[t])
          } else {
            row
          }
        }),
      }),
    ) catch {
      e => Err(e)
    })
    is Err(@model.SeriesLength(Kpi)),
  )
  assert_true(
    (Ok(
      build_with(inputs => {
        ..inputs,
        kpi: inputs.kpi.mapi((g, row) => {
          row.map(_ => inputs.population[g] * 7.0)
        }),
      }),
    ) catch {
      e => Err(e)
    })
    is Err(@transform.ConstantKpi),
  )
  assert_true(
    (Ok(build_with(inputs => { ..inputs, kpi: inputs.kpi.map(_ => []), })) catch {
      e => Err(e)
    })
    is Err(@model.SeriesLength(Kpi)),
  )
}

///|
test "a geo model refuses channels whose series are short, negative, mixed or zero everywhere" {
  let short = (row : FixedArray[Double]) => FixedArray::makei(50, t => row[t])
  let negative = (row : FixedArray[Double]) => row.map(x => -x)
  let zero = (row : FixedArray[Double]) => row.map(_ => 0.0)
  let first = (inputs : GeoInputs, f) => {
    let change = (list : Array[@model.GeoSeries]) => {
      list.mapi((i, s) => if i == 0 { rows_of(s, f) } else { s })
    }
    { ..inputs, spend: change(inputs.spend), media: change(inputs.media), }
  }
  assert_true(
    (Ok(build_with(inputs => first(inputs, short))) catch { e => Err(e) })
    is Err(@model.SeriesLength(Spend(0))),
  )
  assert_true(
    (Ok(build_with(inputs => first(inputs, negative))) catch { e => Err(e) })
    is Err(@model.Negative(Spend(0))),
  )
  assert_true(
    (Ok(build_with(inputs => first(inputs, zero))) catch { e => Err(e) })
    is Err(@transform.NoSpend),
  )
  assert_true(
    (Ok(
      build_with(inputs => {
        ..inputs,
        media: inputs.media.mapi((i, s) => {
          match (i, s) {
            (1, PerGeo(rows)) => Nationwide(rows[0])
            _ => s
          }
        }),
      }),
    ) catch {
      e => Err(e)
    })
    is Err(@model.MixedChannel(channel=1)),
  )
  assert_true(
    (Ok(
      build_with(inputs => {
        ..inputs,
        spend: inputs.spend.mapi((i, s) => {
          match (i, s) {
            (0, PerGeo(rows)) => PerGeo([rows[0], rows[1]])
            _ => s
          }
        }),
      }),
    ) catch {
      e => Err(e)
    })
    is Err(@model.SeriesLength(Spend(0))),
  )
  assert_true(
    (Ok(build_with(inputs => { ..inputs, media: [inputs.media[0]], })) catch {
      e => Err(e)
    })
    is Err(@model.ChannelCount(expected=1, got=3)),
  )
  assert_true(
    (Ok(build_with(inputs => { ..inputs, spend: [inputs.spend[0]], })) catch {
      e => Err(e)
    })
    is Err(@model.ChannelCount(expected=3, got=1)),
  )
}

///|
test "a geo model refuses a reach-and-frequency channel without its frequency" {
  let rf = @model.Channel::new(variable=ReachFrequency)
  assert_true(
    (Ok(
      build_with(inputs => {
        ..inputs,
        channels: [inputs.channels[0], inputs.channels[1], rf],
      }),
    ) catch {
      e => Err(e)
    })
    is Err(@model.MissingFrequency(channel=2)),
  )
  let positive = (row : FixedArray[Double]) => row.map(x => x + 1.0)
  assert_true(
    (Ok(
      build_with(inputs => {
        ..inputs,
        channels: [inputs.channels[0], inputs.channels[1], rf],
        frequency: [None, None, Some(rows_of(inputs.media[2], positive))],
      }),
    ) catch {
      e => Err(e)
    })
    is Err(@model.FrequencyWithoutReach(channel=2)),
  )
  assert_true(
    (Ok(
      build_with(inputs => {
        ..inputs,
        channels: [inputs.channels[0], inputs.channels[1], rf],
        frequency: [None, None, Some(inputs.spend[0])],
      }),
    ) catch {
      e => Err(e)
    })
    is Err(@model.MixedChannel(channel=2)),
  )
}

///|
test "a geo model refuses controls and base columns that are not as long as the periods" {
  let short = (row : FixedArray[Double]) => FixedArray::makei(50, t => row[t])
  assert_true(
    (Ok(
      build_with(inputs => {
        ..inputs,
        controls: [rows_of(inputs.controls[0], short)],
      }),
    ) catch {
      e => Err(e)
    })
    is Err(@model.SeriesLength(Base(7))),
  )
  assert_true(
    (Ok(
      build_with(inputs => {
        ..inputs,
        controls: [inputs.controls[0], rows_of(inputs.controls[1], short)],
      }),
    ) catch {
      e => Err(e)
    })
    is Err(@model.SeriesLength(Base(8))),
  )
  assert_true(
    (Ok(build_with(inputs => { ..inputs, base: inputs.base.map(short), })) catch {
      e => Err(e)
    })
    is Err(@model.SeriesLength(Base(0))),
  )
}

///|
test "a geo model refuses settings out of range" {
  assert_true(
    (Ok(build_with(inputs => { ..inputs, max_lag: 105, })) catch {
      e => Err(e)
    })
    is Err(@model.MaxLag(105)),
  )
  assert_true(
    (Ok(build_with(inputs => { ..inputs, kpi_value: 0.0, })) catch {
      e => Err(e)
    })
    is Err(@model.KpiValue),
  )
  assert_true(
    (Ok(build_with(inputs => { ..inputs, coef_sd: [1.0, 1.0, 1.0], })) catch {
      e => Err(e)
    })
    is Err(@model.CoefSd),
  )
  let priors = { ..@model.Priors::default(), roi_sd: -1.0, }
  assert_true(
    (Ok(
      build_with(inputs => {
        ..inputs,
        channels: [
          inputs.channels[0],
          inputs.channels[1],
          @model.Channel::new(priors~),
        ],
      }),
    ) catch {
      e => Err(e)
    })
    is Err(@model.PriorOutOfRange(channel=2)),
  )
}

///|
test "a model of one geo refuses a series with more than one row" {
  assert_true(
    (Ok(
      build_with(inputs => {
        ..inputs,
        kpi: [inputs.kpi[0]],
        population: [inputs.population[0]],
        controls: [],
      }),
    ) catch {
      e => Err(e)
    })
    is Err(@model.SeriesLength(Spend(0))),
  )
  let one = (series : @model.GeoSeries) => {
    match series {
      PerGeo(rows) => @model.GeoSeries::PerGeo([rows[0]])
      Nationwide(_) => series
    }
  }
  let built = Ok(
    build_with(inputs => {
      ..inputs,
      kpi: [inputs.kpi[0]],
      population: [-1.0],
      spend: inputs.spend.map(one),
      media: inputs.media.map(one),
      controls: inputs.controls.map(one),
    }),
  ) catch {
    e => Err(e)
  }
  assert_true(built is Ok(National(_)))
}

///|
test "the parameters and decomposition of a geo model refuse a vector of the wrong length" {
  let data = geo_data(@testdata.GeoDataset::parse(@testdata.geo_small_fixture))
  let short : FixedArray[Double] = [1.0, 2.0, 3.0]
  let expected = data.n_params()
  let constrained = Ok(@model.geo_constrain(short, data)) catch { e => Err(e) }
  assert_true(constrained is Err(ThetaLength(expected=53, got=3)))
  assert_eq(expected, 53)
  let baseline = Ok(@model.geo_baseline(short, data)) catch { e => Err(e) }
  assert_true(baseline is Err(ThetaLength(expected=53, got=3)))
  let contributions = Ok(@model.geo_contributions(short, data)) catch {
    e => Err(e)
  }
  assert_true(contributions is Err(ThetaLength(expected=53, got=3)))
}
