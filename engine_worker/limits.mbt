// The limits the engine holds inputs and runs to, for the messages of a page.

///|
/// Writes the limits the engine holds inputs and runs to, as 30 f64s in the
/// order of FORMATS.md "Engine exports" (`npm/src/limits.ts` holds a copy).
/// Returns 30.
#export_name("mmm_limits")
pub fn limits() -> Int32 {
  written([
    @table.MAX_FILE_BYTES.to_double(),
    @table.MAX_ROWS.to_double(),
    @table.MAX_COLUMNS.to_double(),
    @table.MAX_FIELD_LENGTH.to_double(),
    @table.MAX_CELLS.to_double(),
    @table.MIN_YEAR.to_double(),
    @table.MAX_YEAR.to_double(),
    @table.MIN_PERIODS.to_double(),
    @table.MAX_SPLIT_CHANNELS.to_double(),
    @reliability.MIN_ACTIVE_PERIODS.to_double(),
    @reliability.INTERVAL_MEDIUM,
    @reliability.INTERVAL_LOW,
    @reliability.MAX_DIVERGENT_SHARE,
    @reliability.RATIO_LOW,
    @table.MAX_SPLIT_VALUES.to_double(),
    @reliability.KPI_SEASON_SHARE,
    @reliability.MIN_EFFECT_SHARE,
    @post.EVENT_PACE_DAYS.to_double(),
    @post.EVENT_CHECKS.to_double(),
    @reliability.EVENT_CHECK_BAND,
    @reliability.EVENT_CHECKS_LOW.to_double(),
    @table.DAYS_PER_YEAR,
    @reliability.EVENT_CHECK_WIDTH,
    @reliability.KPI_LIKE_CORRELATION,
    @reliability.EVENT_USUAL_CHANGE,
    @model.MAX_GEOS.to_double(),
    @reliability.CHANNEL_SEASON_SHARE,
    @reliability.SEASON_CORRELATION,
    @table.MIN_GAP_DAYS.to_double(),
    @post.MAX_GEO_PLAN.to_double(),
  ])
}
