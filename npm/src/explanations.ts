import type { Flag } from "./types.ts";

/** What each flag of a label says, in a sentence (docs/results.md "The flags"). */
export const FLAG_EXPLANATIONS: Record<Flag, string> = {
  few_active_periods: "The channel was active in too few periods to be measured well.",
  low_variation: "The channel's activity hardly changes, and what never changes cannot be measured.",
  collinear: "The channel moves together with another channel, so the split between the two is uncertain.",
  reported_outcome: "The channel's activity is an outcome the channel itself reports, which moves with the KPI for other reasons too.",
  no_search_volume: "Search advertising without the search volume as a control: demand moves both the spend and the KPI, so the effect tends to be overstated.",
  prior_dominated: "The data hardly moved the prior: the answer is mostly what was assumed.",
  wide_interval: "The interval of the effect is very wide.",
  moderate_interval: "The interval of the effect is fairly wide.",
  not_converged: "The chains of the sampler do not agree yet.",
  divergent_transitions: "The sampler lost its way in a few places, so the draws may miss a part of the answer.",
  many_divergent_transitions: "The sampler lost its way often, so the draws cannot be relied on.",
  seasonal_overlap: "The channel follows the season of the KPI, or runs in the same weeks every year, so the season may have made the sales.",
  season_unchecked: "Under two years of data: the season cannot be told from the advertising.",
  small_effect: "The effect is too small a share of the KPI to be told from noise.",
  demand_harvesting: "The channel reaches people already on their way to buy, so its effect tends to be overstated.",
  reported_kpi: "The KPI is a count the advertising platforms report, not the business's own sales.",
  negative_baseline: "The channels together are given more than the whole KPI.",
  trades_off: "The data cannot say which of two channels of a group had the effect.",
  kpi_like_control: "A control is mostly the KPI again and hides the effect of the advertising.",
  no_geo_variation: "The regions all move alike for this channel, or it is national, so they add nothing to tell its effect apart.",
  kpi_like_mediator: "A mediator is mostly the KPI again.",
  negative_own: "The channels together are given more of a mediator than there is.",
  daily_carryover: "A model of days follows an effect for about a week only, so a longer one is understated: read the channels from weekly data.",
};
