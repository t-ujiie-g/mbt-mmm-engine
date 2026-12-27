///|
#derive(FromJson)
priv struct ReallocationDataset {
  config : GoldenConfig
  draws : Array[FixedArray[Double]]
  cases : Array[GoldenReallocation]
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
test "reallocate matches reallocation.json: steps identical, values within 1e-10" {
  for entry in reallocation_cases() {
    let (data, dataset) = entry
    assert_eq(dataset.cases.length(), 4)
    for want in dataset.cases {
      let got = run_reallocation(dataset.draws, National(data), want)
      check_all_but_uplift(got, want)
      // The uplift is a difference of two close totals: its tolerance is
      // relative to them, not to itself.
      let scale = number(want.total_before.mean).abs()
      assert_true(
        (got.uplift.mean - number(want.uplift.mean)).abs() <= 1.0e-10 * scale,
      )
    }
  }
}

///|
test "reallocate gives out the budget within a step per channel and keeps every bound" {
  for entry in reallocation_cases() {
    let (data, dataset) = entry
    for case_ in dataset.cases {
      let got = run_reallocation(dataset.draws, National(data), case_)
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
test "reallocate takes the step that ends exactly at the upper bound" {
  let (data, dataset) = reallocation_cases()[0]
  let c = data.n_channels()
  let upper = FixedArray::makei(c, i => if i == 0 { 1.0 } else { 0.0 })
  let got = @post.reallocate(
    dataset.draws,
    National(data),
    lower=FixedArray::make(c, 0.0),
    upper~,
    steps=4,
  )
  assert_eq(
    got.steps_taken,
    FixedArray::makei(c, i => if i == 0 { 4 } else { 0 }),
  )
  assert_eq(got.spend_after[0], got.spend_before[0])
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
  let (_, entry) = reallocation_cases()[1]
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
  let (data, dataset) = reallocation_cases()[0]
  let draws = [dataset.draws[0]]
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
  let past = @post.MAX_REALLOCATION_STEPS + 1
  assert_eq(refused(ones, ones, None, past), "steps \{past}")
}

///|
test "reallocate without draws is refused" {
  let (data, _) = reallocation_cases()[0]
  let spend = Array::makei(data.n_channels(), _ => {
    FixedArray::make(data.y.length(), 1.0)
  })
  for periods in [None, Some([0, 1])] {
    let raised = try {
      let _ = match periods {
        None => @post.reallocate([], National(data))
        Some(periods) =>
          @post.reallocate_periods([], National(data), spend, periods)
      }
      false
    } catch {
      @post.NoDraws => true
      _ => false
    }
    assert_true(raised)
  }
}

///|
/// Each of `cases` is a `ReallocationSet` and a `GoldenReallocation`.
#derive(FromJson)
priv struct ReallocationPeriodsEntry {
  draws : Array[Array[FixedArray[Double]]]
  moved_by : Array[Array[Int32]]
  cases : Array[Json]
}

///|
#derive(FromJson)
priv struct ReallocationSet {
  periods : Array[Int32]
  boundary : Array[Json]
}

///|
#derive(FromJson)
priv struct ReallocationPeriodsGolden {
  steps : Int32
  datasets : Map[String, ReallocationPeriodsEntry]
}

///|
/// The spend after of each channel over its spend before, 1 without spend.
fn new_multipliers(got : @post.Reallocation) -> FixedArray[Double] {
  got.spend_before.mapi((i, before) => {
    if before > 0.0 {
      got.spend_after[i] / before
    } else {
      1.0
    }
  })
}

///|
test "reallocate_periods matches reallocation_periods.json, and its uplift is the trial of the new amounts" {
  let { steps, datasets, } : ReallocationPeriodsGolden = @json.from_json(
    @json.parse(@testdata.reallocation_periods_golden),
  )
  assert_eq(datasets.length(), 4)
  for name, entry in datasets {
    let (model, spend, mediators) = over_periods_case(
      name,
      entry.draws,
      entry.moved_by,
    )
    let draws = entry.draws[0]
    for case_ in entry.cases {
      let { periods, boundary, } : ReallocationSet = @json.from_json(case_)
      let want : GoldenReallocation = @json.from_json(case_)
      let got = @post.reallocate_periods(
        draws,
        model,
        spend,
        periods,
        budget?=want.budget_asked,
        lower?=want.lower,
        upper?=want.upper,
        steps~,
        mediators~,
      )
      check_all_but_uplift(got, want)
      for i, end in boundary {
        assert_true(close(got.boundary[i], number(end), 1.0e-12))
      }
      // The uplift is a difference of two close totals: its tolerance is relative to them.
      let within = 1.0e-10 * number(want.total_before.mean).abs()
      assert_true((got.uplift.mean - number(want.uplift.mean)).abs() <= within)
      let trial = @post.period_trial(
        draws,
        model,
        spend,
        periods,
        new_multipliers(got),
        mediators~,
      )
      assert_true((got.uplift.mean - trial.total.mean).abs() <= within)
      assert_true((got.uplift.q05 - trial.total.q05).abs() <= within)
      assert_true((got.uplift.q95 - trial.total.q95).abs() <= within)
    }
  }
}

///|
/// Checks that `every`, over every period, gives what `whole`, over the whole data, does.
fn check_same_split(
  every : @post.Reallocation,
  whole : @post.Reallocation,
) -> Unit raise {
  assert_eq(every.steps_taken, whole.steps_taken)
  assert_true(@num.within(every.budget, whole.budget, 1.0e-12))
  for i, before in whole.spend_before {
    if before > 0.0 {
      let (got, want) = (
        every.contribution_after[i],
        whole.contribution_after[i],
      )
      assert_true(@num.within(got.mean, want.mean, 1.0e-10))
    }
  }
  assert_true(
    (every.uplift.mean - whole.uplift.mean).abs() <=
    1.0e-10 * whole.total_before.mean.abs(),
  )
}

///|
test "over every period the reallocation is that of the whole data, with media before the KPI only over the rest" {
  let (_, entry) = reallocation_cases()[1]
  let dataset = @testdata.Dataset::parse(@testdata.weekly_mixed_fixture)
  let split = (dataset : @testdata.Dataset) => {
    let model = @model.Model::National(dataset.model(to_config(entry.config)))
    let periods = Array::makei(dataset.kpi.length(), t => t)
    let draws = entry.draws
    let spend = dataset.spend
    (
      @post.reallocate_periods(draws, model, spend, periods, steps=100),
      @post.reallocate(draws, model, steps=100),
    )
  }
  let (every, whole) = split(dataset)
  check_same_split(every, whole)
  for i, end in whole.boundary {
    if whole.spend_before[i] > 0.0 {
      assert_eq(end, 1.0)
      assert_eq(every.boundary[i], 1.0)
    } else {
      assert_true(end.is_nan() && every.boundary[i].is_nan())
    }
  }
  let (later, with_history) = split(dataset.with_history(10))
  assert_true(
    later.contribution_before[0].mean < with_history.contribution_before[0].mean,
  )
  let runs = funnel_runs().filter(run => run.golden.weeks_before == 0)
  assert_true(runs.length() > 0)
  for run in runs {
    let draws = run.golden.draws[0]
    let mediators = run.mediators
    let spend = run.spend()
    let periods = Array::makei(spend[0].length(), t => t)
    check_same_split(
      @post.reallocate_periods(
        draws,
        run.model,
        spend,
        periods,
        steps=100,
        mediators~,
      ),
      @post.reallocate(draws, run.model, steps=100, mediators~),
    )
  }
}

///|
test "a set in which nothing or one channel was spent moves nothing or that channel alone" {
  let (data, entry) = reallocation_cases()[0]
  let spend = @testdata.Dataset::parse(@testdata.weekly_3ch_fixture).spend.mapi((
      i,
      series,
    ) => series.mapi((t, v) => if t < 3 || (t < 6 && i > 0) { 0.0 } else { v }),
  )
  let over = (periods : Array[Int32]) => {
    @post.reallocate_periods(
      entry.draws,
      National(data),
      spend,
      periods,
      steps=10,
    )
  }
  let none = over([0, 1])
  assert_eq(none.budget, 0.0)
  assert_eq(none.spend_after, [0.0, 0.0, 0.0])
  assert_eq(none.total_after.mean, 0.0)
  assert_eq(none.uplift.mean, 0.0)
  assert_true(none.boundary.iter().all(end => end.is_nan()))
  let one = over([4, 5])
  assert_true(one.contribution_before[0].mean > 0.0)
  assert_eq(one.contribution_before[1].mean, 0.0)
  assert_eq(one.contribution_after[2].mean, 0.0)
  assert_true(@num.within(one.spend_after[0], one.budget, 1.0e-12))
  assert_true(one.roi_after[1].mean.is_nan())
}

///|
test "reallocate_periods refuses an empty set, a period outside the data or given twice, and a bad budget" {
  let (data, entry) = reallocation_cases()[0]
  let spend = @testdata.Dataset::parse(@testdata.weekly_3ch_fixture).spend
  let refusal = (periods : Array[Int32], budget : Double) => {
    Ok(
      @post.reallocate_periods(
        entry.draws,
        National(data),
        spend,
        periods,
        budget~,
      ),
    ) catch {
      e => Err(e)
    }
  }
  let t = data.n_times()
  for case_ in [([], -1), ([-1], -1), ([t], t), ([4, 5, 4], 4)] {
    assert_true(
      refusal(case_.0, 1.0) is Err(@post.PeriodSet(period=p)) && p == case_.1,
    )
  }
  assert_true(refusal([4], -1.0) is Err(@post.Budget))
}
