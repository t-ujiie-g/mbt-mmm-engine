///|
#derive(FromJson)
priv struct GoldenTradeOff {
  correlation : Json
  partner : Int32
  trades_off : Bool
}

///|
/// `effect` is chains x draws x channels; absent when the draws are those of
/// the dataset in reliability.json.
#derive(FromJson)
priv struct TradeOffCase {
  name : String
  effect : Array[Array[Array[Double]]]?
  group_of : FixedArray[Int32]
  trade_offs : Array[GoldenTradeOff]
}

///|
#derive(FromJson)
priv struct LayersGolden {
  trade_off_correlation : Double
  trade_offs : Array[TradeOffCase]
}

///|
/// Every channel's draws, those of every chain pooled chain after chain.
fn pooled_channels(
  draws : Array[Array[Array[Double]]],
) -> Array[FixedArray[Double]] {
  let n = draws[0][0].length()
  Array::makei(n, c => {
    let all = []
    for chain in draws {
      for draw in chain {
        all.push(draw[c])
      }
    }
    FixedArray::from_array(all)
  })
}

///|
test "trade_offs match layers.json: partners and flags identical, correlations within 1e-12" {
  let golden : LayersGolden = @json.from_json(@json.parse(layers_golden))
  assert_eq(golden.trade_off_correlation, @reliability.TRADE_OFF_CORRELATION)
  let kept : Map[String, Array[Array[Array[Double]]]] = Map([])
  for case_ in cases() {
    let (dataset, expected) = case_
    kept[dataset.name] = expected.effect_draws
  }
  let mut flagged = 0
  for case_ in golden.trade_offs {
    let draws = match case_.effect {
      Some(effect) => effect
      None => kept.get(case_.name).unwrap()
    }
    let got = @reliability.trade_offs(pooled_channels(draws), case_.group_of)
    assert_eq(got.length(), case_.trade_offs.length())
    for i, want in case_.trade_offs {
      assert_eq(got[i].partner, want.partner)
      assert_eq(got[i].trades_off, want.trades_off)
      assert_true(same_correlation(got[i].correlation, want.correlation))
      if want.trades_off {
        flagged += 1
      }
    }
  }
  assert_true(flagged > 0)
}

///|
fn same_correlation(got : Double, want : Json) -> Bool {
  match want {
    Null => got.is_nan()
    Number(w, ..) => @num.within(got, w, 1.0e-12)
    _ => false
  }
}

///|
test "trade_offs: a channel outside any group, or alone in its group, has no partner" {
  let effect = [
    FixedArray::from_array([1.0, 2.0, 3.0]),
    FixedArray::from_array([3.0, 2.0, 1.0]),
    FixedArray::from_array([1.0, 3.0, 2.0]),
  ]
  let got = @reliability.trade_offs(effect, [-1, -1, 0])
  for t in got {
    assert_eq(t.partner, -1)
    assert_true(t.correlation.is_nan())
    assert_false(t.trades_off)
  }
  let paired = @reliability.trade_offs(effect, [0, 0, 1])
  assert_eq(paired[0].partner, 1)
  assert_true(paired[0].trades_off)
}

///|
test "lowest" {
  assert_eq(@reliability.lowest([High, Medium, High]), Medium)
  assert_eq(@reliability.lowest([Medium, Low]), Low)
  assert_eq(@reliability.lowest([High]), High)
  assert_eq(@reliability.lowest([]), Low)
}

///|
test "trade_offs: a tie goes to the first channel" {
  let a : FixedArray[Double] = [1.0, 2.0, 4.0, 3.0]
  let minus = FixedArray::makei(a.length(), i => -a[i])
  let got = @reliability.trade_offs([a, minus, minus], [0, 0, 0])
  assert_eq(got[0].partner, 1)
  assert_true(got[0].trades_off)
  assert_eq(got[1].partner, 0)
}

///|
test "trades_off has its name" {
  assert_eq(@reliability.Flag::TradesOff.name(), "trades_off")
  assert_false(@reliability.Flag::TradesOff.lowers_to_low())
}

///|
test "trade_offs: a correlation of exactly TRADE_OFF_CORRELATION does not trade off" {
  // Means 0, sum of products -1, sums of squares 2 and 2: r = -1 / 2.
  let a : FixedArray[Double] = [1.0, 0.0, -1.0]
  let b : FixedArray[Double] = [-1.0, 1.0, 0.0]
  let at = @reliability.trade_offs([a, b], [0, 0])
  assert_eq(at[0].correlation, @reliability.TRADE_OFF_CORRELATION)
  assert_false(at[0].trades_off)
  let c : FixedArray[Double] = [-1.0, 0.0, 1.0]
  let below = @reliability.trade_offs([a, c], [0, 0])
  assert_true(below[0].correlation < @reliability.TRADE_OFF_CORRELATION)
  assert_true(below[0].trades_off)
}
