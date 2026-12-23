///|
#derive(FromJson)
priv struct PooledCase {
  members : Array[Int32]
  mean : Json
  q05 : Json
  q50 : Json
  q95 : Json
}

///|
#derive(FromJson)
priv struct PooledDataset {
  config : GoldenConfig
  draws : Array[FixedArray[Double]]
  cases : Array[PooledCase]
}

///|
#derive(FromJson)
priv struct PooledGolden {
  weekly_3ch : PooledDataset
  weekly_mixed : PooledDataset
  weekly_count : PooledDataset
}

///|
#derive(FromJson)
priv struct LayersGolden {
  pooled_roi : PooledGolden
}

///|
fn pooled_cases() -> Array[(@model.ModelData, PooledDataset)] raise {
  let golden : LayersGolden = @json.from_json(
    @json.parse(@testdata.layers_golden),
  )
  let p = golden.pooled_roi
  [
    (spend_model(p.weekly_3ch.config), p.weekly_3ch),
    (
      channel_model(@testdata.weekly_mixed_fixture, p.weekly_mixed.config),
      p.weekly_mixed,
    ),
    (
      channel_model(@testdata.weekly_count_fixture, p.weekly_count.config),
      p.weekly_count,
    ),
  ]
}

///|
test "pooled_roi matches layers.json within 1e-10, NaN where it has null" {
  for case_ in pooled_cases() {
    let (data, dataset) = case_
    for expected in dataset.cases {
      let got = @post.pooled_roi(
        dataset.draws,
        National(data),
        expected.members,
      )
      assert_true(close(got.mean, number(expected.mean), 1.0e-10))
      assert_true(close(got.q05, number(expected.q05), 1.0e-10))
      assert_true(close(got.q50, number(expected.q50), 1.0e-10))
      assert_true(close(got.q95, number(expected.q95), 1.0e-10))
    }
  }
}

///|
test "the pooled roi of one channel is its roi" {
  let (data, dataset) = pooled_cases()[0]
  let results = @post.results(dataset.draws, National(data), [1.0])
  for c in 0..<data.n_channels() {
    let got = @post.pooled_roi(dataset.draws, National(data), [c])
    assert_true(@num.within(got.q50, results.channels[c].roi.q50, 1.0e-12))
    assert_true(@num.within(got.mean, results.channels[c].roi.mean, 1.0e-12))
  }
}

///|
test "pooled_roi raises on a draw of the wrong length" {
  let (data, dataset) = pooled_cases()[0]
  let short = [dataset.draws[0], FixedArray::make(3, 0.0)]
  let raised = try {
    let _ = @post.pooled_roi(short, National(data), [0])
    false
  } catch {
    error => error is @model.ThetaLength(..)
  }
  assert_true(raised)
}

///|
test "no member with spend gives a missing summary" {
  let (data, dataset) = pooled_cases()[0]
  assert_true(@post.pooled_roi(dataset.draws, National(data), []).q50.is_nan())
}

///|
test "the pooled roi is in value per spend when a unit of the KPI is worth more than 1" {
  let (_, dataset) = pooled_cases()[1]
  let valued = {
    ..@testdata.Dataset::parse(@testdata.weekly_mixed_fixture),
    kpi_value: Some(4.0),
  }.model(to_config(dataset.config))
  let results = @post.results(dataset.draws, National(valued), [1.0])
  for c in 0..<valued.n_channels() {
    guard valued.spec.spend_total[c] > 0.0 else { continue }
    let got = @post.pooled_roi(dataset.draws, National(valued), [c])
    assert_true(@num.within(got.q50, results.channels[c].roi.q50, 1.0e-12))
  }
}
