// The run the time target is about (VISION §2): weekly_10ch, every channel spend with an ROI.
import { WEEKS_PER_YEAR, readDataset } from "./harness.mjs";

// Its one control column is the promotion flag.
export const dataset = readDataset("weekly_10ch", {}, 1);

export const model = {
  kpi: dataset.kpi,
  controls: dataset.controls,
  channels: dataset.spend.map((spend) => ({ variable: "media", effect: "roi", spend, media: spend })),
  periodsPerYear: WEEKS_PER_YEAR,
};
