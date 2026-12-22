///|
/// The model of weekly_mixed: search, display, video (reach and frequency)
/// and posts (a share).
fn mixed_model() -> @model.ModelData raise {
  @testdata.Dataset::parse(@testdata.weekly_mixed_fixture).fixture_model()
}

///|
test "effect_prior_variance: roi_sd squared, or the variance of a Beta share's logit" {
  let data = mixed_model()
  let got = effect_prior_variance(data.spec)
  for i in 0..<data.n_channels() {
    if data.spec.is_share[i] {
      assert_true(
        @num.within(
          got[i],
          @num.trigamma(@model.SHARE_A) + @num.trigamma(@model.SHARE_B),
          1.0e-15,
        ),
      )
    } else {
      assert_eq(got[i], data.spec.roi_sd[i] * data.spec.roi_sd[i])
    }
  }
}
