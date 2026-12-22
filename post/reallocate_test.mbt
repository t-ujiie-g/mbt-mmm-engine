///|
#derive(FromJson)
priv struct ReallocationSummaries {
  mean : Json
  q05 : Json
  q50 : Json
  q95 : Json
}

///|
#derive(FromJson)
priv struct ReallocationCase {
  budget_asked : Double?
  lower : FixedArray[Double]?
  upper : FixedArray[Double]?
  budget : Double
  spend_before : Array[Double]
  spend_after : Array[Double]
  steps_taken : FixedArray[Int32]
  contribution_before : ReallocationSummaries
  contribution_after : ReallocationSummaries
  roi_after : ReallocationSummaries
  total_before : ReallocationSummaries
  total_after : ReallocationSummaries
  uplift : ReallocationSummaries
}

///|
#derive(FromJson)
priv struct ReallocationDataset {
  config : GoldenConfig
  draws : Array[FixedArray[Double]]
  cases : Array[ReallocationCase]
}

///|
#derive(FromJson)
priv struct ReallocationGolden {
  weekly_3ch : ReallocationDataset
  weekly_mixed : ReallocationDataset
}

///|
fn reallocation_cases() -> Array[(@model.ModelData, ReallocationDataset)] raise {
  let golden : ReallocationGolden = @json.from_json(
    @json.parse(@testdata.reallocation_golden),
  )
  [
    (spend_model(golden.weekly_3ch.config), golden.weekly_3ch),
    (
      channel_model(@testdata.weekly_mixed_fixture, golden.weekly_mixed.config),
      golden.weekly_mixed,
    ),
  ]
}

///|
fn as_summary(expected : ReallocationSummaries) -> GoldenSummary {
  {
    mean: expected.mean,
    q05: expected.q05,
    q50: expected.q50,
    q95: expected.q95,
  }
}

///|
/// The whole of a summary's value, for a summary of a single number.
fn whole(value : Json) -> Json raise {
  guard value is (Number(_, ..) | Null) else { fail("not a single value") }
  value
}

///|
fn run_case(
  data : @model.ModelData,
  dataset : ReallocationDataset,
  case_ : ReallocationCase,
) -> @post.Reallocation raise {
  match case_.budget_asked {
    Some(budget) =>
      @post.reallocate(
        dataset.draws,
        National(data),
        budget~,
        lower?=case_.lower,
        upper?=case_.upper,
      )
    None =>
      @post.reallocate(
        dataset.draws,
        National(data),
        lower?=case_.lower,
        upper?=case_.upper,
      )
  }
}

///|
test "reallocate matches reallocation.json: steps identical, values within 1e-10" {
  for entry in reallocation_cases() {
    let (data, dataset) = entry
    assert_eq(dataset.cases.length(), 4)
    for case_ in dataset.cases {
      let got = run_case(data, dataset, case_)
      assert_eq(got.steps_taken, case_.steps_taken)
      assert_true(@num.within(got.budget, case_.budget, 1.0e-12))
      assert_true(all_close(got.spend_before, case_.spend_before, 1.0e-12))
      assert_true(all_close(got.spend_after, case_.spend_after, 1.0e-12))
      for i in 0..<data.n_channels() {
        let at = v => item(v, i)
        assert_true(
          summary_close(
            got.contribution_before[i],
            as_summary(case_.contribution_before),
            at,
            1.0e-10,
          ),
        )
        assert_true(
          summary_close(
            got.contribution_after[i],
            as_summary(case_.contribution_after),
            at,
            1.0e-10,
          ),
        )
        assert_true(
          summary_close(
            got.roi_after[i],
            as_summary(case_.roi_after),
            at,
            1.0e-10,
          ),
        )
      }
      assert_true(
        summary_close(
          got.total_before,
          as_summary(case_.total_before),
          whole,
          1.0e-10,
        ),
      )
      assert_true(
        summary_close(
          got.total_after,
          as_summary(case_.total_after),
          whole,
          1.0e-10,
        ),
      )
      // The uplift is a difference of two close totals: its tolerance is
      // relative to them, not to itself.
      let scale = number(case_.total_before.mean).abs()
      assert_true(
        (got.uplift.mean - number(case_.uplift.mean)).abs() <= 1.0e-10 * scale,
      )
    }
  }
}

