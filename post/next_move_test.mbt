///|
#derive(FromJson)
priv struct NextMoveCase {
  media : Array[Array[Double]]
  ratio : Array[Double]
  effective_draws : Double
  draws : Int32
}

///|
/// `future_base`, `media` and `frequency` are periods x columns.
#derive(FromJson)
priv struct NextMoveEntry {
  config : GoldenConfig
  draws : Array[FixedArray[Double]]
  future_base : Array[Array[Double]]
  frequency : Array[Array[Double]]?
  seed : Int32
  replications : Int32
  cases : Array[NextMoveCase]
}

///|
#derive(FromJson)
priv struct NextMoveDatasets {
  weekly_3ch : NextMoveEntry
  weekly_mixed : NextMoveEntry
}

///|
#derive(FromJson)
priv struct NextMoveGolden {
  datasets : NextMoveDatasets
}

///|
/// Each dataset of next_move.json with its model.
fn next_move_cases() -> Array[(@model.ModelData, NextMoveEntry)] raise {
  let golden : NextMoveGolden = @json.from_json(
    @json.parse(@testdata.next_move_golden),
  )
  let sets = golden.datasets
  [
    (spend_model(sets.weekly_3ch.config), sets.weekly_3ch),
    (
      channel_model(@testdata.weekly_mixed_fixture, sets.weekly_mixed.config),
      sets.weekly_mixed,
    ),
  ]
}

///|
/// The plan of a case, one series per channel and per baseline column.
fn next_move_plan(
  data : @model.ModelData,
  entry : NextMoveEntry,
  want : NextMoveCase,
) -> (
  Array[FixedArray[Double]],
  Array[FixedArray[Double]],
  Array[FixedArray[Double]],
) {
  let c = data.n_channels()
  let base = Array::makei(data.n_base(), j => column_of(entry.future_base, j))
  let media = Array::makei(c, i => column_of(want.media, i))
  let frequency = match entry.frequency {
    Some(table) => Array::makei(c, i => column_of(table, i))
    None => []
  }
  (base, media, frequency)
}

///|
test "next_move matches next_move.json within 1e-9" {
  assert_eq(@post.NEXT_MOVE_REPLICATIONS, 30)
  for case_ in next_move_cases() {
    let (data, entry) = case_
    for want in entry.cases {
      let (base, media, frequency) = next_move_plan(data, entry, want)
      let got = @post.next_move(
        entry.draws,
        data,
        base,
        media,
        frequency~,
        seed=entry.seed.to_uint64(),
        replications=entry.replications,
      )
      assert_true(all_close(got.ratio, want.ratio, 1.0e-9))
      assert_true(
        @num.within(got.effective_draws, want.effective_draws, 1.0e-9),
      )
      assert_eq(got.draws, want.draws)
    }
  }
}

///|
test "a plan of no periods leaves every interval as it is" {
  let (data, entry) = next_move_cases()[0]
  let base = Array::makei(data.n_base(), _ => FixedArray::make(0, 0.0))
  let media = Array::makei(data.n_channels(), _ => FixedArray::make(0, 0.0))
  let got = @post.next_move(
    entry.draws[:50].to_owned(),
    data,
    base,
    media,
    seed=1,
    replications=3,
  )
  assert_eq(got.ratio, [1.0, 1.0, 1.0])
  assert_eq(got.effective_draws, 50.0)
  assert_eq(got.draws, 50)
}

///|
test "next_move follows its seed, and refuses no draws, no replication and a bad plan" {
  let (data, entry) = next_move_cases()[0]
  let want = entry.cases[0]
  let (base, media, _) = next_move_plan(data, entry, want)
  let draws = entry.draws[:40].to_owned()
  let run = seed => {
    @post.next_move(draws, data, base, media, seed~, replications=4)
  }
  let a = run(7)
  assert_eq(a.ratio, run(7).ratio)
  assert_true(a.ratio != run(8).ratio)
  assert_true(a.effective_draws >= 1.0 && a.effective_draws <= 40.0)
  let refused = (draws : Array[FixedArray[Double]], media) => {
    try {
      let _ = @post.next_move(draws, data, base, media, seed=7)
      "accepted"
    } catch {
      @post.NoDraws => "no draws"
      @post.MediaPlan(channel~) => "media \{channel}"
      _ => "other"
    }
  }
  assert_eq(refused([], media), "no draws")
  assert_eq(refused(draws, media.map(series => series.map(v => -v))), "media 0")
  let none = try {
    let _ = @post.next_move(draws, data, base, media, seed=7, replications=0)
    "accepted"
  } catch {
    @post.Replications(replications~) => "replications \{replications}"
    _ => "other"
  }
  assert_eq(none, "replications 0")
}

///|
test "next_move takes a single draw and a single replication" {
  let (data, entry) = next_move_cases()[0]
  let (base, media, _) = next_move_plan(data, entry, entry.cases[0])
  let one = @post.next_move(
    [entry.draws[0]],
    data,
    base,
    media,
    seed=7,
    replications=1,
  )
  assert_eq(one.draws, 1)
  assert_eq(one.effective_draws, 1.0)
  for ratio in one.ratio {
    assert_true(ratio.is_nan())
  }
  let once = @post.next_move(
    entry.draws[:40].to_owned(),
    data,
    base,
    media,
    seed=7,
    replications=1,
  )
  assert_true(once.effective_draws >= 1.0 && once.effective_draws <= 40.0)
  for ratio in once.ratio {
    assert_true(ratio.is_finite() && ratio > 0.0)
  }
}

///|
test "an interval of no width before has no ratio" {
  let (data, entry) = next_move_cases()[0]
  let (base, media, _) = next_move_plan(data, entry, entry.cases[0])
  let same = Array::make(20, entry.draws[0])
  let got = @post.next_move(same, data, base, media, seed=7, replications=2)
  for ratio in got.ratio {
    assert_true(ratio.is_nan())
  }
  assert_eq(got.effective_draws, 20.0)
}

///|
test "next_move keeps its weights finite over a long plan" {
  let (data, entry) = next_move_cases()[0]
  let periods = 520
  let base = Array::makei(data.n_base(), j => {
    FixedArray::make(periods, entry.future_base[0][j])
  })
  let media = Array::makei(data.n_channels(), i => {
    FixedArray::make(periods, data.spec.media_median[i] * 3.0)
  })
  let got = @post.next_move(
    entry.draws[:60].to_owned(),
    data,
    base,
    media,
    seed=7,
    replications=3,
  )
  assert_true(got.effective_draws >= 1.0)
  for ratio in got.ratio {
    assert_true(ratio.is_finite())
  }
}
