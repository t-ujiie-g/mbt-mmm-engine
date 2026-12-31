# Model

The statistical model of mbt-mmm v1, the numbers derived from it and the rules of the reliability labels. The reference in `bench/reference/` (`model_reference.py`, `post_reference.py`, `reliability_reference.py` and the other modules named after the engine's packages) is this document as arithmetic: where the two disagree, fix one of them in the same PR. Code cites the section names here.

Everything in this file marked **initial** is a starting value chosen before any real data was seen. Changing one is a design change (AGENTS.md §2): measure, show the options, ask.

## Scope

One KPI series, national or per geographic area (geo, "Geography"), one row per period. The default period is a week starting on Monday; daily inputs are summed to weeks unless the preparation is asked for days ("Data preparation" in [FORMATS.md](FORMATS.md)). The evaluation of an event fits days (365.25 periods per year) with a weekday term in the baseline ("Baseline"). A channel is described by its variable, its effect and its priors ("Channels" below); the default is spend with an ROI under the default priors, and a model in which every channel is that is called a model of spend alone. Calibration with experiments is later work. Series between the advertising and the KPI, such as searches for the brand, are in "Full funnel".

The reference (`bench/reference/`) has everything in this document. The engine has the model with every kind of channel of "Channels": its data, parameters, log density and gradient, and the quick estimate, national and of several geos. The `post` package computes the results in KPI units (`decompose`, `response_curve`), and the sampler is compared with PyMC on national and geo models, with channels of every kind and with periods without a record (COMMANDS.md).

Notation: `T` periods, `C` channels of which `R` are reach-and-frequency channels, `K` baseline columns. `y[t]` is the KPI, `x[t,c]` the variable of channel `c`, `S[c]` its total spend.

## Channels

Each channel has three settings.

**Variable**: what its shape over time is computed from.

| Variable | Input | Use |
| --- | --- | --- |
| `media` | one series `x[t,c]`: spend (the default), or another measure of the same activity such as impressions, clicks, or an outcome the channel reports (visits to a product page, conversions the platform counts) | The series gives the shape; spend, if the channel has any, is used only as the total `S[c]` |
| `reach_frequency` | two series: reach `x[t,c]` and average frequency `f[t,c]`, with `f = 0` exactly where the reach is 0 | Saturation acts on the frequency, not on the volume |

**Effect**: the parameter that sets the channel's total contribution over the modelled period.

| Effect | Parameter | Total contribution in KPI units | Default for |
| --- | --- | --- | --- |
| `roi` | `roi[c] > 0`, KPI in currency per currency of spend | `roi[c] * S[c] / v` | a channel with spend |
| `share` | `share[c]` in (0, 1), the share of the KPI total `Y = sum_t y[t]` | `share[c] * Y` | a channel without spend |

`v` is the value of one unit of KPI in currency: 1 for a KPI in currency, the value the user gives for a count. A channel without spend cannot have an ROI. For a channel with spend, both numbers are reported whatever the parameter is: `roi = contribution * v / S` and `share = contribution / Y`.

**A count without a value per unit.** `v` is taken as 1, so the `roi` of a channel is units of KPI per currency of spend, and what is shown is its inverse, the cost per unit `S / contribution`. The default LogNormal(0.2, 0.9) is about currency per currency and does not fit that scale, so the channels with spend get one prior made from the data (`paid_total_prior`, Meridian's default for this case): together they explain 40% of the KPI (`PAID_SHARE_MEAN`), give or take 20% (`PAID_SHARE_SD`). It needs a KPI total and spend totals that are all positive and finite.

```
mean  = 0.4 * Y / sum_c S[c]
sd    = 0.2 * Y / sqrt(sum_c S[c]^2)
roi_sd = sqrt(log(sd^2 / mean^2 + 1))
roi_mu = log(mean) - roi_sd^2 / 2
```

The sums run over the channels with spend. A channel whose ROI prior the user sets keeps it. Decided 2026-12-06 from `bench/results/prior_options.json`: a Beta(1, 99) share per channel, the first candidate, held the paid total 34% to 68% below its true value at every size of effect.

**Priors**: the parameters of the table in "Priors", each of which can be set per channel.

**No channels.** A model may have no channel (`C = 0`): its mean is the baseline alone, its parameters are `b` and `sigma`, and its results have no channel. It gives the baseline of an event when there is no advertising data. The reliability labels then read the run alone ("Reliability labels": `points_per_effect = T / K`).

An outcome that a channel reports is itself moved by the other channels and by demand, so using it as a variable can credit the channel with sales it only recorded. It is allowed, flagged in the result, and the flag lowers the channel's label ("Reliability labels").

## Inputs and scaling

- KPI: `y_s = (y - mean(y)) / sd(y)`, population standard deviation (`scale_kpi`). A constant KPI is an input error.
- Media: each channel's variable (the reach, for reach and frequency) is divided by the median of its non-zero values (`scale_media`), those of the media before the KPI that the model uses included ("Media before the KPI"). Frequency is not scaled. The layer that prepares the data leaves a channel whose variable is zero in every modelled period out of the model and reports it (`left_out` of `prepare`, FORMATS.md "Data preparation"); handed such a channel, the engine refuses it ("Input errors").
- Controls: centred and scaled; a constant control becomes zeros (`standardize`).
- A KPI in currency is in the same currency as spend. A KPI that is a count (conversions, units) may come with a value per unit `v`; without one the ROI of its channels is in units per currency ("Channels", "A count without a value per unit").

### Periods without a record

The KPI of some periods may be unknown: sales kept only for the weeks of campaigns, say (FORMATS.md "Data preparation", 7). Such a period is neither guessed nor taken as 0. Decided 2026-12-27. `recorded[t]` says which periods have a KPI; `Q` is the set of them and `T_R` their number.

- **Likelihood**: over `t in Q` only. In "Log density and gradient" the residual is 0 outside `Q`, `SS` is that of `Q`, and `T_R` takes the place of `T` in the constant of the likelihood and in `d/d log_sigma`.
- **Everything else is on the `T` periods**: the baseline, the media with their history and scaling, `H[c]`, `S[c]`, the controls (known in every period), and the defaults of "Defaults". Advertising in a period without a record so acts in the recorded ones after it, and its spend is in the ROI.
- **Scaling**: `mean(y)` and `sd(y)` are those of `Q`.
- **The KPI total**: `Y = (T / T_R) sum_{t in Q} y[t]`, wherever this document sums the KPI of the whole data: the `share` effect, the contribution share, and the total an application gives `paid_total_prior`. It is a scale, not an estimate of the sales not recorded.
- **Results**: the baseline and the contributions are given in every period. A span has the KPI of its recorded periods; its share is the contribution in those periods over that KPI; neither is a number when it has none; everything else of a span is of all its periods.
- **Fit**: measured on `Q`. The holdout starts at the `ceil(T_R / HOLDOUT_DIVISOR)`-th recorded period from the end and takes every period from there; its metrics are those of its recorded periods.
- **Labels**: `points_per_effect` counts `T_R`. The flags from the inputs, the correlations and the season read `Q` alone ("Reliability labels"). On synthetic data, counting all `T` left 15% to 17% of the `high` channels wrong, against 3.6% on data without gaps (measured for issue #49; no script of this repository makes these numbers).
- **Full funnel**: only the outcome model has periods without a record. A mediator is known in every period, and its model is fitted on all of them.
- **Several geos** (decided 2026-12-30): `Q` is one set for all of them, and a gap that only some geos have is refused (FORMATS.md "Geography"). "Geography" says what changes in its formulas.
- **Not for** the evaluation of an event, which refuses it.

With a KPI in every period the results are those without `recorded`, bit for bit.

## Baseline

`base` is a `T x K` matrix built before sampling, columns in this order:

1. **Knots** (`knot_design`): `n_knots` columns; knot `k` sits at `k (T-1) / (n_knots-1)` and row `t` interpolates linearly between the two knots around it. One knot is a constant intercept.
2. **Seasonality** (`fourier_design`): `sin(2 pi k t / period)`, `cos(2 pi k t / period)` for `k = 1..order`, with `period = 365.25 / 7` for weeks. Its `2 order` columns are at most `T`.
3. **Weekdays** (`weekday_design`): with `first_weekday = w` from 0 to 6, the day of the week of the first period (Monday 0), six columns; column `j` (1 to 6, Tuesday to Sunday) is 1 in the periods whose day of the week `(w + t) mod 7` is `j` and 0 elsewhere, so Monday is the reference. None with `first_weekday = -1`. It is meant for periods of one day: the layer that prepares the data sets it for a model of days (FORMATS.md "Data preparation").
4. **Controls**, in the order the user mapped them.

### Defaults

`default_config` picks the baseline from the length of the data alone (`n_knots` and `max_lag` **initial**). With `P = floor(periods per year)` (52 for weeks, 12 for months):

| Setting | Rule |
| --- | --- |
| `n_knots` | `T // P + 1` (one per whole year, plus one) |
| `fourier_order` | `min(SEASON_ORDER, floor(P / 2))` if `T >= P` (8 for weeks, 6 for months), else 0; `SEASON_ORDER = 8` |
| `season_sd`, `season_power` | `SEASON_SD` (1) and `SEASON_POWER` (1): the pair of order `k` has Normal(0, `1 / k`) ("Priors") |
| `group_rho` | `GROUP_RHO` (0.5): the log ROIs of the media of a group are correlated by 0.5 a priori ("Priors", "Groups of media") |
| `max_lag` | 8 |
| `first_weekday` | -1: no weekday columns. The preparation of a model of days sets the day of the week of its first day |

The settings a run used are written into its config, so a result can always be traced to them. A config that leaves out `season_sd`, `season_power`, `group_rho` or `first_weekday` takes their defaults above. The synthetic datasets of the goldens carry configs of their own, fixed with the data so that the goldens do not move with the defaults: order 2 from two years, 1 from one year, 0 below; `season_sd = COEF_SD` and `season_power = 0` (every seasonal coefficient with the prior of the other baseline coefficients); `group_rho = 0` (the media of a group independent). A golden written before `season_sd`, `season_power` and `group_rho` existed records the four others only; it was made with those values.

A model of days (365.25 periods a year, the evaluation of an event) takes the same rules: one knot per whole year plus one, order 8, `max_lag` 8 days. Decided 2026-12-13 from `bench/decisions/event.mjs --baseline` (`bench/results/event_knots_quarter.json`, `event_lag_28.json`, `event_order_16.json`): a knot every quarter took the share of events whose 90% interval held the true uplift from 93% to 72%; a carryover of 28 days changed nothing; order 16 took it to 98% (and the windows of the history fitted on a year or more from 90% to 94%), within the noise of 54 events. The order and the carryover are to be looked at again on real data.

The seasonal prior and the correlation of groups were decided 2026-12-12 from the synthetic trials (`bench/results/season_prior.json`, `bench/results/group_prior.json`): order 8 shrunk as `1 / k` took the share of wrong `high` from 11.8% to 3.0% and of wrong `high` or `medium` from 10.9% to 5.7%, with fewer right channels kept from `high` (42.6% to 36.7%); `rho = 0.5` took the share of wrong `high` or `medium` media from 14.3% to 7.7% and narrowed their intervals.

## Media transforms

Per channel, on the scaled variable. Both give the channel's shape `h[t,c]`.

- **Adstock** (`adstock`): `adstock(x)[t] = sum_{s=0..L} alpha^s x[t-s] / sum_{s=0..L} alpha^s`, `L = max_lag`, values before the first period those of "Media before the KPI", or zero without it.
- `media`: adstock, then saturation with slope 1 (`hill`): `a = adstock(x)`, `h = a / (a + ec)`.
- `reach_frequency`: saturation of the frequency with a slope (`frequency_hill`), times the reach, then adstock: `g[t] = f[t]^slope / (f[t]^slope + ec^slope)`, 0 where `f[t] = 0`; `h = adstock(x * g)`. This is Meridian's form: the effect is proportional to the reach at a given frequency.

### Media before the KPI

Advertising before the first period still acts in the first ones. Each channel may come with `H` periods of its variable (and, for reach and frequency, of its frequency) before period 0, `x[-H..-1, c]`, `H` the same for every channel and zeros in front where a channel has less. Decided 2026-12-22.

- **What the model uses**: the last `H' = min(H, max_lag)` periods of it (`history` in the model's data); earlier ones cannot reach period 0 and are not read. The stored scaled series has `H' + T` values. The KPI, the baseline, the controls, the spend and the likelihood stay on the `T` periods. No history, or one of zeros, gives the model without it bit for bit.
- **Transforms**: the adstock reads the history (`x[t-s]` with `t - s < 0`) and is kept for the `T` periods. For reach and frequency `g` is computed in the history too, and its product with the reach enters the adstock.
- **Scaling**: the median is of the values above 0 over the `H' + T` periods, as Meridian's over all its media periods.
- **Contribution**: `total[c]` stays the ROI times the spend of the `T` periods (or the share of their KPI), and `H[c]` the sum of the shape over them. What the history still brings in the `T` periods is part of the channel's contribution, as in Meridian. A channel with heavy media just before the first period therefore shows a somewhat higher ROI: its contribution holds the end of an effect whose spend is not in `S[c]`.
- **When the whole series is scaled** (the response curve, the marginal ROI, the reallocation), the history is scaled with it, so the curve is 0 at a multiplier of 0 and the contribution at 1.
- **When some periods are changed** (a span, a set of periods, amounts tried), the history stays as it was. Its effect belongs to the activity of no span, so the activities of spans that cover the data once can add up to less than the total.
- **After the data** (the forecast, the holdout, the next move, the evaluation of an event) the plan is appended to the series with its history.
- **What reads the `T` periods only**: the reliability flags from the inputs, `local_share`, the geo shares of a plan, the pace of an event, and the spend seen of a curve over periods.
- A channel whose variable is zero in every one of the `T` periods is refused whatever its history ("Input errors").

## Mean and likelihood

```
H[c]      = sum_t h[t,c]
total[c]  = roi[c] * S[c] / v        (effect roi)
          = share[c] * Y             (effect share)
mean[t]   = (base b)[t] + sum_c  total[c] / sd(y) * h[t,c] / H[c]
y_s[t]    ~ Normal(mean[t], sigma)
```

The parameter is the total itself: the channel's contribution over the period is `total[c]` by construction, so the prior is on the quantity people argue about, and the adstock and saturation parameters only shape how that total is spread over time.

## Priors

| Parameter | Prior, with its default | Set per channel | Unconstrained coordinate |
| --- | --- | --- | --- |
| `roi[c]` | LogNormal(`roi_mu` 0.2, `roi_sd` 0.9) | `roi_mu`, `roi_sd` | `log_roi` |
| `share[c]` | Beta(`share_a` 1, `share_b` 99; 9 for a mediator, "Priors of a full funnel") | `share_a`, `share_b` | `logit(share)` |
| `alpha[c]` | Beta(`alpha_a` 1, `alpha_b` 1), which is Uniform(0, 1) | `alpha_a`, `alpha_b` | `logit_alpha` |
| `ec[c]`, `media` | Normal(`ec_mu` 0.8, `ec_sd` 0.8) truncated to [0.1, 10] | `ec_mu`, `ec_sd` | `ec_raw`, `ec = 0.1 + 9.9 sigmoid(ec_raw)` |
| `ec[c]`, `reach_frequency` | `ec - 0.1` is LogNormal(`ec_mu` 0.7, `ec_sd` 0.4) | `ec_mu`, `ec_sd` | `log(ec - 0.1)` |
| `slope[c]`, `reach_frequency` | LogNormal(`slope_mu` 0.7, `slope_sd` 0.4) | `slope_mu`, `slope_sd` | `log_slope` |
| `b[k]` | Normal(0, `COEF_SD` 5) for a knot, a weekday or a control; a seasonal pair of order `k` (its sine and its cosine), Normal(0, `season_sd k^-season_power`) | `season_sd`, `season_power` in the config ("Defaults") | `b` |
| `sigma` | HalfNormal(5) | | `log_sigma` |

The seasonal coefficients are shrunk more the higher their order, so that a higher order can follow sharp yearly peaks without letting the season take everything: with `season_power > 0` the prior of order `k` narrows as `k^-season_power`. By default ("Defaults") `season_sd = 1` and `season_power = 1`; `season_sd = COEF_SD` and `season_power = 0` give every coefficient Normal(0, 5). The prior standard deviation of each baseline column is computed once with the model (`coef_sd`, length `K`); the log density reads it.

**Groups of media.** With `group_rho = rho > 0`, the log ROIs of the channels with an ROI that share a group (`group[c] >= 0`, the group of "Layers") are jointly normal: each keeps its own `Normal(roi_mu, roi_sd)` as its marginal, and any two of them are correlated by `rho`. For the `n >= 2` such channels of a group, with `z[c] = (log_roi[c] - roi_mu[c]) / roi_sd[c]`, `Q = sum z^2` and `S = sum z` over them, their joint log density is

`-0.5 (Q - rho S^2 / (1 + (n - 1) rho)) / (1 - rho) - sum log roi_sd - 0.5 n log 2pi - 0.5 ((n - 1) log(1 - rho) + log(1 + (n - 1) rho))`

(the inverse and the determinant of the equicorrelation matrix). It takes the place of their independent terms; a channel with a share, in no group or alone with an ROI in its group keeps its own term, and with `rho = 0` every channel does, so the density is exactly the independent one. A medium's own prior, and so its `contraction`, is unchanged; what moves is how much the data on one medium of a group says about the others. `0 <= rho < 1`; 0.5 by default ("Defaults").

The defaults are Meridian's (source read at commit `03e356b`, version 2.2.2, 2026-12-06; "Differences from Meridian" below). The default of the `share` effect and the prior of a count KPI ("Channels") were confirmed with measurements on synthetic data (`bench/results/prior_options.json`, 2026-12-06). Beta(1, 99) for a channel without spend is right when its effect is small and holds a true share of 4% or 15% about a third to a half too low; an application should say when to widen it.

The parameter vector is `[effect (C), logit_alpha (C), ec coordinate (C), log_slope (R), b (K), log_sigma (1)]`, length `3C + R + K + 1`; the effect of a channel is its `log_roi` or its `logit(share)`, and `log_slope` has the reach-and-frequency channels in channel order. With spend alone it is `[log_roi, logit_alpha, ec_raw, b, log_sigma]`. The sampler works on it; `constrain` and `unconstrain` convert.

The truncated normal of `ec` needs the normal distribution function at run time once `ec_mu` or `ec_sd` is set per channel (its normalising constant); with the defaults it is a constant.

### Priors as they are asked

An application does not ask for the parameters above. It asks for what a user can answer, and the table says what that becomes. The project stores what was entered (FORMATS.md "Channels"); the engine is given the parameters.

| Asked | Becomes |
| --- | --- |
| **ROI: a range**, "probably between `low` and `high`" | the LogNormal whose middle 90% (`PRIOR_RANGE_MASS`) is that range: `roi_mu = (log low + log high) / 2`, `roi_sd = (log high - log low) / (2 z)`, `z` the standard normal quantile at 0.95 (`RANGE_Z = 1.6448536269514722`, `roi_prior_from_range`). The default, LogNormal(0.2, 0.9), reads back as 0.28 to 5.4 (`roi_prior_range`, its inverse: `exp(roi_mu ± z roi_sd)`) |
| **ROI: the result of an experiment**, an estimate and its standard error | the LogNormal with that mean and standard deviation: `roi_sd = sqrt(log(se^2 / estimate^2 + 1))`, `roi_mu = log(estimate) - roi_sd^2 / 2` (`roi_prior_from_estimate`, Meridian's `lognormal_dist_from_mean_std`) |
| **A count without a value per unit: a range of the cost per unit** | the ROI range `1 / high` to `1 / low`, in units of KPI per currency |

Beside the entry an application shows the density and one sentence made from it: the range again, and the probability of an ROI above 1 (`roi_prior_above`; 59% under the default), or of a cost per unit below a value the user names. Nothing translates an experiment into a prior by formula alone: the application says to widen the range for an experiment that is old, was small next to the channel's spend, or ran for less time than the effect lasts (Meridian's guidance, "Differences from Meridian").

The carryover and the saturation of a `media` channel are chosen among three steps each. What each step says before any data is shown with it: the time by which half of the effect has arrived (`weeks_to_half` in the reference, in weeks from the start of the week of delivery, under the weights of "Media transforms") and how far the channel is saturated at its median delivery, `1 / (1 + ec)`; 5%, median and 95% of the prior.

| Asked | Step | Becomes | Says |
| --- | --- | --- | --- |
| How long the effect lasts | don't know (default) | `alpha` ~ Beta(1, 1) | half within 0.2 / 1.0 / 4.0 weeks |
| | gone quickly | Beta(1, 3) (`ALPHA_QUICK_A`, `ALPHA_QUICK_B`) | 0.2 / 0.4 / 1.5 weeks |
| | lasts several weeks | Beta(3, 2) (`ALPHA_LASTING_A`, `ALPHA_LASTING_B`) | 0.5 / 1.4 / 3.5 weeks |
| Where saturation sets in | default | `ec` ~ Normal(0.8, 0.8) truncated | 82% / 50% / 31% saturated at the median delivery |
| | saturates early | Normal(0.4, 0.4) truncated (`EC_EARLY_MU`, `EC_EARLY_SD`) | 87% / 66% / 47% |
| | saturates late | Normal(2.0, 1.0) truncated (`EC_LATE_MU`, `EC_LATE_SD`) | 63% / 33% / 21% |

Decided 2026-12-06 from `bench/results/prior_presets.json` (189 PyMC fits on `weekly_3ch` with known `alpha` and `ec`):

- **Carryover is a small choice.** On a channel with flights the data overrule any step (the ROI is within 3% of the truth under all six candidates). On a channel spent every week a right step leaves the ROI where the default has it, and a wrong "gone quickly" puts it 5 to 15 points further below the truth. Beta(3, 2) and Meridian's Beta(3, 1) did not differ; Beta(3, 2) puts no weight on an `alpha` above 0.98, where the window of 8 weeks cuts the effect off.
- **Saturation is a large one.** On a channel spent every week the data hardly move `ec`: its posterior is close to its prior, and the step moves the ROI. A right step takes the error of the ROI from -58% to -47% (early) and from +12% to -1% (late); the opposite step gives +36% (the 90% interval holds the truth in 1 dataset of 3) or -66% (in none, with an interval narrower than the default's). An application says so beside the choice (this step moves the ROI and the data usually cannot correct it) and offers to run both and compare. The tighter Normal(0.3, 0.2) was better where the truth is a strong saturation and the worst elsewhere.

The measurement has 3 datasets per cell, one continuous channel with a narrow range of spend, and no reach-and-frequency channel, whose `ec` and `slope` keep their defaults (no step is offered for them).

A channel's kind (television, search, social, ...) changes no prior: the published figures per kind do not agree with each other in order or even in sign, measure different things, and none is from Japan. The kind chooses the explanation shown beside the entry.

A prior that cannot be used is an input error ("Input errors"): a parameter that is not finite, a width or a Beta parameter that is not positive, or a Normal(`ec_mu`, `ec_sd`) with less than 1% (`EC_MASS_MIN`) of its mass within [0.1, 10].

## Log density and gradient

`logp_and_grad` returns the log posterior density on the unconstrained scale, with every normalising constant and the Jacobian of each transform, so its value equals PyMC's `model.logp()` for the same point. The truncation constant of `ec` is `EC_LOG_NORM = log(Phi(11.5) - Phi(-0.875)) = -0.21169305030457777`; with `ec_mu` and `ec_sd` set per channel it is `log(Phi((10 - ec_mu) / ec_sd) - Phi((0.1 - ec_mu) / ec_sd))` per channel. The engine computes that once when the model is built, and takes the constant itself for a channel whose `ec_mu` and `ec_sd` are the defaults: its `norm_cdf` need not give the last bit of the constant.

The gradient is written by hand (no automatic differentiation in the engine). With `r = (y_s - mean) / sigma^2`, `gain = total / sd(y)` and `q = h / H`, and the prior parameters under their names in "Priors":

- `d/d log_roi[c] = gain[c] (r . q[:,c]) - (log_roi[c] - roi_mu) / roi_sd^2`; for a channel of a group with `rho > 0` ("Groups of media") the prior's part is `-(z[c] - rho S / (1 + (n - 1) rho)) / ((1 - rho) roi_sd[c])`
- `d/d logit(share)[c] = gain[c] (1 - share) (r . q[:,c]) + share_a - (share_a + share_b) share`
- `d/d logit_alpha[c] = gain[c] (r . dq/dalpha[:,c]) alpha (1 - alpha) + alpha_a - (alpha_a + alpha_b) alpha`
- `media`: `d/d ec_raw[c] = (gain[c] (r . dq/dec[:,c]) - (ec - ec_mu) / ec_sd^2) * 9.9 f (1 - f) + (1 - 2 f)`, `f = sigmoid(ec_raw)`
- `reach_frequency`, with `u = log(ec - 0.1)`: `d/du = gain[c] (r . dq/dec[:,c]) (ec - 0.1) - (u - ec_mu) / ec_sd^2`
- `reach_frequency`: `d/d log_slope = gain[c] (r . dq/dslope[:,c]) slope - (log_slope - slope_mu) / slope_sd^2`
- `d/d b[k] = base[:,k]^T r - b[k] / coef_sd[k]^2` (`coef_sd[k]` is 5 for a knot or a control, "Priors")
- `d/d log_sigma = -T + SS / sigma^2 - sigma^2 / 25 + 1`, `SS` the residual sum of squares

`dq/dalpha` and `dq/dec` follow from the derivative of the adstock (`adstock_dalpha` in the reference, `adstock_with_dalpha` in the engine) and the quotient rule, including the derivative of `H`; the reference has each term. For reach and frequency, with `g` the saturation of the frequency: `dg/dec = -slope / ec * g (1 - g)` and `dg/dslope = g (1 - g) (log f - log ec)`, both 0 where `f = 0`, and the derivative of `h` is the adstock of the reach times each.

With the default priors the terms of the Beta priors reduce to those of the uniform and the expressions are written so that the reduction is exact in floating point (`alpha_a - (alpha_a + alpha_b) alpha` is `1 - 2 alpha` exactly).

Checked in `bench/reference/test_model_reference.py` on the three synthetic datasets: against central finite differences (within 3e-7), and against PyMC 6.4.0. The gradient agrees with PyMC's to 2e-13; the value to 8e-10 relative, a constant offset of 3e-7 on PyMC's side: PyTensor holds a constant such as 5.0 in single precision, so the logarithms of the prior widths of `b` and `sigma` are computed in it. The channels of "Channels" are checked the same way (`test_model_reference.py` `Channels`, `test_pymc_extended.py`): a model that mixes delivery with priors of its own, reach and frequency and a share, a model of shares alone and one of reach and frequency alone agree with PyMC to 7e-10 in the value and 8e-14 in the gradient.

## Geography

The model of `G >= 2` geographic areas (geos) with one KPI series each: Meridian's geo hierarchy (source read at commit `03e356b`), with the baseline of this document. File references below are to that commit. Decided 2026-12-19: the log-normal hierarchy of the media effects, intercepts per geo, a hierarchy of the control coefficients and population scaling go into 0.1.0; the trend and the seasonality stay shared by the geos.

**`G = 1` is the national model.** A model of one geo is the model of the sections above, evaluated by the same code: its population is 1 whatever is given, the blocks of parameters added here are absent (not zero: they are not in the vector), and every national golden is unchanged. The formulas below reduce to it at `G = 1` (the weights `w` cancel); the reference's tests check that reduction on a dataset of one geo.

### Data

Notation: `G` geos, `T` periods shared by every geo, `pop[g] > 0` the population of geo `g`, `P = sum_g pop[g]` (summed from the first geo). Every series over geos and periods is one contiguous array of length `G T` in **layout order**, geo by geo: the value of geo `g` in period `t` is at `g T + t`. A sum "over all `g, t`" runs in layout order.

| Input | Shape | Note |
| --- | --- | --- |
| KPI `y[g,t]` | `G x T` | required in every geo, in the periods `Q` with a record, the same in every geo ("Periods without a record"; FORMATS.md "Geography") |
| a channel's variable `x[g,t,c]`, its frequency | `G x T`, or `T` for a **national** channel | a national channel has one series for the country, allocated by population (below) |
| spend | its total `S[c]`, summed over every geo and period | the model reads only the total, as the national one does, and the results over a span or a set of periods its sum over the geos in each period ("Results of a geo model"); a national spend beside media per geo is allocated when the files are prepared (FORMATS.md "Geography") |
| a control `x[g,t,k]` | `G x T`, or `T` for a national control | a national control is the same series in every geo |
| `pop[g]` | `G` | positive and finite |

The baseline columns of "Baseline" other than the controls (knots, seasonality, weekdays) are the shared matrix `B`, `T x Ks`, built from `T` exactly as in the national model. The controls are not in `B`: they are `Kc` columns per geo, and `K = Ks + Kc` as before.

**Baseline geo** `g0`: the most populous geo, the first of them on a tie (Meridian `ModelContext.baseline_geo_idx`, `argmax` of the population). Its intercept is 0.

### Scaling

All on the per-capita scale, with the statistics taken over all `g, t` (Meridian `KpiTransformer`, `MediaTransformer`, `CenteringAndScalingTransformer`):

- **KPI**: `yp[g,t] = y[g,t] / pop[g]`; `ybar` and `sd`, the mean and the population standard deviation of the `G T_R` recorded values of `yp`, computed as `scale_kpi` computes them on a series of that length in layout order; `y_s[g,t] = (yp[g,t] - ybar) / sd`. A constant `yp` is an input error.
- **A channel with a series per geo**: `xp[g,t] = x[g,t] / pop[g]`; `med[c]` the median (NumPy's: the mean of the middle two of an even count) of the values of `xp` above 0 over all `g, t`; the scaled variable is `xp[g,t] / med[c]`, the per-capita value divided by the median, in that order (two divisions, not one by `pop[g] med[c]`). A reach is scaled the same way; a frequency is not scaled.
- **A national channel**: its series `x[t]` stands for `x[t] pop[g] / P` in geo `g`, allocated by population (Meridian's guidance for national media, `skills/meridian_doc_consultant/references/documentation_map.md`). Its per-capita value is the same in every geo, `xp[t] = x[t] / P`, and `med[c]` is the median of the values of `xp` above 0 over `t` (repeating each value `G` times does not move the median). The scaled variable `xp[t] / med[c]` is one series of length `T`, computed once and read by every geo; its shape `h` (below) is also computed once. The allocated series `x[t] pop[g] / P` is never formed: dividing it by `pop[g]` again would not give `x[t] / P` to the last bit. A national reach is allocated the same way and its frequency is the same in every geo.
- **Media before the KPI** ("Media before the KPI"): `H` periods per geo, or one national series of them, scaled the same way; the median takes the values of the history used and of the `T` periods. A scaled series per geo is then `G` rows of `H' + T`, geo by geo.
- **Controls**: centred and scaled over all `g, t` (`standardize` on the `G T` values in layout order; a constant control becomes zeros); a national control is standardised on its `T` values and read by every geo. A control with a series per geo is not divided by the population unless asked (`per_capita`, an option per control, off by default as in Meridian): it is then `x[g,t,k] / pop[g]` that is standardised, for a control that counts people or things and so grows with the geo. A national control cannot be per capita (`NationalPerCapita`); with one geo the option changes nothing.

At `G = 1`, `pop = 1`: `x / 1` and `y / 1` are `x` and `y` exactly, so the scaling is that of "Inputs and scaling" bit for bit.

### Mean and likelihood

Per channel and geo, the shape `h[g,t,c]` is that of "Media transforms" on the geo's own scaled series (the adstock reaches back only within the geo, into its own media before the KPI); a national channel has one `h[t,c]` for every geo. With `w[g,c] = exp(eta[c] z[g,c])`:

```
H[g,c]    = sum_t h[g,t,c]
D[c]      = sum_g pop[g] w[g,c] H[g,c]
total[c]  = roi[c] * S[c] / v        (effect roi)
          = share[c] * Y             (effect share, Y = (T / T_R) sum over all g and t in Q of y[g,t])
q[g,t,c]  = w[g,c] h[g,t,c] / D[c]
gamma[g,k] = b[Ks + k] + xi[k] dev[g,k]
mean[g,t] = (B bs)[t] + tau[g] + sum_k xc[g,t,k] gamma[g,k] + sum_c total[c] / sd * q[g,t,c]
y_s[g,t]  ~ Normal(mean[g,t], sigma[g])
```

`bs` is the first `Ks` entries of `b`, `xc` the scaled controls, `tau[g0] = 0`, and `sigma[g]` is one `sigma` for every geo by default.

The contribution of channel `c` in geo `g` and period `t`, in KPI units, is `total[c] / sd * q[g,t,c] * sd * pop[g] = total[c] pop[g] w[g,c] h[g,t,c] / D[c]`, and summed over all `g, t` it is `total[c]` in every draw: the parameter is still the national total, its prior is still on the ROI or the share of the whole country, and the hierarchy only says how that total is spread over the geos (by the population, the shape in each geo and `w`) and over time. This is Meridian's ROI parameterisation with log-normal random effects (`equations.py` `_solve_coefficient_mean`): Meridian's `beta[g,c] = exp(beta[c] + eta[c] z[g,c])` with `beta[c] = log(roi S) - log sum_g M[g,c] exp(eta z[g,c])`, `M[g,c] = H[g,c] v pop[g] sd`, is `total[c] / sd * w[g,c] / D[c]`. Its organic channels take the same form with the contribution prior (`posterior_sampler.py`, `contribution_om * total_outcome`), which is the `share` effect here. At `G = 1`, `q = h / H`: the mean of "Mean and likelihood".

The ROI, the share, the prior of the paid channels of a count KPI (`paid_total_prior`, "Channels") and the correlation of a group's log ROIs ("Groups of media") read the national totals `S[c]` and `Y`, and are unchanged.

### Priors of the hierarchy

| Parameter | Prior | Unconstrained coordinate | Meridian |
| --- | --- | --- | --- |
| `eta[c]`, the spread of channel `c`'s effect between geos | HalfNormal(1) (`ETA_SD`) | `log_eta` | `eta_m` and the others (`prior_distribution.py`) |
| `z[g,c]`, each geo's standardised deviation | Normal(0, 1) | `z` | `beta_gm_dev` |
| `tau[g]`, `g != g0`, the intercept of a geo | Normal(0, `TAU_SD` 5) | `tau` | `tau_g_excl_baseline` |
| `xi[k]`, the spread of control `k`'s coefficient between geos | HalfNormal(`XI_SD` 5) | `log_xi` | `xi_c` |
| `dev[g,k]` | Normal(0, 1) | `dev` | `gamma_gc_dev` |
| `b[Ks + k]`, the national coefficient of control `k` (`gamma_c` in Meridian) | Normal(0, `COEF_SD` 5), as every control in "Priors" | `b` | `gamma_c`, Normal(0, 5) |
| `sigma[g]`, per geo when asked | HalfNormal(5) each | `log_sigma` | `unique_sigma_for_each_geo` |

Every channel, of every variable and effect, has the hierarchy (Meridian: media, reach and frequency, organic). The knots, the seasonality and the weekdays are shared and keep their priors. The hierarchy's priors are Meridian's defaults and cannot be set per channel in 0.1.0.

### Parameter vector

```
[effect (C), logit_alpha (C), ec coordinate (C), log_slope (R), b (K), log_sigma (1 or G),
 log_eta (C), z (G C), tau (G - 1), log_xi (Kc), dev (G Kc)]
```

The national vector, then the new blocks appended. `b` keeps its order (knots, seasonality, weekdays, controls), so the coefficient of control `k` stays at `b[Ks + k]`. `log_sigma` has one entry, or `G` in geo order with a `sigma` per geo. `z` and `dev` are geo by geo: `z[g,c]` at offset `g C + c` of its block, `dev[g,k]` at `g Kc + k`. `tau` lists the geos in order with `g0` left out. Length `3C + R + K + S + C + GC + (G - 1) + Kc + G Kc`, with `S` the length of `log_sigma`. At `G = 1` the five new blocks are absent and the vector is the national one.

### Log density and gradient

The log density adds, to the terms of "Log density and gradient" (with `T` observations replaced by the `G T` of the geos and the KPI's terms summed over them; with periods without a record, the residual is 0 outside `Q` in every geo, and `T_R` takes the place of `T` in the terms of the likelihood and of `log_sigma` below):

- per channel, `log 2 - 0.5 log 2pi - eta^2 / 2 + log_eta` (HalfNormal(1) and the Jacobian of `log`);
- per `z` and per `dev`, `-0.5 v^2 - 0.5 log 2pi`;
- per `tau`, `-0.5 (tau / 5)^2 - log 5 - 0.5 log 2pi`;
- per control, `log 2 - 0.5 log 2pi - log 5 - xi^2 / 50 + log_xi`;
- the likelihood `sum_g [-0.5 SS[g] / sigma[g]^2 - T log sigma[g] - 0.5 T log 2pi]` with `SS[g] = sum_t (y_s[g,t] - mean[g,t])^2`, and each `sigma` its HalfNormal(5) and Jacobian as now. With one `sigma` this is `-0.5 SS / sigma^2 - G T log sigma - 0.5 G T log 2pi`.

The gradient, with `r[g,t] = (y_s[g,t] - mean[g,t]) / sigma[g]^2` and `gain[c] = total[c] / sd` as in "Log density and gradient". Per channel, three sums over the geos, each `O(G T)`:

```
R[g,c] = gain[c] sum_t r[g,t] q[g,t,c]          (the pull of geo g)
Rsum[c] = sum_g R[g,c]
Pw[g,c] = pop[g] w[g,c] H[g,c] / D[c]           (geo g's part of the total; sum_g Pw = 1)
```

- **Effect**: `r . q` of the national formulas becomes `sum_g sum_t r[g,t] q[g,t,c] = Rsum[c] / gain[c]`: `d/d log_roi[c] = Rsum[c] + (the prior's part as now)`, and so for `logit(share)`.
- **Shape parameters** `theta` (`alpha`, `ec`, `slope`): with `dh` the derivative of `h` as now (per geo, or once for a national channel), `dH[g] = sum_t dh[g,t]`, `A1 = sum_g w[g,c] sum_t r[g,t] dh[g,t]`, `A0 = sum_g w[g,c] sum_t r[g,t] h[g,t,c]` and `dD = sum_g pop[g] w[g,c] dH[g]`,
  `sum_g sum_t r dq/dtheta = A1 / D[c] - A0 dD / D[c]^2`,
  which takes the place of `r . dq/dtheta[:,c]` in the formulas of "Log density and gradient"; at `G = 1` it is `r . dh / H - (r . h) dH / H^2`, the national quotient rule.
- `d/d z[g,c] = eta[c] (R[g,c] - Pw[g,c] Rsum[c]) - z[g,c]`.
- `d/d log_eta[c] = eta[c] sum_g z[g,c] (R[g,c] - Pw[g,c] Rsum[c]) - eta[c]^2 + 1`.
- `d/d tau[g] = sum_t r[g,t] - tau[g] / 25`.
- shared baseline, `k < Ks`: `d/d b[k] = B[:,k] . rbar - b[k] / coef_sd[k]^2`, with `rbar[t] = sum_g r[g,t]` formed once (`O(G T + T Ks)`, not `O(G T Ks)`).
- controls, with `U[g,k] = sum_t xc[g,t,k] r[g,t]`: `d/d b[Ks + k] = sum_g U[g,k] - b[Ks + k] / coef_sd[Ks + k]^2`; `d/d dev[g,k] = xi[k] U[g,k] - dev[g,k]`; `d/d log_xi[k] = xi[k] sum_g dev[g,k] U[g,k] - xi[k]^2 / 25 + 1`.
- `d/d log_sigma = -G T + SS / sigma^2 - sigma^2 / 25 + 1` with one `sigma`, `SS = sum_g SS[g]`; with one per geo, `d/d log_sigma[g] = -T + SS[g] / sigma[g]^2 - sigma[g]^2 / 25 + 1`.

Derivation of the `z` and `log_eta` lines: `dw[g]/dz[g] = eta w[g]` and `dD/dz[g] = eta pop[g] w[g] H[g]`, so `dq[g',t]/dz[g] = eta (q[g,t] [g' = g] - q[g',t] Pw[g])`; for `log_eta`, `dw[g]/dlog_eta = eta z[g] w[g]`, so `dq[g',t]/dlog_eta = eta q[g',t] (z[g'] - sum_g Pw[g] z[g])`. Contracted with `gain r` they give the lines above. These are checked in `bench/reference/test_geo_reference.py` on both geo datasets, with one `sigma` and with one per geo, and with priors of their own, a share and a group: against central differences of fourth order (within 3e-7 relative; their error is about 1e-8 here, where the second order of the national test leaves 1e-6), and against PyMC (`pymc_model.build_geo`, written from the formulas above) to 1e-9 relative in the value and 1e-8 in the gradient, the gap in the value being PyTensor's single-precision constants as in the national model. A dataset of one geo built as a geo model gives the national log density and gradient bit for bit, and the formulas evaluated at one geo (bypassing the dispatch) give them to 1e-11 with the hierarchy's prior terms taken out.

The hierarchy blocks keep `logp_and_grad` free of allocation: `w`, `D`, `R`, `Pw` and `U` are preallocated with the workspace. One evaluation costs about `T (2 Ks + 30 C_nat) + G T (34 C_geo + 2 Kc)` operations, `C_nat` the national channels and `C_geo` the others: about `G` times the national model for channels with a series per geo (an estimate from the operation counts, not a measurement; `bench/timing/logp_geo_scale.mjs` measures the national evaluation on a series of length `G T` as a proxy).

### Quick estimate and sampler

The quick estimate starts the new blocks at `z = 0`, `log_eta = 0` (`eta = 1`, the mode of HalfNormal(1) on the scale of `log_eta`), `tau = 0`, `log_xi = 0` (`xi = 1`, as `sigma` starts at 1) and `dev = 0`, the rest as "Quick estimate" in "Sampler" says, with every `log_sigma` at 0. It runs the same L-BFGS with the same settings; on the two geo datasets it stops on `improvement` after 1,353 (`geo_small`) and 1,695 (`geo_skewed`) iterations with the reference, which is why the cap is 2,000 ("Quick estimate"). The hierarchy has flat directions (`eta` against the `z` of a channel, `xi` against `dev`), so the mode is found less sharply than the national one: from 20 starts moved by 1e-13 in every coordinate the reference stops after 1,067 to 1,645 iterations, within 3.5e-3 of the golden's parameters and 7.5e-6 of its log density (3 of the 40 runs above 1e-6). The sampler is unchanged (its jitter covers every coordinate), and so are its defaults: under them, with the seed 20261205 on wasm-gc, both geo datasets hold the bounds of `posterior_geo.json` on every coordinate, without a divergent transition (`geo_small`: the mean within 0.034 sd, the sd within 0.92 to 1.06 times PyMC's, the quantiles within 0.11 sd, `rhat` at most 1.0024, `ess_bulk` at least 2,178; `geo_skewed`: 0.044 sd, 0.91 to 1.06, 0.17 sd, 1.0024, 1,555; `bench/results/posterior_geo_small.json`, `posterior_geo_skewed.json`). The trees are deeper than the national ones: a mean depth of 8.8 and 9.1 after the warm-up, 498 and 651 gradients a draw (PyMC: 9.0 and 9.4, 523 and 700), against 7.0 to 7.9 and 137 to 269 on the five national datasets of `posterior.mjs` (`bench/results/posterior_check.json`). The time of a run in a browser, which its target is about, is measured by `bench/timing/npm.mjs`.

The non-centred form (`z` standard normal, `eta` multiplying it) is what Meridian uses and suits geos with little data each. With one geo much larger than the rest (Tokyo against the other areas of Japan) a centred form can sample better for that geo; under the non-centred form `geo_skewed`, whose population is as skewed as Japan's, samples without a divergent transition ("Open questions").

### Results of a geo model

What "Results" and its subsections compute, per draw, then summarised over the draws as there. These are **national aggregates**; what each geo has of them is "Results per geo". The engine (`post`) reads a national model as one geo of population 1 whose shapes weigh 1, so both kinds share one code and the national numbers keep their bits.

- **The national shape.** Per channel and draw, `hbar[t,c] = sum_g pop[g] w[g,c] h[g,t,c]` (summed from the first geo), with `sum_t hbar[t,c] = D[c]`. Every result of "Results" that reads `total[c] h[t,c] / H[c]` reads `total[c] hbar[t,c] / D[c]`: the contribution in each period (`sum_g` of the contributions of the geos), the response curve and marginal ROI, the results over a span, the response curves over periods, the trial of amounts and the reallocation. Under a change of a channel's variable (a multiplier, a span set to zero, a set of periods multiplied) the shape is recomputed **geo by geo**, from each geo's own adstock, before it is summed into `hbar`: saturation acts per geo, so the change cannot be applied to the national shape. A multiplier applies to every geo and period alike (Meridian `Analyzer`: one multiplier per channel for all geos); no allocation between geos is offered. The cost is about `G` times the national one.
- **Baseline** in each period: `sum_g (((B bs)[t] + tau[g] + sum_k xc[g,t,k] gamma[g,k]) sd + ybar) pop[g]`. Baseline plus contributions is the fitted national KPI `sum_g` of the fitted KPI of each geo, in KPI units.
- **ROI, contribution share, baseline share**: from `total[c]`, `S[c]` and `Y` as now.
- **Spend over a span or a set of periods** (`S_P[c]`) and **the spend seen** (`b_P[c]`) read the national series of the channel, the sum over geos of its variable in each period (for a national channel, its series).
- **Forecast.** The plan gives each channel's national variable in each future period, as now. It is allocated to the geos by the channel's **geo shares**, `s[g,c] = sum_t x[g,t,c] / sum over all g, t of x[g,t,c]` over the `T` periods of the data (by population, `pop[g] / P`, for a national channel, which needs no allocation: its planned series is scaled as its history). The intercepts `tau[g]` stay as they are; the knots and seasonality continue as now. A control of the plan must be national (one series, read by every geo); a control with a series per geo is at its mean, and a plan for one is refused (`PlanError`, `ControlPlan`). The planned frequency of a reach-and-frequency channel is the same in every geo. The predicted KPI adds `sigma[g] sd pop[g] z` per geo and period, the `z` drawn draw by draw, then in layout order.
- **Model comparison**: the fit metrics are of the national series, over the periods with a record; the holdout is the last periods of every geo. It is not a plan of the country: each geo's shapes and baseline read its own media, frequency and controls of the held-out periods, scaled as the model scaled those before them (medians, means and deviations of the periods fitted), and the expected KPI is summed over the geos. Decided 2026-12-23 from `bench/decisions/geo_holdout.py` (`bench/results/geo_holdout.json`): with the country's media allocated by the shares of the past and the controls per geo at their mean, as in a plan, the wMAPE of twelve synthetic geo datasets at the mode was 1.3 to 3.0%; with what each geo had, 0.6 to 1.8%. The controls make the difference; the media alone do not lower it.
- **Next move.** A plan per geo, and a rule of its own ("Next move of a geo model").
- **Evaluation of an event** stays a national model of days: a file of geos is summed to the country first (FORMATS.md "Geography").
- **Layers**: the run of the groups is a geo model too, with each group's variable the sum of its media in each geo. A national medium in a group with media per geo counts in each geo as the model allocates it, by population ("Scaling"); a group of national media alone is a national channel.
- **Memory**: the decomposition per geo, period and channel of every draw is not kept (at 47 geos, 156 weeks, 10 channels and 8,000 draws it would be about 6e8 numbers); the post-processing sums over geos draw by draw and keeps the national series. For the same reason a reallocation keeps no adstocked variable of a channel with a series per geo ("Budget reallocation", "Cost"): it is computed again from the geos' series, once for several steps.

### Results per geo

What the run of a geo model says about each geo over a span of the data, or over all of it: `geo_results(draws, model, kpi, spend, span)`, with the KPI and the spend as they are, per geo (one series for a national channel). Per draw, for geo `g`, channel `c` and the periods `P` of the span, with `share[g,t,c] = pop[g] w[g,c] h[g,t,c] / D[c]`:

- the **contribution** `total[c] sum_{t in P} share[g,t,c]`: what falls in the span, the carryover of earlier spend included;
- the **contribution of the span's activity** `total[c] sum_t (share[g,t,c] - share_P[g,t,c])`, with `share_P` the same where the channel's variable (the reach, for reach and frequency) is 0 in the span, over the `D[c]` of the data;
- the **ROI** `(contribution of the span's activity) v / S_P[g,c]`, with `S_P[g,c]` the geo's spend in the span. A national channel has neither: its spend per geo would be the assumption that it is spread by population, shown as a result. Its contribution is given. Decided 2026-12-30;
- the **baseline** `sum_{t in P} (((B bs)[t] + tau[g] + sum_k xc[g,t,k] gamma[g,k]) sd + ybar) pop[g]`.

Summed over the geos, each of these but the ROI is that of "Results over a span" in every draw, and the national ROI is the mean of the geos' weighted by their spend. The baseline and the contributions of a geo add up to its fitted KPI.

- **Above the country** (`above`): the share of the draws in which the geo's ROI is higher than the national one over the same span, both of the same draw. Decided 2026-12-30, since intervals side by side say little about a difference: the two ROIs move together over the draws. It is not a number without an ROI, and for a geo with all of the channel's spend in the span, whose ROI is the national one.
- **What it reports** is summarised over the draws ("Summary over draws"), with the geo's KPI over the recorded periods of the span (not a number without one) and its spend.
- **With mediators** ("Full funnel") a channel's numbers are of its total effect. What goes through mediator `j` in geo `g` is `kappa[j] w[g,j]` times what the channel adds to the mediator there, through the mediator's adstock; a mediator with one series for the country brings geo `g` the part `pop[g] w[g,j] / sum_g pop[g] w[g,j]` of it. `own[j]` is given per geo.
- **Memory**: the sums over the span are kept per draw, geo and channel, not the periods, so it does not grow with `T`. **Cost**: with a channel's variable at 0 in the span, only the first `max_lag` periods of the span and the `max_lag` after it are computed again; the rest of the span is 0 and the periods outside are as they were.
- **Its label** (`geo_label`): the lower of the channel's label in the run and of what its interval in the geo allows. It is `medium` when the 95% quantile of the contribution of its activity there, over the whole data whatever the span, is at most 6 times the 5% quantile (`INTERVAL_LOW`), and `low` past that and without activity. With a spend that is the ratio of the ROI. It is never `high`. What a mediator brings by itself in a geo takes the mediator's label, at most `medium`.
- **No budget is allocated between the geos.** An optimiser would pick the geos whose effect is overestimated by chance.
- **What is refused**: a span that is empty or reaches outside the data; series that are not those of the model, a spend in rows where its channel has none included.

Why never `high`. Decided 2026-12-30 from `bench/decisions/geo_effects.mjs` (`bench/results/geo_effects.json`): on the geo trials below, 192 of them, the ROI of each geo of the three channels with a spend per geo, against the truth. The bar, written down before the second half was run through, was that a geo's `high` and `medium` miss the truth no more often than the country's. No candidate met it: not the channel's label as it is, nor lowering it by the geo's own interval, by how much of its prior the geo's deviation `z[g,c]` keeps, or by both. Under the rule chosen `medium` missed 50 of 381 (13.1%), the country's `high` and `medium` 9 of 166 (5.4%); with `high` kept, `high` missed 17 of 75. So a geo's `medium` says less than the country's. 87% of the results are `low`. Over all of them, whatever the label, 659 of 2,880 intervals missed (22.9%), as did 137 of the 576 of the country (23.8%): most of the misses are of channels that the season hides. The trials do not cover the contributions of national channels or a full funnel, which take the same rule.

`above` is as good as the label beside it. Among the geos at `medium`, 73 of the 83 given 0.95 or more were above the country (88%), and 2 of the 30 given under 0.05. With the `low` ones it is 175 of 229 (76%), and 57 of 264 (22%): it is too sure of itself.

### Reliability labels of a geo model

The national rules, on the country's series of each channel and of the KPI and on the national results, but for what the geos add (`geo_data_flags`, over the `data_flags` of the country):

- **Local share.** `local_share` is how much of a channel's variation over time the geos do not share. With `x_gt` its variable per capita, `w_gt = x_gt - mean_t(x_g)` and `s_t = mean_g(w_gt)`, `local_share = sum_gt (w_gt - s_t)^2 / sum_gt w_gt^2`: 0 when the geos all move alike or nothing varies, 1 when they have nothing in common. It reads the periods with a record alone. A national channel has 0.
- **Data volume**, per channel: `points_per_effect = T_R (1 + (G_eff - 1) local_share) / (C + K)`, with `G_eff = (sum_g pop_g)^2 / sum_g pop_g^2`, the number of geos that count when weighed by population. The bounds are the national ones (`RATIO_LOW`, `RATIO_HIGH`), and each channel's label reads its own `data_level`. The run's `points_per_effect` and `data_level` are those of the channel that has the most, so the run's `insufficient_data` says that no channel has enough. A channel with a `local_share` of 0 counts as in a national model.
- **`no_geo_variation`**: `local_share` below 0.05 (`MIN_LOCAL_SHARE`). The geos add nothing to tell the channel's effect apart, but its interval is narrower than in a national model. At most `medium`.
- **`low_variation`** is not raised for a channel whose `local_share` is at least 0.5 (`LOCAL_VARIATION_SHARE`): its series of the country looks flat because the geos cancel out, and they are what tells its effect apart.
- No flag for few geos: the trials did not support one.
- But for that, `few_active_periods`, `low_variation`, `collinear`, `seasonal_overlap`, `season_unchecked` and `kpi_like_control` read the country's series; `kpi_like_control` reads a control with a series per geo as its sum over the geos, or, when it is a mean (a price, a temperature), as its average with the populations as weights, as FORMATS.md "To the country" does (`country_control` in the reference). The caller says which controls are means; the log density does not read it.
- The flags from the posterior and the results read the national effect coordinate and the national results. The hierarchy's parameters are not checked for convergence.

Decided 2026-12-22 from `bench/decisions/geo_labels.mjs` (`bench/results/geo_labels_rules.json`): 144 trials of 2 to 10 geos, made to break the model's assumptions. A national label on the same trials is the bar: a geo model's `high` and `medium` are to miss the truth no more often. The exception of `low_variation` was found on those trials, so it was tried on 144 others (`bench/results/geo_labels_confirm_rules.json`): `high` missed 5 of 32, the national model's 12 of 40. These counts are under the `seasonal_overlap` of 0.1.0; those under the present one are in "Reliability labels".

With periods without a record the rules stay as they are. Decided 2026-12-30 from `bench/decisions/geo_gaps.mjs`, with the same bar: half the trials have 26 weeks in a row without a record, half have 13 weeks with and 13 without in turn, in which the national model labels no channel above `low`. The bar was not met on the first 96 trials (`bench/results/geo_gaps.json`): of `high` or `medium`, the geo model missed 7 of 53 and the national model 2 of 21. It was met on 192 others (`bench/results/geo_gaps-seeds-2-5.json`), 9 of 110 against 4 of 46. Over all 288 the geo model missed 16 of 163 (9.8%) and the national model 6 of 67 (9.0%), a difference too small to tell from chance, and near the 10% a 90% interval misses by definition; of `high`, 3 of 25 against 6 of 34.

### Input errors of a geo model

Besides "Input errors" (in the engine `GeoError`: `GeoCount`, `Population`, `MixedChannel`, `NationalPerCapita`, `PerCapitaCount`, with the errors of the national model): no geo or more than `MAX_GEOS` geos (FORMATS.md "Geography"); a population that is not positive and finite; a channel whose series are not all per geo or all national; geos whose periods differ; a KPI missing in a geo (a KPI is never allocated); a per-capita KPI that is constant over all `g, t`; a national control asked for per capita; a `per_capita` that is neither empty nor one entry per control; a channel whose variable is zero in every geo and period. A channel that is zero in some geos only is modelled: those geos add nothing to its `D`, and their `z` follow the prior.

## Sampler

A port of the NUTS sampler of [nuts-rs](https://github.com/pymc-devs/nuts-rs) (MIT), version 0.19.0 (commit `f9a4e84`): multinomial NUTS with the generalised U-turn criterion, dual-averaging step-size adaptation and a diagonal mass matrix adapted during warm-up. The port keeps its notice (AGENTS.md §8.4). Only this model's `logp_and_grad` is implemented, not a general model language.

The defaults, decided from measurements with the engine (`bench/results/sampler.json` on models of spend alone, below, and `sampler_channels.json` and `sampler_large.json` on the model with every kind of channel):

| Setting | Value |
| --- | --- |
| Chains | 4, one worker each |
| Warm-up / draws per chain | 1,000 / 2,000 |
| Target acceptance | 0.99. A run is not repeated: divergent transitions that remain raise the warning `divergent_transitions` and are to lower the labels ("Reliability labels") |
| Maximum tree depth | 10 |
| Start | the posterior mode from the quick estimate below, moved in every unconstrained coordinate by a uniform number in [-1, 1) (`SAMPLER_START_JITTER`) drawn from the chain's stream (the jitter PyMC uses) |
| Scale of each parameter | estimated from the draws (below) |

Measured with the engine on the three synthetic datasets, 8 seeds each (24 runs of 4 chains, 1,000 draws after the warm-up; "within bounds" are the bounds of COMMANDS.md against PyMC's posterior; gradients and time are the medians on `weekly_3ch`, the time that of the slowest chain on the dev machine):

| Scale from / target / warm-up | Runs within bounds | Runs without a divergent transition | Gradients | Slowest chain |
| --- | --- | --- | --- | --- |
| draws / 0.90 / 1,000 | 12 of 24 | 5 | 0.86 M | 2.2 s |
| draws / 0.95 / 1,000 | 22 | 10 | 1.15 M | 2.8 s |
| **draws / 0.99 / 1,000** | **24** | **24** | 2.09 M | 5.2 s |
| draws / 0.99 / 500 | 24 | 24 | 1.53 M | 3.9 s |
| draws / 0.99 / 1,500 | 23 | 24 | 2.65 M | 6.7 s |
| draws and gradients / 0.95 / 1,000 | 10 | 10 | 0.42 M | 1.0 s |
| draws and gradients / 0.99 / 1,000 | 9 | 24 | 0.78 M | 1.9 s |

The 2,000 draws per chain come from the two datasets of "Channels" (`weekly_mixed`, `weekly_count`; 8 seeds each, `bench/results/sampler_channels.json`). With 1,000 draws a chain set has an `ess_bulk` of about 700 in its worst coordinate, and 3 runs of 16 touch a bound without being wrong (`rhat` 1.0107, a 5% quantile 0.301 sd from PyMC's, a standard deviation 1.27 times PyMC's in a coordinate with a long tail; no mean is further than 0.1 sd). With 2,000 all 16 are within bounds, the largest `rhat` is 1.0037 and the smallest `ess_bulk` 1,235. A longer warm-up does not do the same (1,500: 15 of 16).

At 0.95 more than half of the runs end with divergent transitions, so starting at 0.99 costs less than repeating them. The scale from the draws and the gradients, the default of nuts-rs, takes fewer gradients but misses the convergence bounds (`rhat` below 1.01, `ess_bulk` above 400) on `weekly_3ch` in every run. A warm-up of 500 did as well as 1,000 here, but one run of three did not converge with it on ten channels of every kind (`rhat` 1.019 on `weekly_10ch_mixed`, `bench/results/sampler_large.json`), so 1,000 stays.

Why the target has to be high: this posterior has curved regions (ROI against `ec`, `alpha` near its ends). Measured with PyMC's NUTS on the synthetic datasets, 4 chains (2026-12-05):

| Target acceptance | `weekly_3ch` | `weekly_low` | `weekly_short` |
| --- | --- | --- | --- |
| 0.90 (1,000 warm-up, 4,000 draws) | 33 divergent | 18 | not run |
| 0.95 (1,500 warm-up, 4,000 draws) | 3 | 1 | not run |
| 0.99 (1,500 warm-up, 8,000 draws) | 0 | 0 | 0 |

The 0.90 and 0.95 rows for `weekly_low` were measured with 3 knots, before the default rule gave it 2; with 3 knots it also had 0 divergent transitions at 0.99. Between the three settings the posterior means of `log_roi` differed by at most 0.04, about two standard errors of such a difference. The step size at 0.99 was about half of that at 0.95, so roughly twice the work per draw.

**Quick estimate** (`quick_estimate`). Before sampling, the engine finds the mode of the posterior on the unconstrained scale, the maximum of the same `logp_and_grad` the sampler uses. It gives an application a first decomposition in a few milliseconds and gives the chains a starting point. A quick estimate carries no interval and no reliability label; an application says the full calculation is still running.

The method is L-BFGS on `f = -logp` (**initial** settings):

- **Start** (`quick_start`): the centre of each prior: `log_roi = roi_mu`, `share = share_a / (share_a + share_b)`, `alpha = alpha_a / (alpha_a + alpha_b)`, `ec = ec_mu` (for `reach_frequency`, `log(ec - 0.1) = ec_mu`), `log_slope = slope_mu`, `b = 0`, `sigma = 1`; under the defaults `log_roi = 0.2`, `alpha = 0.5`, `ec = 0.8`. The `ec` of a media channel starts no nearer an end of `[0.1, 10]` than 1% of its width (`EC_START_INSET`), since `ec_mu` may lie outside it.
- **Direction**: the two-loop recursion over the last 8 pairs `s = x' - x`, `y = g' - g`, scaled by `(s . y) / (y . y)` of the newest pair. Without pairs, or when the direction does not descend, it is `-g` and the pairs are dropped.
- **Step**: 1, or `min(1, 1 / |g|)` when there are no pairs, halved up to 40 times until `f(x + step d) <= f(x) + 1e-4 step (g . d)`.
- **Pairs**: one is kept only if `s . y > 1e-10 |s| |y|`.
- **Stop**, with the reason reported: the largest `|g|` is at most 1e-6 (`gradient`); a step improved `f` by at most `1e-12 max(1, |f|)` (`improvement`); no step was accepted (`line_search`); 2,000 iterations (`iterations`, `QUICK_MAX_ITERATIONS`). The engine returns the point it reached in every case. A point where the log density is not finite (`sigma` underflowing to 0 or overflowing, in the reference as in the engine) is a step not accepted. The cap was 500 until 2026-12-20, when the geo models, which stop after 1,353 and 1,695 iterations, raised it; every quick estimate of the national goldens stops by `improvement` after at most 322 iterations, so none of them changed. The outcome model of a full funnel of geos often reaches the cap: on four of `synthetic_funnel.py` the effects of the channels were then within 1.1e-4 on the log scale of where the method stops when run on, and within 0.02 on two models whose season was held to `season_sd = 0.001`. So the package does not say of a quick estimate how it stopped (decided 2026-12-31).

Measured on the three synthetic datasets with the reference: it stops on `improvement` after 138 to 372 evaluations of `logp_and_grad` (the count moves with the last bits of the arithmetic). From 20 starts moved by a standard normal in every coordinate it reaches the same mode: the parameters differ by at most 3e-4 and the log density by at most 1e-7. The engine takes 3.4 to 4.5 ms on `weekly_3ch` and returns the same bits in Node, Chrome, Safari and Firefox (`bench/results/quick.json`).

**The algorithm**, as nuts-rs has it; the reference (`Chain` in `sampler_reference.py`) is the definition, and what follows is what a reader needs to find their way in it.

- **Space.** There is no momentum and no mass matrix as such. With `scale` the square root of the diagonal of the inverse mass matrix, the sampler moves in `z = x / scale` with a velocity `v` of unit kinetic energy `v . v / 2`; the energy is that minus `logp`. A leapfrog step of size `eps` is `v += eps/2 * grad * scale`, `x += eps * v * scale`, a new gradient, `v += eps/2 * grad * scale`.
- **One transition.** A velocity of standard normal numbers; then the tree doubles, forwards or backwards by the top bit of one output, until it turns, diverges or reaches the maximum depth. A new half is built recursively from single steps. It is merged into the tree when the U-turn is between the two halves themselves, and dropped whole when a part of it turned or a step in it diverged.
- **U-turn** between two states, the earlier `a` and the later `b`: `(x_b - x_a) / scale . v_a < 0` or `. v_b < 0`. It is checked across the merged span and, from depth 1, also between the right ends and between the left ends of the two halves.
- **Divergence**: the energy rose by more than 1,000 from the start of the trajectory, or is not finite. A fall of any size is not one.
- **The draw.** Each step weighs `exp(-energy error)`. A half takes over the draw of the tree it joins with probability `w_half / w_total` inside a half and `min(1, w_half / w_tree)` for the tree that holds the start; one uniform number is drawn only when that probability is below 1.
- **Step size**: dual averaging (`gamma` 0.05, `t0` 10, `kappa` 0.75, never above pi) on the mean over the steps of a transition of `min(1, exp(-energy error))`; a diverging step counts as 0. In the last part of the warm-up (below) the mean is of `2 min(1, e^-d) / (1 + e^-d)` instead, which also counts a large fall of the energy against the step. Before the first transition, and once more when the scale first changes, the starting step is searched by doubling or halving from 0.1 until the acceptance of one step crosses the target; the dual average continues from there without forgetting its history. The step actually used is the adapted one times a uniform number in [0.9, 1.1), drawn anew for every transition, after warm-up too.
- **Scale.** At the start `scale^2 = 1 / |gradient|` at the starting point. During warm-up two estimators run over the draws that moved (a draw that stayed at its start is left out, and so is one from a diverged transition that ended within 4 steps of it): the one in use and the next one, which replaces it at each switch. From 3 draws on the scale is recomputed after every transition, `scale^2` being the mean of the squares the estimator holds (it adds `(x_n - mean_(n-1))^2`, which is nuts-rs's sum, not the usual variance), kept within [1e-20, 1e20]. nuts-rs's own default, `scale^2 = sqrt(squares of the draws / squares of the gradients)`, is kept as a setting: on the synthetic datasets it took 2 to 2.7 times fewer gradients but mixed worse (the table above).
- **Warm-up of `W` transitions**: the first `0.3 W` switch every 10 counted draws; then the windows are 80, 120, 180, ... draws (1.5 times the last), a switch being made only while the next window still fits before the last `0.15 W`; in those the scale is fixed and only the step size adapts. The transition `W - 1` hands over the averaged step size.

The engine (`sampler`) follows the reference step by step: the same arithmetic in the same order and the same random numbers in the same order, checked against `sampler.json` (COMMANDS.md). It differs in what cannot show in a draw: a trajectory is built in states that are allocated once per chain, and a setting out of range is brought into it (a negative warm-up is none, a maximum depth below 1 is 1 and one above 20 is 20, so that a setting cannot make a chain allocate without bound). Where the reference catches an arithmetic error of Python and calls the step divergent, the engine's arithmetic gives an infinity or a NaN, and the step is divergent when its energy comes out not finite or more than 1,000 above the start; that the two agree at every such step is not proven.

Left out of the port: nuts-rs's soft clipping of gradients above 1e9, the offset of `z` (it cancels in everything above), and every other sampler, adaptation and storage it has.

**Random numbers.** Defined here and in the reference, not taken from nuts-rs (ChaCha8 and a ziggurat, which cannot be matched bit for bit):

- **Generator**: xoshiro256++ 1.0 (Blackman and Vigna). Its four words are the first four outputs of splitmix64 started at the seed, an unsigned 64-bit integer.
- **Chains**: chain `k` (from 0) uses the generator after `k` jumps. A jump is 2^128 outputs, so the streams of the chains cannot overlap. The reference tests prove the jump from the generator's linear map.
- **Uniform**: the top 53 bits of one output times 2^-53, in [0, 1).
- **Normal**: Box-Muller. With `u1 = (top 53 bits + 1) 2^-53` in (0, 1] and `u2` a uniform from the next output, `r = sqrt(-2 log u1)`; the value is `r cos(2 pi u2)` and the next call returns `r sin(2 pi u2)`.

The engine's bits and uniform numbers equal the reference's exactly. Its normal numbers differ from the reference's by at most 4.4e-16 on the golden's 180 values, because MoonBit's `log`, `sin` and `cos` are not Python's; among MoonBit's own backends they also differ in the last bit, so the promise below is about the wasm-gc build.

**Reproducibility.** The seed is part of the run config, and chain `k` draws from the stream above. The aim is that the same data, settings and seed give the same draws in every browser. That holds only if the elementary functions (`exp`, `log`, `sin`, `cos`) are computed by the same code everywhere; the engine uses MoonBit's own, which the wasm-gc build computes without calling the host (TOOLCHAIN.md "Elementary functions").

## Diagnostics

Per parameter, from `chains x draws`:

- `rhat`: rank-normalised split R-hat, the larger of the bulk and the folded value.
- `ess_bulk`: the effective sample size of the rank-normalised split chains, with Geyer's initial monotone sequence on the autocorrelations.

Both follow Vehtari, Gelman, Simpson, Carpenter and Buerkner (2021) as Stan and ArviZ compute them; on the test chains they differ from ArviZ 1.3.0 by at most 3e-11 (`rhat`) and 1.3e-10 relative (`ess_bulk`). Ranks give ties their average; the normal score of rank `r` among `n` is `norm_ppf((r - 3/8) / (n + 1/4))`; `norm_ppf` is P. J. Acklam's rational approximation (relative error below 1.2e-9).

Where the reference has no value the engine returns NaN instead of an error: both for no chain, fewer than 4 draws a chain (`MIN_DRAWS`) or chains of different lengths, `rhat` for chains whose draws are all equal, whose autocorrelation is undefined (`ess_bulk` is then `n log10(n)` for `n` draws in all, as in the reference, the most it ever returns). A NaN `rhat` counts as not converged.

Quantiles everywhere are NumPy's default: linear interpolation between order statistics at position `q (n - 1)`.

Per run: the number of divergent transitions after warm-up, the step size and the tree depths.

## Results

All in KPI units, per draw, then summarised over draws (mean and the 5%, 50% and 95% quantiles):

- **Decomposition** (`decompose`): `baseline[t] = (base b)[t] sd(y) + mean(y)`, `contribution[t,c] = total[c] h[t,c] / H[c]`. Baseline plus contributions is the fitted KPI.
- **ROI**: `total[c] v / S[c]`, which is `roi[c]` for an `roi` channel; none for a channel without spend. **Contribution share**: `total[c] / sum_t y[t]`, which is `share[c]` for a `share` channel.
- **Baseline share**: `B / (B + sum_c total[c])` with `B = sum_t baseline[t]`, the share of the fitted KPI the baseline gives. Below 0 when the contributions exceed the fitted KPI.
- **Response curve** (`response_curve`): the channel's total contribution if its variable in every period, the media before the KPI included, were multiplied by `m`. For `media`: `beta sum_t hill(m a[t], ec)` with `beta = total / H`. At `m = 1` it is `total`; at `m = 0` it is 0. For `reach_frequency` it is the reach that is multiplied, at the frequency of the data, so the curve is the straight line `m total`; a curve over frequency is not computed.
- **Marginal ROI** (`marginal_roi`): the slope of the response curve at `m = 1` times `v / S[c]`, the KPI value of the last unit of spend at the channel's present level. For `media` the slope is `beta sum_t a[t] ec / (a[t] + ec)^2`; for `reach_frequency` it is `total`, so the marginal ROI equals the ROI. None for a channel without spend.

Summary over draws (`summarize`): the mean (the sum over draws from the first, divided by their number) and the 5%, 50% and 95% quantiles ("Diagnostics": NumPy's default; between two order statistics `x[i]` and `x[i+1]` at fraction `g` the value is `x[i] + (x[i+1] - x[i]) g` for `g < 0.5` and `x[i+1] - (x[i+1] - x[i]) (1 - g)` otherwise, as NumPy computes it). A value that is not a number in any draw (the ROI of a channel without spend) makes the whole summary not a number. `results` summarises, from the unconstrained draws: the baseline and every channel's contribution in each period, the baseline share, and per channel its total contribution, ROI, contribution share, marginal ROI and the response curve at each multiplier asked for.

### Results over a span

What the run of the whole data says about a span of its periods (a month, a season, the weeks of a campaign): `spans(draws, data, kpi, spend, spans)`, each span its first period and its number of periods, with the data's KPI and spend as they are. Decided 2026-12-14.

- **Per draw**, for a span `P`, with `contribution[t,c]` and `baseline[t]` as "Results" decomposes them:
  - the **contribution in the span** `sum_{t in P} contribution[t,c]`: what falls in it, the carryover of earlier spend included. Over a set of spans that covers the data once, these add up to the channel's total;
  - the **contribution of the span's activity** `total[c] (H[c] - H_P[c]) / H[c]`: what the channel's variable in the span brought over the whole data, its carryover into later periods included, as the difference with the same draw's shape `h_P` when the variable (the reach, for reach and frequency) is 0 in the span, `H_P[c] = sum_t h_P[t,c]` (sums from the first period). What would come after the last period of the data is not counted, and what the media before the KPI brings is in no span's activity ("Media before the KPI");
  - the **ROI of the span** `(contribution of the span's activity) v / S_P[c]`, with `S_P[c]` the channel's spend in the span (summed from its first period); not a number when it is 0 or the channel has no spend;
  - the **share of the span** `(contribution in the span) / sum_{t in P} y[t]`, not a number when that sum is 0, and the baseline in the span `sum_{t in P} baseline[t]`.
- **What it reports** per span, summarised over the draws ("Summary over draws"): the baseline in the span; per channel the contribution in the span, the contribution of its activity, its ROI and its share; and the span's KPI and each channel's spend in it.
- **What is refused**: a span that is empty or reaches outside the data.
- **Its label** ("Reliability labels"): each channel's span takes the channel's label in the run.

### Response curves over periods

What a channel's spend in a set of periods brings when it is changed, the rest of its spend as it was: `period_curves(draws, data, spend, periods, multipliers)`, with `P` a set of periods (any, not only consecutive: a month, the busy months of the year, the whole data) and the multipliers asked. Decided 2026-12-16.

- **Per draw**, for each channel `c`: with `h_{P,m}` the shape of the channel ("Media transforms") when its variable (the reach, for reach and frequency, at the frequency of the data) is multiplied by `m` in the periods of `P` and kept elsewhere, and `H_{P,m}[c] = sum_t h_{P,m}[t,c]` (sums from the first period),
  `curve_P(c, m) = total[c] (H_{P,m}[c] - H_{P,0}[c]) / H[c]`.
  What would come after the last period of the data is not counted. The amount on the axis is `m S_P[c]`, with `S_P[c]` the channel's spend in `P`.
- **The next unit's return** at `m`, `marginal_P(c, m) = (d curve_P(c, m) / dm) v / S_P[c]`: the slope of the curve over the spend. The adstock is linear in the variable, so with `a` the adstocked variable at `m` and `a_P` that of the variable in `P` alone, `d H_{P,m} / dm = sum_t ec a_P[t] / (a[t] + ec)^2` (`hill` with slope 1); for reach and frequency the curve is a straight line.
- **What holds** (tested besides the goldens): `curve_P(c, 0) = 0`. At `m = 1` a run of consecutive periods gives "the contribution of the span's activity" of "Results over a span". With `P` every period and no media before the KPI the curve is "Results"' response curve and `marginal_P(c, 1)` its marginal ROI. For spend and volume channels the curve increases with `m` and bends down (it is concave); for reach and frequency it is a straight line.
- **Sets are not added.** Changing two sets at once is not the sum of changing each when the carryover of one reaches the periods of the other (within `max_lag`): carryover and saturation overlap there. Several months are one `P`, never the curves of each month added.
- **The spend seen.** The curve is inside the spend seen up to `b_P[c] = max_t x[t,c] / max_{t in P} x[t,c]`, with `x` the channel's variable: past it, the variable of a period of `P` is beyond the largest of any period of the data. A variable that is 0 throughout `P` has no end (`b_P` is infinite). With `P` every period `b_P = 1`, as Meridian draws its curves dotted above the present spend; a quiet month has room up to what the busy months saw. Past `b_P` the curve rests on the form of the model, not on data: an application draws it dotted and says so. Decided 2026-12-16.
- **Its label** ("Reliability labels"): the channel's label in the run, inside and outside the spend seen alike. On the trials of `bench/decisions/curves.mjs` (`bench/results/curves.json`), the 90% interval of the curves of `high` channels missed the truth at 3.3% of the points inside the spend seen and 5.6% outside, over the whole data, single months and three months together, at multipliers 0.5 to 5; the truth there has the model's own form, so this does not measure what a wrong form would do far outside the data, which an application says instead of lowering the label. Decided 2026-12-16.
- **What it reports**, per channel with spend in `P`, summarised over the draws ("Summary over draws"): `S_P[c]`, `b_P[c]`, and at each multiplier `curve_P(c, m)` and `marginal_P(c, m)`. A channel without spend has no amount to put on the axis and is left out; an application says so.
- **Trying amounts** (`period_trial(draws, data, spend, periods, multipliers)`): one multiplier `m[c]` per channel of the model, the new amount in `P` being `m[c] S_P[c]`. Per draw, for each channel with spend in `P`, its curve `curve_P(c, m[c])`, its **change** `curve_P(c, m[c]) - curve_P(c, 1)` against the present spend, and `marginal_P(c, m[c])`; and the **total change** `sum_c change[c]` over those channels, summed from the first. The channels' shapes do not depend on one another, so the total is what changing them all at once gives. Differences and totals are taken draw by draw and then summarised: the median of a total is not the total of medians. It reports per channel `S_P[c]`, `b_P[c]`, `m[c]` and the summaries of its curve, change and next unit's return, the summary of the total change, and the present and tried spend of those channels together (`sum_c S_P[c]` and `sum_c m[c] S_P[c]`, from the first channel); channels without spend in `P` are left out, whatever their multiplier. Multipliers that are not one per channel are refused. An application offers amounts up to 5 times the present one (decided 2026-12-16).
- **Totals** (`period_totals(draws, data, spend, sets, multipliers)`): what the channels of a set bring together when their spend in it is multiplied by one `m`, for several sets, each by itself (`P` one of them, the spend outside `P` as it was). With `S_P = sum_c S_P[c]` over the channels with spend in `P`, from the first, per draw
  `total_P(m) = sum_c curve_P(c, m)`, `roas_P(m) = total_P(m) v / (m S_P)` and `marginal_P(m) = (sum_c d curve_P(c, m) / dm) v / S_P`,
  then summarised: the interval of a total is not the sum of the channels' intervals. It reports the channels, `S_P`, `b_P = min_c b_P[c]` and the summaries at each multiplier; `roas_P(0)` is not a number. A set without spend has no channel, `S_P = 0`, and `b_P` and every summary not a number. Its label is the lowest of its channels' labels in the run; without a channel there is none. For one channel the total and `marginal_P` are its own. Decided 2026-12-27.
- **What is refused**: an empty `P`, a period outside the data, and a multiplier below 0 or not finite.

### Budget reallocation

`reallocate` finds the spend of each channel, over the periods of the data, that gives the most KPI for a total budget, and what that spend is expected to give. Decided 2026-12-07; the bounds follow the budget as Meridian's do since 2026-12-10.

- **What moves.** Each channel with spend (`S[c] > 0`) between `lower[c] g S[c]` and `upper[c] g S[c]`, where `g = budget / sum_c S[c]` scales the present spend to the budget (Meridian's bounds: `(1 -+ range) x budget x present share`); by default `lower = 1 - REALLOCATION_RANGE` and `upper = 1 + REALLOCATION_RANGE` with `REALLOCATION_RANGE = 0.3`, Meridian's default. With the present budget `g = 1`. A channel without spend keeps its contribution; with no channel with spend, `g = 1`. The budget defaults to the present total `sum_c S[c]`. Bounds whose sum leaves out the budget (`sum lower g S > budget` or `sum upper g S < budget`, which the defaults never do) bring it to the nearer end, and the budget used is reported. The curves are read at `spend / S[c]`, so a budget far from the present one reads them far from the spend the data saw.
- **What is maximised.** The mean over the draws of the channels' total contribution, each channel at multiplier `m[c] = spend[c] / S[c]` on its response curve ("Results": the variable of every period, the media before the KPI included, is multiplied by `m[c]`, so the spend keeps its pattern over time).
- **How.** Every channel starts at its lower bound. What remains of the budget is given out in `REALLOCATION_STEPS = 1000` equal steps; each step goes to the channel whose curve, averaged over the draws, gains the most from it, among those still below their upper bound; a tie goes to the first channel. The curves are concave (`hill` with slope 1; a straight line for reach and frequency), so the result is the optimum within one step. Channel `c`'s spend after `k` steps is `lower[c] g S[c] + k step`, and a channel takes a step only if that stays at or below `upper[c] g S[c]`; when the upper bounds bind, up to a step per channel can be left over. A step's gain for channel `c` at spend `x` is `mean_d [curve_d(c, (x + step) / S[c]) - curve_d(c, x / S[c])]`, each curve summed over the periods from the first, the draws averaged from the first.
- **Cost.** Each draw keeps the adstocked variable of each channel that moves, and each step recomputes one channel's curve in every draw: memory and time grow with draws x channels x periods. The variable of a channel with a series per geo is not kept: it is computed once for every 32 of the channel's steps (`STEPS_AT_ONCE`), whose gains do not depend on the other channels, so the result is the same to the bit. The caller chooses the draws it passes (all of them, or a thinned set).
- **What is refused.** Bounds that are not one per channel or not `0 <= lower[c] <= upper[c]` and finite, a budget that is not finite or is below 0, steps that are not from 1 to `MAX_REALLOCATION_STEPS` (100,000), and no draws.
- **What it reports.** The budget used; per channel the spend before (`S[c]`) and after and the steps it took; and summarised over the draws ("Summary over draws"): each channel's contribution before and after, its ROI after (`contribution v / spend`, none without spend), and the total contribution of all channels before and after, and their difference. With them, per channel, the end of the spend seen ("Response curves over periods"), which over the whole data is 1: a channel moved past it (`m[c] > b[c]`) is read outside the data. Not a number for a channel without spend.
- **Over a set of periods** (`reallocate_periods(draws, model, spend, periods, ...)`): the best split of the budget of a month, or of the busy months, the spend outside the set `P` as it was. It is the same but for what it reads: `S_P[c]` in place of `S[c]` (so the channels with spend in `P` move, and the budget is `sum_c S_P[c]` by default) and `curve_P(c, m)` in place of the response curve, the carryover into the periods after `P` included; `b_P[c]` is the end of the spend seen. A channel without spend in `P` has no spend and no contribution, before and after, and does not move. `curve_P` is concave too (`hill` of a line in `m`), so the result is the optimum within one step, and the uplift is the total change of `period_trial` at the multipliers `spend after / S_P`. A step computes it as `sum_t ec m a_P[t] / ((m a_P[t] + a_0[t] + ec) (a_0[t] + ec))`, with `a_P` and `a_0` the adstocked variable of `P` and of the rest, over the periods `P` reaches (`a_P[t] > 0`).
  **With media before the KPI, `P` every period is not the whole data**: there the media before the KPI are multiplied too ("What is maximised"), and here they are outside `P` and stay. Without them the split, the budget and the uplift agree; the totals differ by what the channels without spend bring, which the whole data keeps.
  Refused besides: an empty `P`, a period outside the data and a period given twice. Decided 2026-12-27 (issue #52).

### Forecast

`forecast` gives the KPI expected over `H` periods after the data under a planned spend: what the channels add, the carryover of past spend included, and the baseline. Decided 2026-12-07.

- **The plan.** Per channel its variable in each future period, in the data's units (spend, impressions or other volume, reach, activity), and per reach-and-frequency channel its frequency. The variable is divided by the median the model scaled the channel's history with (`media_median`).
- **The baseline in the future** (`future_base_design`, row `h` for period `t = T + h`):
  - Knots: the trend stays at its last level, so the row is 1 on the last knot and 0 on the others.
  - Seasonality continues: `sin(2 pi k t / period)`, `cos(2 pi k t / period)`.
  - Weekdays continue: the row is 1 on the column of the day of the week `(w + t) mod 7`, none on Monday.
  - Controls: a control with planned values is standardised with the mean and standard deviation of its history (0 if the history is constant). A control without them is at its mean, which is 0. The result says which controls were assumed.
- **The channels.** Each channel's planned variable is appended to that of the data, with its media before the KPI, and transformed as one series ("Media transforms"). This puts the carryover of the last `max_lag` periods into the first future periods. The contribution in period `t` is `beta h[t]`, with `beta = total / sum_t h[t]` over the periods of the data, as in "Results".
- **Expected KPI** `baseline + sum_c contribution[c]`. With a noise seed it also gives the **predicted KPI**, `expected + sigma sd(y) z`, which adds the observation noise. The `z` are standard normal numbers from the engine's generator (seed, chain 0), drawn draw by draw and within a draw period by period.
- **What it reports**, summarised over the draws ("Summary over draws"):
  - in each future period: the baseline, each channel's contribution, the expected KPI and, with a seed, the predicted KPI;
  - over the horizon: each channel's total contribution, the uplift (the sum of all contributions), and the expected and predicted totals.
- A plan whose series do not have `H` values for each channel, or hold a value that is negative or not finite, is refused; so are a negative `H`, a plan for a control the model does not have, and baseline columns of the plan's periods that are not the model's (`BaseColumns`: not as many, or a column not as long as the first). These refusals, and those of "Next move", "Evaluation of an event", "Results over a span" and "Response curves over periods", are `PlanError`.

### Next move

`next_move` says, before a test is run, how much the interval of each channel's effect would narrow if the next `H` periods followed a plan: the pre-posterior by importance weighting of the draws (as PyMC-Marketing's lift-test notebook does). Decided 2026-12-12 from `bench/decisions/next_move_methods.py` (`bench/results/next_move.json`): against refitting with the periods appended it was as close as a Laplace update at the mode and closer than a Fisher update of the draws' covariance.

- **The plan** is given as for `forecast` ("Forecast"): the baseline columns of the plan's periods and each channel's variable (and frequency) in each of them. The caller chooses the plans.
- **Per draw `d`** (of `S`): the expected KPI of each period of the plan, `m[d,h]`, as `forecast` computes it, and the noise in KPI units, `s[d] = sigma sd(y)`; and each channel's total contribution over the data's periods, `total[d,c]` ("Mean and likelihood"). The ROI is `total v / S[c]`, a constant times the total, so its interval narrows in the same ratio, and the total also covers a channel without spend.
- **Replications.** For `r = 0 .. NEXT_MOVE_REPLICATIONS - 1` (30; at least 1), with the engine's generator (the seed, chain 0): one uniform number `u` picks the draw `k = floor(u S)`, then `H` standard normal numbers `z` give a KPI of the plan's periods, `y[h] = m[k,h] + s[k] z[h]`, period by period. Each draw is weighted by the likelihood of `y`: `l[d] = -0.5 sum_h ((y[h] - m[d,h]) / s[d])^2 - H log s[d]` (sum from the first period), `w[d] = exp(l[d] - max_d l)`, then truncated at `mean(w) sqrt(S)` (Ionides 2008; the mean is the sum from the first draw over `S`). The effective number of draws of the replication is `(sum w)^2 / sum w^2`, the sums from the first draw.
- **Width.** `width(x, w)` of positive values is `q(0.95) - q(0.05)` on `log x`, with the weighted quantile: sort the values ascending (ties in the order of the draws), normalise the weights to sum 1 (the sum from the first), give each sorted value the midpoint of its cumulative weight, `c[i] = (w[0] + ... + w[i]) - w[i] / 2`. `q(p)` is the first value if `p <= c[0]`, the last if `p > c[S-1]`, and otherwise, with `j` the first index such that `c[j] >= p`, `x[j-1] + (x[j] - x[j-1]) (p - c[j-1]) / (c[j] - c[j-1])`. Before the plan every draw weighs `1 / S`.
- **What it reports.** Per channel the **ratio** of the width after the plan to before, the mean over the replications (the sum from the first over their number); not a number when the width before is 0. And the **effective draws**, the median over the replications of their effective number ("Summary over draws"' quantile), with the number of draws `S`. A ratio of 0.9 means the 90% interval of the channel's ROI would be about 10% narrower on the log scale.
- **What it assumes.** That the model keeps its form: the periods appended are fitted with the same baseline. On data under one year, a plan that reaches one year would bring in the seasonal terms ("Defaults"), and on the trials no prediction matched the refit then.
- **Its label** ("Reliability labels", `next_move_label`): at most the channel's own label; at most `medium` when the effective draws are below `NEXT_MOVE_ESS_SHARE = 0.4` of `S`; `low` when the data covers less than one year (`T < P`) and the plan reaches it (`T + H >= P`). On the trials, below 0.4 of the draws the 90% point of the error in the log ratio rose from 0.18 to about 0.4.
- **What is refused**: what `forecast` refuses, and fewer than one draw.

### Next move of a geo model

A plan that differs by region (a channel paused in some of them) says more about its effect than one that moves the country as a whole, so the plan of a geo model is given per geo. The result is the country's. Decided 2026-12-31 from `bench/decisions/geo_next_move.py` (`bench/results/geo_next_move_0.json`, `geo_next_move_1.json`).

- **The plan**: the variable (and the frequency) of each channel with a row per geo as `G` series of `H` periods, one series for a national channel. The baseline columns and the controls are those of a forecast ("Results of a geo model"): a planned control is national, one with a series per geo is at its mean.
- **Per draw `d`**: the expected KPI `m[d,j]` of each of the `N = G H` pairs of a geo and a period, geo by geo: the geo's baseline and its part of each channel's contribution, `total[c] pop[g] w[g,c] h[g,t,c]` over the sum of `pop w h` over the geos and the data's periods; the noise `s[d,g] = sigma[g] sd(y) pop[g]`; and `l[d,c] = log total[d,c]`.
- **The ratio.** The totals' logs and the KPI are taken as jointly normal with the moments of the draws (over `S`): `A = cov(m) + diag(mean_d s[d,g]^2)` (`N x N`), `k[c] = cov(m, l[c])`, and the ratio of channel `c` is `sqrt(max(1 - k' A^-1 k / var(l[c]), 0))`, that of the standard deviations of its log effect after and before; not a number when the variance is 0. `A = L L'` (Cholesky) gives `k' A^-1 k = |L^-1 k|^2`. Nothing is simulated: the seed is not read, and there are no effective draws (not a number).
- **Why not the weights of "Next move".** With `G H` values they fall on few draws: at 10 geos they said 0.59 of the width on average where the refits had 0.89 (first seed). Against 126 plans on 18 trials (2, 5 and 10 geos; three kinds of data; plans of 4, 13 and 26 weeks, half of them different by geo), each refitted with the plan's periods appended, the gap of the log ratios was, on the two seeds:

| | median | 90% point |
|---|---|---|
| the weights of "Next move" | 0.086, 0.095 | 0.49, 0.36 |
| jointly normal (adopted) | 0.065, 0.078 | 0.30, 0.30 |
| the weights given each channel's best linear guess from the KPI | 0.061, 0.079 | 0.29, 0.31 |

- **How far to trust it.** No way met the bar set before the trials, a median of at most 0.07 and a 90% point of at most 0.2 on both seeds; the last two could not be told apart, and the one without simulation was taken. Of the 63 channels it said would narrow to 0.8 or less, 51 came to 0.9 or less in the refit and 8 did not narrow; all 8 were on data with a strong season that differs by geo, which the model's shared season cannot follow (90% point 0.46 and 0.39, against 0.18 and 0.19 on steady data).
- **Its label**: at most `medium` (flag `several_geos`), and `low` with `form_changes`. Decided 2026-12-31.
- **`G = 1`** is the national model: "Next move", value for value.
- **Cost**: `S N^2 / 2` products for `A` and `N^3 / 6` for `L`. The engine's export takes `N` up to `MAX_GEO_PLAN` (4,000), decided 2026-12-31 from `bench/timing/geo_after_run.mjs`.
- **What is refused**: what "Next move" refuses, a series that is not one per geo (or one for a national channel), and a full funnel of geos, which was not measured.

### Evaluation of an event

What a sale, a campaign or a season's event brought: the KPI of its days over what those days would have brought without it, with the advertising at its pace before it. Decided 2026-12-13 from `bench/decisions/event.mjs` and `bench/decisions/event_labels.mjs` (`bench/results/event.json`, `bench/results/event_labels.json`).

- **The model** is one of days ("Baseline": the weekday columns) fitted on the days before the event, `T = a` for an event that starts on day `a` (from 0) and lasts `n` days, with the periods the user declared as controls and the advertising, if any, as channels ("No channels" otherwise).
- **The model's channels** are those with activity before the event; a channel with none is left out of the model (there is nothing to fit its effect on).
- **The plan** of the event's days is given as for `forecast` ("Forecast"): the baseline columns of its days (the declared periods as they fall in them, but the event's **own declared period**, when it has one, 0 on the event's days: the baseline is that of the days without the event) and each channel's variable at its **pace** (`event_pace`), the mean of its variable over the `EVENT_PACE_DAYS` (56) days before the event (all of them when fewer); for reach and frequency the frequency's pace is its plain mean over the same days. Days after the event may follow in the same plan.
- **Per draw `d`**: the predicted KPI of each day of the plan, `expected + sigma sd(y) z`, with the `z` drawn as `forecast` draws them (the seed, chain 0; draw by draw, day by day). For each **segment** (a first day and a number of days within the plan; the event, and the days after it), the baseline `B[d] = sum` of the predicted KPI over its days and the actual `A = sum` of the KPI over them, both from the first day.
- **What it reports** per segment, the baseline `B[d]` and the **uplift** `A - B[d]`, summarised over the draws ("Summary over draws"); `A`; and the **multiplier** `A / B`, read from the quantiles of the baseline (`event_multiplier`), since a draw whose `B[d]` is not above 0 has no multiplier and a KPI of days with spikes has such draws (seen on real data). With `b05`, `b50` and `b95` the 5%, 50% and 95% points of `B`: when `b05 > 0`, its 5%, 50% and 95% points are `A / b95`, `A / b50` and `A / b05` (the first and the last exchanged for `A < 0`), and its mean is the mean of `A / B[d]` when every `B[d]` is above 0, not a number otherwise; when `b05 <= 0 < b50` and `A > 0`, its 5% and 50% points are `A / b95` and `A / b50`, its 95% point is infinite (the baseline may be nothing: no upper bound) and its mean is not a number; otherwise it is not a number. This is how the label's rule was measured (`bench/lib/event.mjs`). The uplift is that of the event and of the advertising above its pace together: it is never said to be the advertising's.
- **Against earlier occurrences.** When the event's own declared period has days before the event (last year's sale declared under the same name), its coefficient holds what those brought. The event's days are then read a second time from the same draws, with the period as declared (1 on the event's days): the multiplier against a baseline that holds the effect of the earlier occurrences, about what the event brought over an occurrence like those. It is reported beside the first and takes the event's label. Measured 2026-12-15 (`bench/decisions/event_own_period.mjs`): with the period left at 1 in the only baseline, the multiplier was 0.60 of the truth over the 72 trials and no interval held the truth; at 0 it is the evaluation the label's rule was measured with. A period with no day before the event gave the same numbers either way.
- **Check windows** (`check_windows(a, n, declared, P)`): up to `EVENT_CHECKS` (4) windows of `n` days that end before the event, the latest first, each with at least `P` days before it (`P = floor(periods per year)`, 365 for days), clear of the declared periods. From the end `e = a`: the window `[e - n, e)` is taken when `e - n >= P` and it meets no declared period, and then `e = e - n`; when it meets one, `e` becomes the first day of the earliest declared period it meets. Each is evaluated as the event is, on the days before it, but with `EVENT_CHECK_SAMPLER` (4 chains of 500 + 500 transitions, the sampler the label's rule was measured with; a caller may give fewer, and an application then says the label is only a guide), and its multiplier read as a check of the baseline: nothing was declared there, so it should be near 1. A declared period whose first day is before the data's first day still keeps the windows clear of it. An event of no days is refused (`EventLength`).
- **A control that moved with the event.** A control may jump during the event because of the event (page views, baskets): its coefficient then explains part of what the event brought and the multiplier comes out too near 1. For each control the caller names (the user's own columns, not the declared periods), the event's days are read again from the same draws with that control at its usual level, its `event_pace`, and the rest of the plan as it was. The control **moved with the event** (`moved_with_event`) when the medians of the two multipliers, both finite and above 0, differ by a factor of at least `1 + EVENT_USUAL_CHANGE` (0.05), either way. It is reported with that multiplier and does not change the label: a cause of the event's sales (a price cut) moves the multiplier just as its result does, and no number tells them apart, so the user decides whether to leave the column out. The second multiplier is a sign, not a better estimate. Decided 2026-12-17 from `bench/decisions/comoving.mjs` (`bench/results/comoving.json`): on 36 trials the KPI plus noise at correlation 0.8 made all 24 intervals of the events with a lift miss the truth, and the rule names it in 23; two controls that have nothing to do with the event moved the multiplier by at most 4.1% and were never named (72 runs).
- **Its label** (`event_label`, "Reliability labels").
- **What is refused**: what `forecast` refuses, a segment that is empty or reaches outside the plan, and an actual KPI that is not as long as the plan or holds a number that is not finite.

### Model comparison

How well a model fits and predicts, so that models with different settings can be compared side by side. Decided 2026-12-07.

- **Fit metrics** (`fit_metrics(actual, fitted)`), as fractions, over the periods given, sums from the first period:
  - `r2 = 1 - sum_t (y[t] - f[t])^2 / sum_t (y[t] - mean(y))^2`; not a number when the KPI is constant.
  - `mape = mean over the periods with y[t] != 0 of |y[t] - f[t]| / |y[t]|`. Periods where the KPI is 0 are left out and their number is reported (`mape_excluded`); not a number when every period is 0.
  - `wmape = sum_t |y[t] - f[t]| / sum_t |y[t]|`, over every period; not a number when the KPI is 0 throughout.
- **The fitted KPI** is one series: in each period the mean over the draws of the expected KPI, baseline plus contributions (`fitted`; Meridian does the same). Over the data it gives the in-sample metrics.
- **Holdout.** The last `ceil(T / HOLDOUT_DIVISOR)` periods (`holdout_length`, `HOLDOUT_DIVISOR = 10`: 11 of 104 weeks, 16 of 156) are held out. A second model with the same settings (channels, priors, baseline configuration, sampler) and the same media before the KPI is fitted to the periods before them, and the held-out periods are predicted from their actual media, frequency and controls (`held_out`; for a national model what `forecast` gives for them as a plan); the expected KPI, averaged over the draws, is the fitted series of the holdout metrics. The caller runs the second fit (it costs a second run); when the earlier periods cannot make a model ("Input errors"), the comparison shows the in-sample metrics alone.

## Layers

The results are given at three layers: every medium, every group of media (a function such as search or video, as the user classifies them), and all advertising. Decided 2026-12-11 from `bench/decisions/layers.mjs` (`bench/results/layers.json`).

- **Two runs.** The media layer is a model whose channels are the media; the group layer is a model whose channels are the groups, each group's variable the sum of its media's spend over the periods. A group's media before the KPI is that of its media whose variable is their spend; a medium with another variable has no spend known there and adds zeros. Each is fitted on its own, so the two layers' numbers need not add up.
- **All advertising** is read from the run of the groups, not fitted as one channel: fitted as one, media with different carryover and saturation are forced into one shape and the interval comes out narrow and off (on the trials 15 of 25 `high` were wrong).
- **Pooled ROI** (`pooled_roi(draws, members)`): the ROI of a set of channels taken together in one run, per draw `sum_c total[c] v / sum_c S[c]` over the members with spend (`S[c] > 0`), both sums from the first member, then summarised ("Summary over draws"). Not a number when no member has spend. All advertising is the pooled ROI of every channel of the run of the groups. Within the run of the media, the pooled ROI of a group is what is shown beside a pair that trades off (below).
- **Trade-off between media** (`trade_offs(effect, group_of)`): two media of the same group whose effects the data cannot tell apart move in opposite directions over the draws, so each one's ROI is unreliable while their sum may not be. For every pair of channels in the same group (`group_of[c] >= 0`) the correlation of their effect coordinates ("Priors") over the draws of every chain pooled, chain after chain: `r = sum_d (a_d - mean a)(b_d - mean b) / sqrt(sum_d (a_d - mean a)^2 sum_d (b_d - mean b)^2)`, means and sums from the first draw. A channel takes the flag `trades_off` when its lowest `r` with another channel of its group is below `TRADE_OFF_CORRELATION = -0.5`; the lowest `r` and that channel are reported, a tie going to the first channel; a pair whose `r` is not a number (either has no spread) is passed over, and with no other pair the lowest `r` is not a number and the channel `-1`. `trades_off` does not change the label; an application shows beside it the pooled ROI of its group in the run of the media, labelled with the group's label from the run of the groups (decided 2026-12-12). On the trials, of 31 pairs below -0.5 one medium was wrong in 15 and the pooled ROI of the pair in 4.
- **Labels across layers** (`lowest`): a medium's label is the lower of its own and its group's (from the run of the groups); all advertising takes the lowest label of the channels with spend in the run of the groups. On the trials this took the share of wrong among `high` media from 54% to 14%, and of all advertising from 60% to none `high` (22% wrong among `medium`).

## Full funnel

Part of what advertising does for sales goes through something that can be counted on the way: people search for the brand, visit the site, register. Such a series is a **mediator**. This section adds mediators to the national model and to the model of geos, after Meridian's full-funnel walkthrough (`demo/Meridian_Full_Funnel.ipynb`, read at commit `03e356b`). Decided 2026-12-23. The `linear` variable and the results are in the reference (`funnel_reference.py`) and in the engine (`post`, given the `mediators`), the flags of the labels in `reliability`; the exports and the package take a model with mediators (FORMATS.md "Mediators", "Engine exports", "Worker messages").

**A model without a mediator is the model of the sections above**, evaluated by the same code; no golden changes.

### Two stages

With `J` mediators there are `J + 1` models, each a model of this document with its own run:

- **The model of mediator `j`** has the mediator as its KPI, a count without a value per unit, and as its channels those that move it. The user picks them for each mediator. A channel of a kind that harvests demand (`DEMAND_KINDS`, "Reliability labels") starts unpicked: an advert shown to people who already searched did not make them search. A mediator that no channel moves has a model without channels.
- **The outcome model** has the KPI, every channel, the picked ones included, and each mediator as one more channel, after the others: variable `linear` (below), effect `share`, no spend.

All the models have the same periods, geos, baseline settings and controls. A channel keeps its variable, its history, its group and its flags from the inputs in a mediator's model, but for `reported_kpi`, which is about the KPI; its priors there are those of "Priors of a full funnel", whatever was entered for it. What moves both a channel and the mediator, or both a channel or a mediator and the KPI, has to be among the controls: the split into direct and indirect is causal only then, and no label can tell.

Given the mediators as they were observed, the likelihood of the whole is the product of the likelihoods of the `J + 1` models when their noises are independent, and their priors are independent; so sampling them one by one gives the joint posterior, and draw `d` of the whole is draw `d` of each model, chain by chain. Every run has the same number of chains and draws. The outcome model samples from the streams `0 .. chains - 1` of the seed ("Generator" in "Sampler"), as a model alone, and mediator `j` (from 0) from the streams `(j + 1) chains + k`, which do not overlap them.

### The variable `linear`

`h = adstock(x)`, without saturation, the media before the KPI and the scaling as for `media`. A `linear` channel has no `ec`: the parameter vector has one `ec` coordinate per channel that is not `linear`, in channel order, as `log_slope` has one per reach-and-frequency channel, and its length is `3C + R + K + 1` less the number of `linear` channels (and so for geos). Its `ec` prior is not read. `d/d logit_alpha` and the effect are as for `media` with `dh/dalpha` the derivative of the adstock alone. Its response curve is the straight line `m total`.

A mediator has to be linear so that what one channel adds to it is worth the same whatever the others add: the channels then stay separable, which the response curves, the trial of amounts and the reallocation rely on.

### What goes through a mediator

Per draw. In the outcome model mediator `j` is a channel with the total `total[j]`, the adstock `A_j` (its `alpha`, `max_lag`), the median `med[j]` its series was scaled with, and `w[g,j]`, `D[j]` of "Geography". Let

`kappa[j] = total[j] / (D[j] med[j])`.

With `m_j[g,t]` the observed mediator in its own units, what it brings to the KPI in geo `g` and period `t` is `kappa[j] w[g,j] A_j(m_j[g])[t]`: the population it was divided by and the one it is multiplied by cancel. For a national model `w = 1` and `D = H`. The model of mediator `j` splits the fit of `m_j` into its baseline and `C_jc[g,t]`, the contribution of channel `c` in units of the mediator. As `A_j` is linear:

```
indirect[j,c][g,t] = kappa[j] w[g,j] A_j(C_jc[g])[t]              (0 for a channel that does not move j)
own[j][g,t]        = kappa[j] w[g,j] A_j(m_j[g])[t] - sum_c indirect[j,c][g,t]
direct[c][g,t]     = the contribution of channel c in the outcome model
total[c][g,t]      = direct[c][g,t] + sum_j indirect[j,c][g,t]
```

`C_jc` is 0 before the first period, so what the mediator's own history brings is in `own`. Baseline, `sum_c total[c]` and `sum_j own[j]` add up to the fit of the outcome model, in every draw and period: the observed mediator is split, not replaced by its fit.

A total over the periods needs no adstock per channel: with `lambda_j[t] = sum_{s=0..min(T-1-t, L)} alpha^s / sum_{s=0..L} alpha^s`, `sum_t A_j(z)[t] = sum_t lambda_j[t] z[t]`.

**A mediator with one series for the country** beside a KPI per geo is a national channel of the outcome model, and its own model is the national one, on the series of the country (FORMATS.md "To the country"). Then `C_jc[t]` and `m_j[t]` have no geo, and `kappa[j] w[g,j]` becomes `kappa[j] sum_g pop[g] w[g,j] / P`. A mediator per geo has a model of geos.

### Results of a full funnel

What "Results" and its subsections give for a channel is given for its **total** effect, taken draw by draw and then summarised. The contribution, ROI and share, of the run and of a span, have the direct part and the part through each mediator beside them; curves, trials, the reallocation and the forecast are of the total alone.

- **ROI and contribution share** of the total; the same of the direct part and of each indirect one. The direct ROI is `roi[c]` of the outcome model.
- **Each mediator** has a line of its own, `own[j]`: the KPI from the searches (visits, ...) that advertising did not cause. It counts with the baseline: `baseline share = (B + sum_j own[j]) / (B + sum_j own[j] + sum_c total[c])`, sums over the periods.
- **Response curve, marginal ROI, spans, curves over periods, trial of amounts, reallocation**: a change of a channel's variable changes `C_jc` as it changes the contribution in the mediator's own model, and goes on through the formulas above. The curve is a sum of concave curves with positive weights, so it is concave, and it is a function of that channel alone, so `reallocate` is unchanged but for the curves it reads. The baseline and `own[j]` do not move. The budget is the spend of the channels, once.
- **Forecast.** Each mediator is forecast from the plan by its own model, per geo when that model is of geos: its expected value is appended to the observed series and goes through the outcome model. The mediator's baseline and controls continue as those of the outcome model do. What the plan's channels add to the mediator is in their indirect contributions, the rest in `own[j]`. The predicted KPI adds the mediators' noise too, before the adstock: after the outcome model's numbers of a draw come those of each mediator's model, in the same order. A value below 0 is kept: the model is linear. No plan is given for a mediator. The totals of the plan (`uplift`) are the channels', and `own[j]` has its own.
- **Holdout.** All `J + 1` models are fitted on the periods before it. The mediators of the held-out periods are predicted from what happened to the channels and controls (`held_out`), not taken as observed: at the time of a plan nobody knows them. Decided 2026-12-23.
- **Layers.** The run of the groups has its own `J + 1` models. In the model of a mediator, the variable of a group is the sum of its media that move the mediator; a group without one does not move it.
- **Next move**, for national models as before ("Next move"), below.
- The **evaluation of an event** does not read mediators: it stays a model of days without them.

**Next move of a full funnel.** New periods would show the KPI and the mediators both, so a replication draws both and a draw is weighted by the likelihood of all of them. Decided 2026-12-23 that 0.1.0 has it, and 2026-12-24 its form and its bound, from `bench/decisions/funnel_next_move.py` (`bench/results/funnel_next_move.json`): 90 plans of a quarter on 10 trials, each against refitting every model with the plan's periods appended.

- A replication picks the draw `k`, then simulates each mediator over the plan, `m_j[h]`, from its own model's expected value and noise under `k`, and then the KPI from the outcome model under `k` given those mediators: the numbers of `z` are the mediators' first, one after the other, then the KPI's, period by period.
- The log weight of draw `d` is the sum of `l[d]` over the `J + 1` models: that of each simulated mediator under its model, and that of the simulated KPI under the outcome model, whose expected value under `d` reads the simulated mediators through `kappa[j] A_j` of `d`. The truncation, the effective draws, the width and the replications are as in "Next move".
- The ratio is given for the channel's total effect over the data's periods and for its direct part. The label starts from that of the total.
- The predicted log ratio was a median of 0.05 from the refit's (90% point 0.15; 0.06 and 0.17 for the direct part), its correlation with it 0.81. It leans to more narrowing than there was: 0.88 on average against 0.91.
- **The bound on the effective draws** is 1% of the draws (`FUNNEL_NEXT_MOVE_ESS_SHARE`), not the 40% of one model. The weights of `J + 1` models are less even: every plan had 0.2% to 4% of the draws, right or wrong. Below 1% (14 plans, all on two years of data) the median error was 0.14 and 0.15 on the two seeds, from it 0.04 and 0.05, with 90% points of 0.10 and 0.14.

### Priors of a full funnel

- An ROI range or the result of an experiment ("Priors as they are asked") is about the **direct** part. Decided 2026-12-23. An experiment measures the total, so an application says that the direct part is smaller when a channel moves a mediator.
- In a mediator's model the channels with spend take the prior of a count without a value (`paid_total_prior`: together 40% of the mediator, give or take 20%), Meridian's default there. A channel without spend takes Beta(1, 99).
- A mediator in the outcome model, a `linear` channel, takes Beta(1, 9) on its share of the KPI (`MEDIATOR_SHARE_B`). Decided 2026-12-23 from `bench/decisions/funnel.py` (`bench/results/funnel.json`): 80 trials with two mediators whose true effect is 0 to 22% of sales each, the prior chosen on seeds 0 to 4 and confirmed on 5 to 9. Under Beta(1, 99), the default of a channel without spend, the medians were 7.5 points of sales too low on average and the direct parts took what was missing: 75 of 160 wrong, against 34 under Beta(1, 9) (70 and 39 on the confirming seeds). The total effect hardly moves with it. Under Beta(1, 9) a mediator that brings nothing is still given 3% to 4% of sales; the label of all 20 such mediators was `low`. A mediator an application knows to be weak can be given a narrower one.

### Reliability labels of a full funnel

- The direct part has the channel's label in the outcome model. The part through mediator `j` has the lowest of the channel's label in the mediator's model and the mediator's in the outcome model.
- The total has a label of its own (`total_flags`): the flags of the direct part but those about that part alone (`prior_dominated`, `wide_interval`, `moderate_interval`, `small_effect`), `wide_interval` or `moderate_interval` from the ratio of the 95% to the 5% point of the total's contribution, `small_effect` from the median of its share, and what the runs of its other parts say of their draws (`not_converged`, `divergent_transitions`, `many_divergent_transitions`). The data level is the channel's in the outcome model. Decided 2026-12-23 on the same trials: with the lowest label of its parts 147 of 160 totals were `low` and 1 `high`, though 109 were right; by itself 68 were `high`, 8.8% of them wrong (62 and 8.1% on the confirming seeds), as in the model without mediators (62, 11.3%; 61, 6.6%). Reading only the parts of at least 10%, 20% or 30% of the total left fewer `high` without making them more often right on both sets of seeds.
- Mediators that move alike, or like a channel, take `collinear`. There is no limit on `J`; an application says that every mediator adds about one run.
- `kpi_like_mediator`: the correlation of a mediator with the KPI is at least `KPI_LIKE_CORRELATION`, read as `kpi_like_control` is. Every channel of the outcome model is `low`. On the trials a series that only follows the sales, at correlations 0.955 to 1.000, was given 33% to 97% of them and 13 of 20 totals were wrong; it was flagged in all 5. The highest of the other 175 mediators was 0.949.
- `negative_own`: the median of the sum of `own[j]` over the periods is below 0, that is, the channels are given more of the mediator than there is. The mediator is `low`, and so is what goes through it. It happened in none of the 90 trials, not even with advertising behind almost half of a mediator, and is kept as a safeguard.
- `not_converged` and the divergent transitions are read run by run; the label of a part reads the runs it comes from.

### What it cannot tell

- With several mediators, the sum of the indirect parts leans upwards: every path is positive a priori.
- When one mediator moves another (searches bring visits), the effect is shared between their paths, and the split between mediators is a rough guide only.
- A mediator is a count that sums over days and geos. A rate or a survey (awareness in %) is later work.

## Reliability labels

**The engine always answers.** Too little data lowers the label; it never withholds the numbers. Each channel gets `high`, `medium` or `low` with the flags that explain it, and the label travels with the number into every chart and report.

Everything read from the inputs below is read over the recorded periods (`T` is then `T_R`) when the KPI has periods without a record.

Run level, from the inputs (`data_flags`): `points_per_effect = T / (C + K)`, and `data_level` is `low` below 5 (`RATIO_LOW`), `medium` below 15 (`RATIO_HIGH`), `high` otherwise. The two bounds lean on Meridian's guidance: about 4 data points per effect is too few, about 15 gives directional results. `K` counts every seasonal column, though the seasonal prior shrinks them: on two years of weeks this makes most runs with two or more channels `low`, and counting the columns as their prior scale (`k^-season_power`) or not at all left 20.6% of the `high` media and 14.0% of the `high` groups wrong, against 3.0% on three years (`bench/results/data_volume.json`; kept as it is, decided 2026-12-13).

Channel flags from the inputs. They read each channel's variable ("Channels"): its spend, its impressions or other measure of delivery, its reach for a `reach_frequency` channel, its activity for a channel without spend.

| Flag | Condition (**initial**) |
| --- | --- |
| `few_active_periods` | fewer than 8 periods in which the variable is above 0 (`MIN_ACTIVE_PERIODS`) |
| `low_variation` | coefficient of variation of the variable over all periods below 0.2 (`MIN_VARIATION`) |
| `collinear` | absolute correlation with another channel's variable above 0.8 (`MAX_CORRELATION`) |
| `reported_outcome` | the channel's variable is an outcome the channel reports ("Channels") |
| `no_search_volume` | the channel's kind is search and no control is the volume of search queries: demand moves both its spend and the KPI, so its effect tends to be overstated |
| `demand_harvesting` | the channel's kind is one that reaches people already on their way to buy: searches for the brand's own name (`brand_search`) or people who already visited (`retargeting`). Its spend follows demand the advertising did not make, so its effect tends to be overstated whatever the data |
| `reported_kpi` | the KPI is marked as a count the channels report (the conversions of the advertising platforms, say): it is not the business's own sales, and it falls to nothing when the advertising stops, so it measures how the platforms count, not what the advertising caused. Every channel takes it |
| `seasonal_overlap` | the calendar share of the variable is at least 0.6 (`CHANNEL_SEASON_SHARE`) and that of the KPI at least 0.4 (`KPI_SEASON_SHARE`); or the season correlation of the variable with the KPI is at least 0.4 (`SEASON_CORRELATION`) |
| `season_unchecked` | the data covers less than two years (`T < 2P`, or `T_R < 2 P_R` with periods without a record), so neither the calendar shares nor the season correlation can be read; every channel takes it |

**Calendar share** (`calendar_share(x, P)`) is how much of a series repeats with the calendar, with what pure noise would give subtracted. `P` is the whole number of periods in a year (`floor(periods_per_year)`: 52 for weeks, 12 for months, 365 for days); period `t` (from 0) falls in bin `t mod P`; `profile[b]` is the mean of `x` over the periods of bin `b`; with `SSR = sum_t (x[t] - profile[t mod P])^2` and `SST = sum_t (x[t] - mean(x))^2`, both summed from the first period,
`calendar_share = 1 - (SSR / (T - P)) / (SST / (T - 1))`.
It is not a number when `T < 2P` or the series is constant. Without the correction, a series of noise would show about 0.5 over two years and 0.33 over three; with it, noise gives about 0, a pattern that repeats every year exactly gives 1, and the share can fall below 0. With periods without a record, the sums, the means and `T` in the two divisors are those of the recorded periods, and `P` in the first is the number of bins that hold one, `P_R`; it is not a number either when `T_R < 2 P_R`, that is, when the bins recorded were not seen twice on average.

**Season correlation** (`season_correlation(x, kpi, P)`) is how far a variable follows the season of the KPI, read across different years. Both series are cut into their whole years of `P` periods from the first period, `N = floor(T / P)` of them, what is left over at the end being left out; with `r(a, b)` the Pearson correlation of the variable in year `a` with the KPI in year `b`,
`season_correlation = mean of r(a, b) over the N (N - 1) ordered pairs of years a != b`,
summed with `a` outermost. With periods without a record a pair is read over the positions recorded in both years; one with fewer than two is left out, and with none left the value is not a number. A pair in which either year is constant counts as 0. It is not a number when `T < 2P` or either series is constant. What a channel sells in one year does not reach the KPI of another, so a high value is a season they share and not the channel's effect, and noise in the spend lowers it far less than it lowers the calendar share. `season_overlaps` gives both numbers of each channel and whether they raise the flag.

Why `seasonal_overlap` and `season_unchecked`. When the spend of a channel rises and falls with the same calendar as the KPI, the model cannot tell the channel's effect from the season: on the synthetic trials (`bench/decisions/labels.mjs`) a channel with spend in every period took the KPI's seasonal peaks into its own effect, with a narrow interval and a converged run, and its ROI came out two to five times the truth while labelled `high`. Under two years nobody can see whether this happens, so every channel is `low`. Both make the label `low`. On the trials the KPI with a season has a calendar share of 0.7 to 0.98, a channel run in flights tied to the calendar 0.84 to 0.97, a channel without a season about 0. The season correlation of a channel with spend in every period that follows the KPI's season is 0.47 to 0.90, with a median near 0.7; of a channel that does not, about 0 and at most 0.42 on the 432 geo trials.

The rule was first that both calendar shares are at least 0.4 (2026-12-09). It let through channels whose spend follows the KPI's season with much noise from week to week, which had their ROI overstated 1.5 to 7 times. The present rule was decided 2026-12-26 from `bench/decisions/season_overlap.mjs` (`bench/results/season_overlap.json`), its thresholds fixed on some trials and tried on others. On those others, of the channels labelled `high`, the geo model missed 1 of 32 (6 of 39 before), the weekly and monthly trials none of 33 (1 of 34), and the national model on the geo trials 8 of 40 (9 of 40): the national model gained little, and what it still misses is mostly television in bursts, whose interval is somewhat too narrow for reasons other than the season. The right answers left `high` or `medium` did not fall (geo 102, 97 before; national 44, 43; weekly 31, 31), though those of the geo model labelled `high` went from 23 to 21. The calendar shares stay in the rule for channels in flights at the same weeks every year, which need not rise with the KPI; the season correlation alone let some of those through. The thresholds are **provisional**: no trial has days as its periods. A trend that both series share also raises the season correlation: a channel without a season passes 0.4 in at most 4% of cases over two years of weeks or three of months, but in 25% over two years of months when both grow each year by the whole of their first level.

`reported_outcome`, `no_search_volume`, `demand_harvesting` and `reported_kpi` are set when the data is prepared ("Data preparation" in FORMATS.md), not by `data_flags`, and travel with the channel into the model. `reported_outcome` makes the label `low`: the channel's own count of what it caused moves with the KPI for reasons other than the channel, and its effect cannot be told from them. `no_search_volume` and `demand_harvesting` keep the label from `high`: the ROI is still shown. `reported_kpi` makes it `low`. `demand_harvesting` and `reported_kpi` were decided 2026-12-09; the kinds that harvest demand are `DEMAND_KINDS` (in MoonBit `demand_kinds` of `table`, a `pub let`, since an array cannot be a `const`).

Channel flags from the posterior of the channel's effect coordinate (`posterior_flags`): `log_roi`, or `logit(share)` for a `share` channel ("Priors").

| Flag | Condition (**initial**) |
| --- | --- |
| `prior_dominated` | `contraction = 1 - var(draws) / prior_variance` below 0.2 (`MIN_CONTRACTION`), `var` over the draws of all chains divided by their number: the data moved the channel's own prior little |
| `wide_interval` | the 95% quantile of the effect is more than 6 times its 5% quantile (`INTERVAL_LOW`): of the ROI, or of the share |
| `moderate_interval` | more than 3 times (`INTERVAL_MEDIUM`; and not `wide_interval`) |
| `not_converged` | `rhat` above 1.01 (`MAX_RHAT`) or `ess_bulk` below 400 (`MIN_ESS`), or either is not a number (a chain that never moved) |

`prior_variance` is the variance of the prior of the coordinate: `roi_sd^2` for `log_roi`, and `trigamma(share_a) + trigamma(share_b)` for `logit(share)` (the variance of the logit of a Beta(a, b) variable; 1.655 under the default Beta(1, 99)). `trigamma` is the derivative of the digamma function: `trigamma(x) = trigamma(x + 1) + 1 / x^2` until `x` reaches 20 (`TRIGAMMA_SHIFT`), then `1/x + 1/(2x^2) + 1/(6x^3) - 1/(30x^5) + 1/(42x^7) - 1/(30x^9)`.

Channel flag from the results (`effect_flags`), from the median over the draws of the channel's contribution share ("Results"):

| Flag | Condition (**provisional**, 2026-12-09) |
| --- | --- |
| `small_effect` | the median contribution share is below 0.02 (`MIN_EFFECT_SHARE`) |

An effect this small is hard to tell from the noise of the KPI: on the synthetic trials most channels whose true share was under 2% came out two to five times too large, with intervals that did not say so. It makes the label `low`. Under the default prior a `share` channel is about 1% unless the data says otherwise, so it usually takes this flag.

Flags of the run, which every channel takes (`run_flags`), from the divergent transitions after the warm-up of all chains:

| Flag | Condition |
| --- | --- |
| `divergent_transitions` | at least one |
| `many_divergent_transitions` | at least 1% (`MAX_DIVERGENT_SHARE`) of the draws kept |

Flag of the run from the results, which every channel takes (`baseline_flags`), from the median over the draws of the baseline share ("Results"):

| Flag | Condition (**provisional**, 2026-12-09) |
| --- | --- |
| `negative_baseline` | the median baseline share is below 0: the channels together are given more than the KPI |

A negative baseline means the model has the advertising explain more than all of the KPI and something negative make up the rest: the channels have taken the baseline's part and their effects cannot be read. It makes every channel `low`. A median that is not a number raises no flag.

Flag of the run from the inputs, which every channel takes (`control_flags`), from the KPI and each control as the model reads them (over the periods fitted, before they are centred and scaled):

| Flag | Condition (**provisional**, 2026-12-16) |
| --- | --- |
| `kpi_like_control` | the correlation of a control with the KPI is at least 0.95 (`KPI_LIKE_CORRELATION`) |

The correlation is Pearson's, of the values as they are; it is not a number when either series is constant, and then raises no flag. The flag carries the names of the controls that raise it. A control that moves with the KPI this closely is mostly the KPI again (units sold beside sales, say): the baseline explains the KPI with it, the advertising's part goes into it, and nothing in the fit says so, since the fit is good. On real data a column of units sold (correlation 0.998) took an event's multiplier from 2.8 to 0.98 and the ROI of all advertising from 2.7 to 0.27, labelled `high`. It makes every channel `low`, and an evaluated event `low`.

Decided 2026-12-16 from `bench/decisions/kpi_like.mjs` (`bench/results/kpi_like.json`): with a control that is the KPI plus noise, at correlations 0.999, 0.99 and 0.95, all 36 evaluated events stayed `high` and all missed the true multiplier; the weekly runs were mostly `low` already (3 `high` of 378 channels, all wrong). The threshold catches every such control at 0.999 and 0.99 and 44 of 54 at 0.95, and none of the legitimate controls of the trials: the weeks of the KPI's true peaks correlate 0.80 to 0.92 with it. A control at 0.8 still biases the results (41% of the weekly `high` wrong, against 5% without it; 8 of 12 events missed), but correlation cannot tell it from those peaks, so it is left to the wording where controls are chosen: a column made from the KPI, or decided with it, is not a control. The correlation of the changes from one period to the next, and of what is left after the default baseline, put the peaks higher than such controls and were not used.

Flag of a model of days, which every channel takes (`daily_flags`), from the periods in a year:

| Flag | Condition |
| --- | --- |
| `daily_carryover` | the model has more than 53 periods in a year (`MAX_WEEKS_IN_YEAR`): they are finer than weeks |

An effect is followed for `max_lag` periods, 8 by default: two months of weeks, but a little over a week of days. A channel whose effect lasts longer has the rest left out, so its effect is too small and its interval too narrow, and nothing in the fit says so. On synthetic data of three years, 34 of the 37 channels that a model of days labelled `high` missed the truth, against 1 of 10 with the same data in weeks (measured for issue #49; no script of this repository makes these numbers). It makes every channel `low`, in the models of the mediators too. The label of an evaluated event (`event_label`) does not read it: the event's uplift is measured against the baseline, not from a channel's effect. Decided 2026-12-27.

A divergent transition means the sampler met a region of the posterior it could not follow, so the draws may miss part of it; a few keep every channel from `high`, many make every channel `low`.

Label (`label`): `low` if `data_level` is `low` or the channel has `prior_dominated`, `wide_interval`, `not_converged`, `reported_outcome`, `reported_kpi`, `many_divergent_transitions`, `negative_baseline`, `seasonal_overlap`, `season_unchecked`, `small_effect`, `kpi_like_control`, `daily_carryover`, `kpi_like_mediator` or `negative_own` (`LOW_FLAGS` in the reference, the private `Flag::lowers_to_low` in `reliability`); otherwise `medium` if it has any flag; otherwise `high`. `trades_off` ("Layers") is not among the flags the label reads. `data_level` `medium` does not cap the label: on the synthetic datasets it would leave no channel `high` (2026-12-06).

Label of a span ("Results over a span"): the channel's label in the run, unchanged, so a span never says more than the whole. Decided 2026-12-14 from `bench/decisions/span_labels.mjs` (`bench/results/span_labels.json`): over the months, quarters, halves and years of the trials (5,100 spans of a channel with spend), 9.6% of `high` and 17.7% of `high` or `medium` missed the true ROI of the span (11.4% and 20.8% over months); lowering a span by the width of its own interval, as a channel's is, changed almost nothing.

Label of an evaluated event (`event_label`, "Evaluation of an event"), from the days fitted `T`, the multipliers of its check windows and its controls:

| Flag | Condition | Label |
| --- | --- | --- |
| `short_history` | `T < P`: under a year, the baseline has no seasonality ("Defaults") | `low` |
| `no_check_windows` | no check window could be taken | at most `medium` |
| `check_windows_off` | a check window's 90% interval of the multiplier lies outside `1 ± EVENT_CHECK_BAND` (0.1): `q05 > 1.1` or `q95 < 0.9`; or its multiplier is not a number (the median of its baseline is not above 0: that window's baseline is the least to be trusted). An infinite 95% point is not below 0.9 | one: at most `medium`; two or more (`EVENT_CHECKS_LOW`): `low` |
| `check_windows_wide` | there are check windows and none can tell: none has a multiplier whose 90% interval is as narrow as `EVENT_CHECK_WIDTH` (1.25), `q05 > 0` and `q95 <= 1.25 q05`. A window wider than the band's own `1.1 / 0.9` touches the band wherever its median is | at most `medium` |
| `kpi_like_control` | a control of the event's model, over the days fitted, as above | `low` |

Otherwise `high`. The flag `check_windows_off` carries the number of such windows. Decided 2026-12-13 (`bench/results/event_labels.json`): on the trials, 5.9% of `high` and 7.4% of `high` or `medium` missed the true uplift, and none said there was one where there was none; a shift of the level two months before the event, which the baseline misses every time, was `low` every time. With the band at 0 (any check window whose interval leaves out 1), the advertising's own swings put 128 of 216 check windows outside it. `check_windows_wide` was decided 2026-12-15 from `bench/decisions/event_noise.mjs` (`bench/results/event_noise.json`): on 54 trials whose days jump (check windows 1.5 and 3 wide), the rule without it called 48 `high`, of which 12.5% missed and 40% in the worst type, a lasting shift of the level that the wide windows let pass; reading the windows' medians did not tell the misses apart. With it none of them is `high`, 11.3% of `high` or `medium` miss (25% in the worst type), and no label of the earlier trials changes (their windows are under 1.1 wide).

Label of a next move (`next_move_label`, "Next move"): the channel's label, lowered to at most `medium` with `few_effective_draws` (the effective draws below `NEXT_MOVE_ESS_SHARE` of the draws, `FUNNEL_NEXT_MOVE_ESS_SHARE` for a full funnel), or with `several_geos` (a model of several geos, "Next move of a geo model"), and to `low` with `form_changes` (`T < P <= T + H`). Decided 2026-12-12.

Run-level warnings for an application to show above the results: `insufficient_data` (a name for a `data_level` of `low`, which the engine reports as the level), `divergent_transitions` (some remain after the warm-up), `negative_baseline`, `reported_kpi` (the KPI is a count the channels report), and `kpi_like_control` (with the names of the controls).

What the rule does on the synthetic datasets (`bench/golden/reliability.json`, true values in `posterior.json`):

| Dataset | Channel | True ROI | 90% interval | Flags | Label |
| --- | --- | --- | --- | --- | --- |
| `weekly_3ch` (156 weeks, 13 points per effect) | search | 3.0 | 1.62 – 4.25 | `seasonal_overlap` | low |
| | social | 1.5 | 0.61 – 2.67 | `seasonal_overlap`, `moderate_interval` | low |
| | video | 0.8 | 0.58 – 0.79 | `small_effect` | low |
| `weekly_low` (52 weeks, 5.8) | display | 1.2 | 0.27 – 2.34 | `collinear`, `season_unchecked`, `wide_interval` | low |
| | social | 1.0 | 0.29 – 2.85 | `collinear`, `season_unchecked`, `wide_interval` | low |
| | search | 2.5 | 0.26 – 2.55 | `low_variation`, `season_unchecked`, `wide_interval` | low |
| | video | 0.6 | 0.48 – 1.10 | `few_active_periods`, `season_unchecked`, `small_effect` | low |
| | affiliate | 1.8 | 0.32 – 3.77 | `season_unchecked`, `wide_interval` | low |
| `weekly_short` (26 weeks, 4.3) | all five | | | `insufficient_data`, `season_unchecked` | low |

Three things to read from it. A channel whose spend barely changes (`weekly_low` search) cannot be measured: its estimate sits near the prior, far from the true 2.5, and the label says low. One synthetic interval misses its true value by a hair (`weekly_3ch` video, 0.79 against 0.8): a 90% interval misses one time in ten, and the label does not promise otherwise. Wording in an application must not suggest it does. And the rules of 2026-12-09 cost labels that were right: the search and social spend of `weekly_3ch` run with the calendar (search follows the KPI's season, with a season correlation of 0.54; social runs in the same weeks every year, with a calendar share of 0.95 under the KPI's 0.52), and although their intervals hold the truth, the data cannot show that the season did not lend them its effect, so they are low. How often this happens against how often it stops a wrong `high` is measured on the trials (`bench/decisions/labels.mjs`).

### Recurring peaks of the KPI

Periods of the year in which the KPI rises above its neighbours every year (`recurring_peaks`): a gift season, a holiday, a sale held at the same time each year. The engine proposes them as periods to enter ("Declared periods" in FORMATS.md), each becoming a control; it changes nothing by itself and needs no calendar, so it works the same for any business. Decided 2026-12-09; the thresholds are **provisional**.

With `P = floor(periods_per_year)`, and only when `T >= 2P` (none otherwise):

1. The running median `m[t]` of the KPI over the periods `t - h` to `t + h` that exist, with `h = w // 2` and the window `w = max(3, (P // 4) | 1)` (the odd number at or just above a quarter of a year: 13 weeks, 3 months, 91 days). The median of an even number of values is the mean of the middle two, as NumPy takes it. A peak of a few periods stands out from it; the smooth season and the trend do not.
2. The rise `r[t] = y[t] - m[t]` and its spread `s = MAD_SCALE * median_t |r[t] - median(r)|`, `MAD_SCALE = 1.4826` (the median absolute deviation scaled to the standard deviation of normal noise). No peak when `s` is not above 0.
3. Bin `b` (periods `t` with `t mod P = b`) is a peak when `r[t] > PEAK_RISE * s` in every one of its periods, `PEAK_RISE = 3`. Over two years, noise alone passes this in about one bin in ten thousand.
4. Consecutive peak bins make one run, and a run that reaches bin `P - 1` joins one that starts at bin 0 (a peak across the turn of the year). Each run is its first bin and its number of bins (a run across the turn of the year starts near `P - 1` and counts on through 0), in the order of their first bins.

With periods without a record the medians are taken over the recorded periods, and a bin is a peak when at least two of its periods are recorded and all of those rise.

An application can turn a run into the date ranges of its periods in each year and offer it beside known periods of the calendar whose dates overlap them; the engine holds no calendar.

On the trials of `bench/decisions/labels.mjs` it finds the three peaks a year of every type that has them (the middle 21 of 27 weeks, all 9 months) and nothing in the types without them. Entering the peaks makes the estimates better; it does not change `seasonal_overlap`, which still reads the KPI and the variable as they are: judged on what is left after the entered periods, it made wrong `high` labels common when the periods were not exact (`bench/results/peak_periods.json`).

## Input errors

The cases where no result can be computed, each reported with what to fix:

- what the preparation of the data refuses (`PrepareError`, "Data preparation" in FORMATS.md): fewer than 8 periods, a blank or a missing date in the KPI or a control, a reach finer than the model's period, a negative spend, and the others listed there;
- a constant KPI (`ScaleError`), over the recorded periods when some have none;
- a channel whose variable is zero in every period, whatever its media before the KPI (`ScaleError`);
- inputs that are not the series of a model (`DataError`): a `recorded` that is not one value per period or has no recorded period; an empty KPI or a series that is not as long as it (a variable or a frequency: as it and the media before the KPI together); a number that is not finite in the KPI, the spend, a variable, a frequency or a base column (or one so large that what is computed from it is not finite: the spread of the KPI, the standardized values of a control, a variable divided by its median, the total of a channel's spend); a negative spend, variable or frequency; a frequency that is not 0 exactly where the reach is 0; `max_lag` outside 0 to `T`; a number of periods before the KPI below 0; fewer than one knot or more knots than periods, or more seasonal columns (`2 fourier_order`) than periods, or a negative order; a `season_sd` that is not positive and finite or a `season_power` that is negative or not finite; prior widths of the baseline (`coef_sd`) that are not one positive, finite number per column, or so small that `1 / sd^2` is not finite (`CoefSd`); a `group_rho` outside `[0, 1)`; a group that is not a whole number from -1, or not one per channel; a `first_weekday` that is not a whole number from -1 to 6; a value of a unit of KPI that is not positive and finite; a share of a KPI whose total is not above 0;
- a description of the channels that does not fit the data: not one entry and one series per channel, a reach-and-frequency channel without its frequency, an ROI for a channel without spend, a prior out of range ("Priors as they are asked"), which includes parameters so large or so small that a constant of the log density (`log B(a, b)`, `1 / sd^2`) or the exponential of `roi_mu` or `slope_mu` is not finite (`ChannelError`). The spend of a channel without spend is passed as zeros in every period (`build_channel_model_data`).

## Differences from Meridian

Meridian (Apache-2.0) is the model this follows. Nothing of its code is used. Compared line by line against its source at commit `03e356b` (version 2.2.2) for a national model on 2026-12-10 and for a geo model on 2026-12-19 and 2026-12-22; file references are to that commit. Where the two state the same model, they were also run beside each other on 2026-12-24: the log density, the fit, the contributions, the ROI, the marginal ROI of a 1% increase and the response curves of six synthetic models, national and by geo, agree to the rounding of double precision (COMMANDS.md "Against Meridian").

| | Meridian | mbt-mmm v1 |
| --- | --- | --- |
| Geography | geo-level hierarchy; a national model sets the population to 1 and the geo random effects to 0 | the same two models ("Geography"). A model of one geo is the national model, whatever its population |
| Geo: media effects | log-normal random effects by default (`ModelSpec.media_effects_dist`), normal as an option, `eta` HalfNormal(1) | log-normal only, the same prior, sampled as `log_eta` |
| Geo: trend and seasonality | `n_knots = T` by default for a geo model (`knots.py`: a fixed effect of every period, shared by the geos), no seasonality term | the national baseline ("Defaults": `T // P + 1` knots and Fourier seasonality), shared by the geos. With a knot per period a channel whose variation is national (most of the variation of a national channel allocated by population) is absorbed by the time effects and cannot be estimated; `n_knots` is a setting, up to `T`. Decided 2026-12-19 |
| Geo: national media | no national media type; the documentation recommends allocating them to geos by population, and the optimizer allocates a plan given for the country that way (`BudgetOptimizer.create_optimization_tensors`) | a channel may be national: allocated by population, scaled once from `x[t] / P` and computed once for every geo ("Geography", "Scaling"). The plan of a channel per geo is allocated by its media in the data ("Results of a geo model", "Forecast"), not by population |
| Geo: national spend, media per geo | a spend given as one total per channel is allocated to geos and periods in proportion to the media, or to reach times frequency (`InputData._allocate_spend`) | the spend is given per period, so each period's is allocated to the geos in proportion to their media in that period (FORMATS.md "Geography"): the spend of every period is kept, which the ROI over a span needs, and the cost of a unit may change over time |
| Geo: media scaling | `x / (pop[g] median)` with the product formed first (`MediaTransformer.forward`) | `(x / pop[g]) / median`, two divisions, so that a national channel is scaled once and `G = 1` is the national scaling bit for bit; the two differ in the last bit |
| Geo: controls | `gamma[g,c] = gamma[c] + xi[c] dev`, `gamma[c]` Normal(0, 5), `xi` HalfNormal(5); per-capita controls optional (`population_scaled_controls`) | the same hierarchy, `gamma[c]` being the control's entry of `b`; per capita as an option per control (`per_capita`), for a control with a series per geo only |
| Geo: `sigma` | one by default, one per geo optional (`unique_sigma_for_each_geo`) | the same |
| Geo: baseline geo | the most populous by default, or one named | the most populous, first on a tie; not settable |
| Geo: results | summed over geos by default (`aggregate_geos=True`), per geo on request; one multiplier per channel for every geo in curves and optimisation | summed to the country, and per geo on request ("Results per geo"); the same multipliers. The next move takes a plan per geo; an event is evaluated nationally |
| Geo: left out | normal random effects, `revenue_per_kpi` varying by geo and period, non-media treatments, binomial adstock, changepoints, calibration, holdout by geo, the non-negative aggregated baseline constraint (off by default, `ModelSpec`) | not modelled |
| KPI scaling | `(y - mean) / sd`, `sd` with `ddof = 0` (`model/transformers.py`) | the same; a constant KPI is refused ("Input errors") |
| Media before the KPI | the media may have more periods than the KPI (`n_media_times`); all of them are used and take part in the median (`MediaTransformer`) | the same ("Media before the KPI"), but the history is cut to `max_lag` periods first, before the median: what cannot reach the KPI does not move the scale. The two medians differ when the media reaches back further than `max_lag` |
| Media scaling | divided by the median of its values above 0 (`MediaTransformer`) | the same |
| Controls | centred and scaled with `ddof = 0`, Normal(0, 5) | the same |
| Media variable | impressions or other execution, with spend for ROI (its total only) | the same; spend is the default variable |
| Reach and frequency | `adstock(reach * hill(frequency))`, `ec - 0.1` and slope LogNormal(0.7, 0.4), reach scaled like media, frequency not scaled | the same |
| ROI to coefficient | `beta = roi S / sum_t h rpk sd(y)`; `revenue_per_kpi` may vary by period | the same with one value per unit `v` for every period |
| Channels without spend | organic media with a contribution prior Beta(1, 99) on the share of the total outcome | the same, as the `share` effect |
| Treatments that are not media | linear, with a contribution prior (TruncatedNormal(0, 0.1, -1, 1) by default) | not modelled as channels: they are control columns (`b`, Normal(0, 5)) |
| A count KPI without a value per unit | one ROI prior for every paid channel, in KPI per currency, derived from a prior on the total share of paid media (mean 0.4, sd 0.2), used only when every paid channel keeps the default ROI prior; a mix of default and custom priors is an error (`model/context.py`) | the same prior (`paid_total_prior`), per channel: a channel whose prior is set keeps it, the others take the derived one, and its sums take every channel with spend (decided 2026-12-10: priors are set channel by channel) |
| Priors per channel | any distribution | the families of "Priors", their parameters set per channel |
| Adstock | geometric by default (a binomial decay is an option), weights divided by their sum over `max_lag + 1`, `max_lag = 8` | geometric only, the same weights and default; with `max_lag = T` the window has `T + 1` weights where Meridian's has `T` |
| Transform order | adstock then Hill by default | the same |
| ROI, `alpha`, `ec`, slope priors | LogNormal(0.2, 0.9), Uniform(0, 1), TruncatedNormal(0.8, 0.8, 0.1, 10), slope 1 | the same |
| Channels of a group | no groups: the ROIs are independent a priori | the log ROIs of the media of a group are correlated by `group_rho` (0.5 by default) with the same marginals; without groups, independent ("Groups of media") |
| Noise | Normal, `sigma` HalfNormal(5) | the same |
| Baseline | a national model defaults to 1 knot (a constant intercept) and has no seasonality term; knots sit at whole periods (`np.linspace(..., dtype=int)`), Normal(0, 5) | `T // P + 1` knots at real-valued positions plus Fourier seasonality of order up to 8 ("Defaults"); the knots Normal(0, 5), the seasonal pair of order `k` Normal(0, `1 / k`); weekday columns for a model of days. This changes the posterior: it is a choice made here, so that a seasonal KPI is not taken for advertising |
| A knot per period in a national model | an error (`knots.py`) | accepted: `n_knots` up to `T` |
| Contribution and baseline share | divided by the posterior mean of the fitted total | the contribution share by the KPI's total; the baseline share per draw by `B + sum_c total[c]` ("Results"): the means are close, the intervals of the baseline share differ |
| Marginal ROI | a 1% increase (`incremental_increase = 0.01`) | the derivative at the present spend; Meridian's is lower by under 1% |
| Response curves | multipliers 0 to 2 by 0.2; mean and 90% interval | multipliers 0 to 2 by 0.25 (the npm default); mean, median and 90% interval |
| Budget reallocation | fixed budget by default; bounds `(1 -+ 0.3) x budget x present share`; a grid of about 1e-4 to 1e-3 of the budget, whole-number spends; reach-and-frequency channels at their optimal frequency | the same bounds (since 2026-12-10); 1,000 equal steps; reach and frequency at the present frequency; no flexible-budget mode |
| Forecast | none of the KPI (`expected_outcome` refuses new periods); the optimizer takes the media and costs of other periods (`new_data`) | the KPI, its baseline and the contributions of future periods ("Forecast") |
| Full funnel (`demo/Meridian_Full_Funnel.ipynb`) | an example class on top of the package: one stage 1 model per mediator; the indirect effect and `total = indirect + remaining`; the mediator an organic channel without saturation. Expected outcomes replace the mediator by its fit, and what it does without advertising is in the baseline | the same two stages and the same effects ("Full funnel"). The observed mediator is split instead, so the parts add up to the fit of the outcome model, and what it does without advertising is a line of its own |
| Time-varying media effects | changepoints per channel (`model/changepoints.py`), optional | not modelled: one ROI per channel over the data |
| Convergence | classic Gelman-Rubin R-hat (TFP `potential_scale_reduction`, no split), "bad" above 1.2, NaN ignored; no ESS | rank-normalised split and folded R-hat with bulk ESS ("Diagnostics"), `not_converged` above 1.01, NaN counts as not converged |
| Sampler | NUTS in TensorFlow Probability (`windowed_adaptive_nuts`) | port of nuts-rs |

## Open questions

- Thresholds of every flag, once real datasets have been run.
- Geo models ("Geography"): whether a centred form suits the largest geo; whether one `sigma` per geo should be the default; the target for the time of a run, once it is measured in a browser (VISION §2).
