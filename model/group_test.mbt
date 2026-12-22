///|
#derive(FromJson)
priv struct GroupGolden {
  group : Array[Int32]
  pooled : Array[Array[Int32]]
  n_params : Int32
  points : Array[Point]
}

///|
/// The config of weekly_mixed with the log ROIs of a group correlated by
/// `group_rho`.
fn grouped_config(
  dataset : @testdata.Dataset,
  group_rho : Double,
) -> @model.Config {
  {
    ..@testdata.fixture_config(dataset.kpi.length(), @testdata.weeks_per_year),
    group_rho,
  }
}

///|
test "the prior of a group matches group_prior.json" {
  let golden : GroupGolden = @json.from_json(
    @json.parse(@testdata.group_prior_golden),
  )
  let dataset = @testdata.Dataset::parse(@testdata.weekly_mixed_fixture)
  let data = dataset.model(
    grouped_config(dataset, 0.5),
    group=FixedArray::from_array(golden.group),
  )
  assert_eq(data.n_params(), golden.n_params)
  assert_eq(data.spec.pools.length(), golden.pooled.length())
  for g, members in golden.pooled {
    assert_eq(data.spec.pools[g], FixedArray::from_array(members))
  }
  let work = @model.Workspace::new(data)
  let grad = FixedArray::make(data.n_params(), 0.0)
  for point in golden.points {
    let logp = @model.logp_and_grad(point.theta, data, work, grad)
    assert_true(@num.within(logp, point.logp, 1.0e-10))
    for i, value in point.grad {
      assert_true(@num.within(grad[i], value, 1.0e-8))
    }
  }
}

///|
test "a group pools only its channels with an ROI, and nothing at rho 0" {
  let dataset = @testdata.Dataset::parse(@testdata.weekly_mixed_fixture)
  let pools = (rho : Double, group : FixedArray[Int32]) => {
    dataset.model(grouped_config(dataset, rho), group~).spec.pools
  }
  assert_eq(pools(0.0, [0, 0, 0, 0]).length(), 0)
  assert_eq(pools(0.5, [0, 0, 0, 0]), [[0, 1, 2]])
  assert_eq(pools(0.5, [1, -1, 1, 1]), [[0, 2]])
  assert_eq(pools(0.5, [0, 1, 2, 2]).length(), 0)
  // However large the numbers: only those used are visited.
  assert_eq(pools(0.5, [2147483646, -1, 2147483646, 2147483646]), [[0, 2]])
  let plain = dataset.model(grouped_config(dataset, 0.0))
  assert_eq(plain.spec.pool_of, [-1, -1, -1, -1])
  let grouped = dataset.model(grouped_config(dataset, 0.5), group=[1, -1, 1, 1])
  assert_eq(grouped.spec.pool_of, [0, -1, 0, -1])
}

///|
test "rho 0 is the independent prior exactly" {
  let dataset = @testdata.Dataset::parse(@testdata.weekly_mixed_fixture)
  let plain = dataset.model(grouped_config(dataset, 0.0))
  let grouped = dataset.model(grouped_config(dataset, 0.0), group=[0, 0, 0, 0])
  let theta = FixedArray::makei(plain.n_params(), i => 0.1 * (i % 5).to_double())
  let a = FixedArray::make(plain.n_params(), 0.0)
  let b = FixedArray::make(plain.n_params(), 0.0)
  let lp_a = @model.logp_and_grad(theta, plain, @model.Workspace::new(plain), a)
  let lp_b = @model.logp_and_grad(
    theta,
    grouped,
    @model.Workspace::new(grouped),
    b,
  )
  assert_eq(lp_a, lp_b)
  assert_eq(a, b)
}

///|
test "the builders refuse a rho outside [0, 1) and groups that do not fit" {
  let dataset = @testdata.Dataset::parse(@testdata.weekly_3ch_fixture)
  let config = @testdata.fixture_config(
    dataset.kpi.length(),
    @testdata.weeks_per_year,
  )
  let base = @model.base_design(dataset.kpi.length(), config, dataset.controls)
  let build = (group : FixedArray[Int32], group_rho : Double) => {
    let spend_only = Ok(
      @model.build_model_data(
        dataset.kpi,
        dataset.spend,
        base,
        config.max_lag,
        group~,
        group_rho~,
      ),
    ) catch {
      e => Err(e)
    }
    let described = Ok(
      @model.build_channel_model_data(
        dataset.kpi,
        dataset.spend,
        base,
        config.max_lag,
        Array::makei(dataset.spend.length(), _ => @model.Channel::new()),
        media=dataset.spend,
        group~,
        group_rho~,
      ),
    ) catch {
      e => Err(e)
    }
    (spend_only, described)
  }
  for rho in [-0.1, 1.0, @double.not_a_number] {
    let (a, b) = build([], rho)
    assert_true(a is Err(@model.GroupRho))
    assert_true(b is Err(@model.GroupRho))
  }
  for group in [FixedArray::make(2, 0), [0], [0, -2, 0]] {
    let (a, b) = build(group, 0.5)
    assert_true(a is Err(@model.Group))
    assert_true(b is Err(@model.Group))
  }
  let (a, _) = build([0, 0, -1], 0.5)
  assert_true(a is Ok(data) && data.spec.pools.length() == 1)
}