///|
test "reallocate gives out the budget within a step per channel and keeps every bound" {
  for entry in reallocation_cases() {
    let (data, dataset) = entry
    for case_ in dataset.cases {
      let got = run_case(data, dataset, case_)
      // The bounds are those of the present spend scaled to the budget asked.
      let present = @num.sum(got.spend_before)
      let g = case_.budget_asked.unwrap_or(present) / present
      let step_size = (
          got.budget -
          Array::makei(data.n_channels(), i => {
            let lower = match case_.lower {
              Some(l) => l[i]
              None => 1.0 - @post.REALLOCATION_RANGE
            }
            lower * (g * got.spend_before[i])
          }).fold(init=0.0, (a, b) => a + b)
        ) /
        @post.REALLOCATION_STEPS.to_double()
      let given = @num.sum(got.spend_after)
      assert_true(given <= got.budget * (1.0 + 1.0e-12))
      assert_true(
        got.budget - given <=
        data.n_channels().to_double() * step_size + 1.0e-9 * got.budget,
      )
      for i in 0..<data.n_channels() {
        let spend = got.spend_before[i]
        if spend == 0.0 {
          assert_eq(got.spend_after[i], 0.0)
          assert_true(got.roi_after[i].mean.is_nan())
          continue
        }
        let upper = match case_.upper {
          Some(u) => u[i]
          None => 1.0 + @post.REALLOCATION_RANGE
        }
        assert_true(got.spend_after[i] <= upper * (g * spend))
      }
    }
  }
}

///|
test "reallocate at the present budget does no worse than the present spend" {
  for entry in reallocation_cases() {
    let (data, dataset) = entry
    let got = @post.reallocate(dataset.draws, National(data))
    assert_true(
      @num.within(got.budget, @num.sum(data.spec.spend_total), 1.0e-12),
    )
    assert_true(got.uplift.mean >= 0.0)
    // With no room to move, nothing moves.
    let still = @post.reallocate(
      dataset.draws,
      National(data),
      lower=FixedArray::make(data.n_channels(), 1.0),
      upper=FixedArray::make(data.n_channels(), 1.0),
    )
    for i, spend in still.spend_before {
      assert_true(@num.within(still.spend_after[i], spend, 1.0e-12))
    }
    assert_true(@num.within(still.uplift.mean, 0.0, 1.0e-9))
  }
}

///|
test "reallocate's bounds follow the budget: half the budget moves each channel about half its spend" {
  let (data, dataset) = reallocation_cases()[0]
  let present = @num.sum(data.spec.spend_total)
  let got = @post.reallocate(
    dataset.draws,
    National(data),
    budget=0.5 * present,
  )
  assert_eq(got.budget, 0.5 * present)
  let lower = 1.0 - @post.REALLOCATION_RANGE
  let upper = 1.0 + @post.REALLOCATION_RANGE
  for i, spend in data.spec.spend_total {
    let scaled = 0.5 * spend
    assert_true(got.spend_after[i] >= lower * scaled)
    assert_true(got.spend_after[i] <= upper * scaled)
  }
  let zero = @post.reallocate(dataset.draws, National(data), budget=0.0)
  assert_eq(zero.budget, 0.0)
  assert_eq(zero.steps_taken, FixedArray::make(data.n_channels(), 0))
  for spend in zero.spend_after {
    assert_eq(spend, 0.0)
  }
}

