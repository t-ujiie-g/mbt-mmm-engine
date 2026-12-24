///|
/// A plan that a forecast, a next move, the evaluation of an event, results over spans or response
/// curves over periods cannot use (MODEL.md "Forecast" and those sections). `BaseColumns` gives the
/// columns' expected and given number, or periods; `PeriodSet` -1 for an empty set.
pub suberror PlanError {
  Horizon(horizon~ : Int32)
  ControlPlan(control~ : Int32)
  MediaPlan(channel~ : Int32)
  FrequencyPlan(channel~ : Int32)
  BaseColumns(expected~ : Int32, got~ : Int32)
  SeriesLength(expected~ : Int32, got~ : Int32)
  NoDraws
  Replications(replications~ : Int32)
  ActualKpi
  Segment(first~ : Int32, days~ : Int32)
  EventLength(length~ : Int32)
  PeriodSet(period~ : Int32)
  Multiplier(value~ : Double)
  MultiplierCount(expected~ : Int32, got~ : Int32)
}
