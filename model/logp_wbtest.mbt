///|
test "log_sigmoid stays finite where exp overflows" {
  assert_eq(log_sigmoid(-800.0), -800.0)
  assert_eq(log_sigmoid(800.0), 0.0)
  assert_true(@num.within(log_sigmoid(0.0), -@num.log(2.0), 1.0e-15))
}