///|
test "reallocate brings a budget its bounds leave out to the nearer end and takes no step" {
  let (data, dataset) = reallocation_cases()[0]
  let present = @num.sum(data.spec.spend_total)
  let c = data.n_channels()
  let got = @post.reallocate(
    dataset.draws,
    National(data),
    budget=present,
    lower=FixedArray::make(c, 1.2),
    upper=FixedArray::make(c, 1.5),
  )
  let mut low_total = 0.0
  for spend in data.spec.spend_total {
    low_total += 1.2 * (1.0 * spend)
  }
  assert_eq(got.budget, low_total)
  assert_eq(got.steps_taken, FixedArray::make(c, 0))
  for i, spend in data.spec.spend_total {
    assert_eq(got.spend_after[i], 1.2 * spend)
  }
}

///|
test "reallocate's ROI after is in currency per currency for a KPI with a value" {
  let golden : ReallocationGolden = @json.from_json(
    @json.parse(@testdata.reallocation_golden),
  )
  let entry = golden.weekly_mixed
  let dataset = @testdata.Dataset::parse(@testdata.weekly_mixed_fixture)
  let data = { ..dataset, kpi_value: Some(4.0), }.model(to_config(entry.config))
  let c = data.n_channels()
  let held = FixedArray::make(c, 1.0)
  let got = @post.reallocate(
    entry.draws,
    National(data),
    lower=held,
    upper=held,
  )
  for i in 0..<c {
    guard data.spec.spend_total[i] > 0.0 else { continue }
    let roi = @post.summarize(
      FixedArray::makei(entry.draws.length(), d => {
        @model.constrain(entry.draws[d], data).roi[i]
      }),
    )
    assert_true(@num.within(got.roi_after[i].mean, roi.mean, 1.0e-12))
    assert_true(@num.within(got.roi_after[i].q50, roi.q50, 1.0e-12))
  }
}

///|
test "reallocate raises on bounds that are not one per channel" {
  let (data, dataset) = reallocation_cases()[0]
  let raised = try {
    let _ = @post.reallocate(dataset.draws, National(data), lower=[0.5])
    None
  } catch {
    @post.BoundsLength(expected~, got~) => Some((expected, got))
    _ => None
  }
  assert_eq(raised, Some((data.n_channels(), 1)))
}

///|
test "reallocate refuses bounds, a budget or steps it cannot use" {
  let golden : ReallocationGolden = @json.from_json(
    @json.parse(@testdata.reallocation_golden),
  )
  let data = spend_model(golden.weekly_3ch.config)
  let draws = [golden.weekly_3ch.draws[0]]
  let c = data.n_channels()
  let ones = FixedArray::make(c, 1.0)
  let filled = (v : Double) => FixedArray::make(c, v)
  let refused = (
    lower : FixedArray[Double],
    upper : FixedArray[Double],
    budget : Double?,
    steps : Int32,
  ) => {
    try {
      let _ = @post.reallocate(
        draws,
        National(data),
        lower~,
        upper~,
        budget?,
        steps~,
      )
      "accepted"
    } catch {
      @post.BoundsLength(..) => "length"
      @post.Bounds(channel~) => "bounds \{channel}"
      @post.Budget => "budget"
      @post.Steps(steps~) => "steps \{steps}"
      _ => "other"
    }
  }
  assert_eq(refused(filled(0.0), ones, None, 1), "accepted")
  assert_eq(refused([1.0], ones, None, 10), "length")
  assert_eq(refused(filled(-0.1), ones, None, 10), "bounds 0")
  assert_eq(refused(filled(1.2), ones, None, 10), "bounds 0")
  assert_eq(refused(ones, filled(@double.infinity), None, 10), "bounds 0")
  assert_eq(refused(filled(@double.not_a_number), ones, None, 10), "bounds 0")
  let mixed = ones.copy()
  mixed[2] = 0.5
  assert_eq(refused(ones, mixed, None, 10), "bounds 2")
  assert_eq(refused(ones, ones, Some(@double.not_a_number), 10), "budget")
  assert_eq(refused(ones, ones, Some(@double.infinity), 10), "budget")
  assert_eq(refused(ones, ones, Some(-1.0), 10), "budget")
  assert_eq(refused(ones, ones, None, 0), "steps 0")
}
