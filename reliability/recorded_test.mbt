///|
/// What recorded.json holds of the inputs of a KPI with periods without a record.
#derive(FromJson)
priv struct RecordedInputs {
  calendar_shares : Array[Json]
  data_flags : GoldenData
  controls : Array[FixedArray[Double]]
  control_correlations : Array[Json]
  kpi_like : Array[Int32]
  peaks_kpi : Array[Json]
  peaks : Array[Array[Int32]]
}

///|
test "the inputs with periods without a record match recorded.json: flags and runs identical, values within 1e-9" {
  for case_ in @testdata.recorded_cases() {
    let { dataset, model, .. } = case_
    let { recorded, kpi, media, .. } = dataset
    let year = @testdata.weeks_per_year
    let want : RecordedInputs = @json.from_json(case_.entry("inputs"))
    for i, x in [kpi, ..media] {
      let share = @reliability.calendar_share(x, year, recorded~)
      assert_true(same_number(share, want.calendar_shares[i], 1.0e-9))
    }
    let flags = @reliability.data_flags(
      media,
      model.spec().n_base(),
      kpi,
      year,
      recorded~,
    )
    check_data_flags(flags, want.data_flags)
    let known = @num.select(kpi, recorded)
    let controls = want.controls.map(x => @num.select(x, recorded))
    let r = @reliability.control_correlations(known, controls)
    for k, value in want.control_correlations {
      assert_true(same_number(r[k], value, 1.0e-9))
    }
    assert_eq(@reliability.kpi_like_controls(known, controls), want.kpi_like)
    let peaks_kpi = FixedArray::makei(want.peaks_kpi.length(), t => {
      if want.peaks_kpi[t] is Number(y, ..) {
        y
      } else {
        @double.not_a_number
      }
    })
    let runs = @reliability.recurring_peaks(peaks_kpi, year, recorded~)
    assert_eq(runs.map(run => [run.first, run.length]), want.peaks)
  }
}

///|
test "calendar_share needs each bin recorded twice on average, and divides by the bins recorded" {
  let y : FixedArray[Double] = [
    1.0, 5.0, 0.0, 0.0, 2.0, 6.0, 0.0, 0.0, 3.0, 4.0, 0.0, 0.0,
  ]
  let both = FixedArray::makei(12, t => t % 4 < 2)
  let share = @reliability.calendar_share(y, 4.0, recorded=both)
  assert_true(@num.within(share, 1.0 - 4.0 / 4.0 / (17.5 / 5.0), 1.0e-12))
  let once = FixedArray::makei(12, t => t < 4 || t == 5)
  assert_true(@reliability.calendar_share(y, 4.0, recorded=once).is_nan())
  let flags = @reliability.data_flags([y], 1, y, 4.0, recorded=once)
  assert_true(flags.channels[0].flags.contains(SeasonUnchecked))
  assert_eq(flags.points_per_effect, 2.5)
}

///|
test "season_correlation reads a pair of years where both are recorded, twice at least" {
  let x : FixedArray[Double] = [1.0, 2.0, 4.0, 3.0, 5.0, 1.0]
  let kpi : FixedArray[Double] = [2.0, 1.0, 5.0, 1.0, 3.0, 0.0]
  let of = (recorded : FixedArray[Bool]) => {
    @reliability.season_correlation(x, kpi, 3.0, recorded~)
  }
  assert_true(
    @num.within(of([true, true, true, true, true, false]), 0.0, 1.0e-15),
  )
  assert_true(of([true, true, true, true, false, false]).is_nan())
}

///|
test "recurring_peaks of a KPI without a record is none" {
  let kpi = FixedArray::makei(12, t => t.to_double())
  let none = FixedArray::make(12, false)
  assert_eq(@reliability.recurring_peaks(kpi, 4.0, recorded=none), [])
}
